import CoreLocation
import MapKit
import SceneKit
import SwiftUI

enum AircraftMapStyle: String, CaseIterable {
    case standard, hybrid

    static let settingsKey = "aircraftMapStyle"

    init?(rawValue: String) {
        switch rawValue {
        case "standard": self = .standard
        case "hybrid", "satellite": self = .hybrid
        default: return nil
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .standard: "Standard"
        case .hybrid: "Hybrid"
        }
    }

    var configuration: MKMapConfiguration {
        switch self {
        case .standard:
            let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
            configuration.pointOfInterestFilter = .excludingAll
            configuration.showsTraffic = false
            return configuration
        case .hybrid:
            // MapKit clamps camera pitch to zero for flat imagery.
            let configuration = MKHybridMapConfiguration(elevationStyle: .realistic)
            configuration.pointOfInterestFilter = .excludingAll
            configuration.showsTraffic = false
            return configuration
        }
    }
}

@MainActor @Observable
final class MapLocationControl {
    @ObservationIgnored weak var mapContainer: AircraftMapContainer?
    var trackingMode: MKUserTrackingMode = .none
    var showsPermissionAlert = false
}

struct AircraftMapView: UIViewRepresentable {
    static let defaultControlsInset: CGFloat = 18
    static let topControlsInset: CGFloat = 8

    let store: TrackerStore
    var isActive: Bool
    let trail: FlightTrail
    let trailAircraftID: String?
    let trailFitRevision: Int
    let controlsInset: CGFloat
    let mapStyle: AircraftMapStyle
    let locationControl: MapLocationControl
    var airportCatalog: AirportCatalog? = nil
    var selectedRoute: FlightMapRoute? = nil

    func makeUIView(context: Context) -> AircraftMapContainer {
        AircraftMapContainer(store: store, mapStyle: mapStyle, locationControl: locationControl)
    }

    func updateUIView(_ view: AircraftMapContainer, context: Context) {
        view.usesFixedToolbar = BottomSheet.usesFixedToolbar(in: context.environment.horizontalSizeClass)
        view.controlsInset = controlsInset
        view.mapStyle = mapStyle
        view.setActive(isActive)
        view.updateTrail(trail, aircraftID: trailAircraftID, fitRevision: trailFitRevision)
        view.updateAirportCatalog(airportCatalog, selectedRoute: selectedRoute)
    }

    static func dismantleUIView(_ uiView: AircraftMapContainer, coordinator: ()) { uiView.setActive(false) }
}

@MainActor
final class AircraftMapContainer: UIView, MKMapViewDelegate, UIGestureRecognizerDelegate, @preconcurrency CLLocationManagerDelegate {
    private let store: TrackerStore
    private let locationControl: MapLocationControl?
    let map = MKMapView()
    private lazy var compass = MKCompassButton(mapView: map)
    private lazy var locationManager: CLLocationManager = {
        let manager = CLLocationManager()
        // This manager only needs a coarse position to correct magnetic north.
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
        manager.distanceFilter = 1_000
        manager.delegate = self
        return manager
    }()
    private let userHeadingIndicator = UserHeadingIndicator()
    private var userHeading: CLLocationDirection?
    private var isUpdatingHeading = false
    private var followsWhenAuthorized = false
    private enum LaunchLocation { case pending, locating }
    private var launchLocation: LaunchLocation?
    var usesFixedToolbar = false {
        didSet {
            guard usesFixedToolbar != oldValue else { return }
            map.insetsLayoutMarginsFromSafeArea = !usesFixedToolbar
            map.layoutMargins = mapLayoutMargins
        }
    }
    var controlsInset = AircraftMapView.defaultControlsInset {
        didSet {
            if oldValue != controlsInset { setNeedsLayout() }
        }
    }
    var mapStyle: AircraftMapStyle {
        didSet {
            guard oldValue != mapStyle else { return }
            let camera = map.camera
            map.preferredConfiguration = mapStyle.configuration
            if map.userTrackingMode == .none { map.setCamera(camera, animated: false) }
            if store.isFollowing { followProjection = mapProjection(for: map.camera) }
            trailProjectionNeedsUpdate = true
        }
    }
    private let trailView = AircraftTrailView()
    private let sceneView = SCNView()
    private let hud = AircraftHUDView()
    private let scene = SCNScene()
    private let camera = SCNNode()
    private let models = AircraftModelLibrary(textureResolution: .map)
    private var nodes: [String: (appearance: AircraftAppearance, node: SCNNode)] = [:]
    private var displayLink: CADisplayLink?
    private var displayTarget: DisplayTarget?
    private var userMovedMap = false
    private var lastRevision = -1
    private var lastPerspectiveRevision = 0
    private var lastCameraWasDemo = false
    private var liveCameraBeforeDemo: MKMapCamera?
    private var nextStatusUpdate: CFTimeInterval = 0
    private var followDistance: Double?
    private var followProjection: MapProjection?
    private var isApplyingInitialCamera = false
    private var lastViewportChange: CFTimeInterval?
    private var activeViewportGestures: Set<ObjectIdentifier> = []
    private static let viewportSettleTime: CFTimeInterval = 0.18
    private var airportCatalog: AirportCatalog?
    private var selectedRoute: FlightMapRoute?
    private var airportAnnotations: [Airport.ID: AirportMapAnnotation] = [:]
    private let airportMarkerViews = NSHashTable<AirportMarkerView>.weakObjects()
    private var airportRefreshTask: Task<Void, Never>?
    private var trail = FlightTrail()
    private var trailAircraftID: String?
    private var trailSections: [TrailSection] = []
    private var trailProjectionNeedsUpdate = true
    private var lastTrailFitRevision: Int

    private var hasPendingCameraCommand: Bool {
        lastRevision != store.cameraRevision || lastPerspectiveRevision != store.perspectiveRevision
    }

    private var activeRoute: FlightMapRoute? {
        selectedRoute?.flightID == store.selectedID ? selectedRoute : nil
    }

    private var mapLayoutMargins: UIEdgeInsets {
        let top: CGFloat = store.isDemoOverview ? 220 : 150
        if usesFixedToolbar {
            // MapKit adds 10 points below its attribution. Align its baseline with the sheet.
            let insets = safeAreaInsets
            // Reduce the side margin when the centered sheet leaves little room for Legal.
            let sideSpace = (bounds.width - 580) / 2
            let leftMargin = min(16, max(0, sideSpace - 100))
            return UIEdgeInsets(top: top + insets.top, left: leftMargin + insets.left,
                                bottom: max(0, insets.bottom - 10), right: 16 + insets.right)
        }
        // On narrow iPad windows MapKit already adds the window safe area, but
        // the map extends under the entire compact sheet.
        let attributionInset: CGFloat
        if UIDevice.current.userInterfaceIdiom == .pad {
            attributionInset = BottomSheet.compactHeight + 5
        } else {
            let bottomSafeAreaInset = window?.safeAreaInsets.bottom ?? 0
            attributionInset = BottomSheet.compactHeight + bottomSafeAreaInset - BottomSheet.mapBottomInset + 5
        }
        return UIEdgeInsets(top: top, left: 16, bottom: attributionInset, right: 16)
    }

    init(store: TrackerStore, mapStyle: AircraftMapStyle = .standard, locationControl: MapLocationControl? = nil) {
        self.store = store
        self.mapStyle = mapStyle
        self.locationControl = locationControl
        launchLocation = locationControl != nil && !store.isDemo && !store.isPreview ? .pending : nil
        lastTrailFitRevision = store.trailFitRevision
        super.init(frame: .zero)
        locationControl?.mapContainer = self
        map.delegate = self
        map.register(AirportMarkerView.self, forAnnotationViewWithReuseIdentifier: AirportMarkerView.reuseIdentifier)
        map.register(AirportMarkerView.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        map.tintColor = .systemBlue
        map.preferredConfiguration = mapStyle.configuration
        map.showsCompass = false
        map.isPitchEnabled = true
        map.isRotateEnabled = true
        map.layoutMargins = mapLayoutMargins
        addSubview(map)
        addSubview(userHeadingIndicator)
        trailView.isUserInteractionEnabled = false
        trailView.backgroundColor = .clear
        trailView.isOpaque = false
        addSubview(trailView)

        sceneView.scene = scene
        sceneView.backgroundColor = .clear
        sceneView.isOpaque = false
        sceneView.isUserInteractionEnabled = false
        sceneView.antialiasingMode = .multisampling4X
        sceneView.preferredFramesPerSecond = 60
        sceneView.rendersContinuously = false
        sceneView.autoenablesDefaultLighting = false
        sceneView.usesReverseZ = true
        camera.camera = SCNCamera()
        camera.camera?.wantsHDR = false
        scene.rootNode.addChildNode(camera)
        sceneView.pointOfView = camera
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 650
        scene.rootNode.addChildNode(ambient)
        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 1_200
        sun.eulerAngles = SCNVector3(-0.7, -0.5, 0)
        scene.rootNode.addChildNode(sun)
        addSubview(sceneView)
        hud.isUserInteractionEnabled = false
        hud.backgroundColor = .clear
        hud.isOpaque = false
        addSubview(hud)

        compass.compassVisibility = .adaptive
        addSubview(compass)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        map.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(viewportGestureChanged(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(viewportGestureChanged(_:)))
        let rotation = UIRotationGestureRecognizer(target: self, action: #selector(viewportGestureChanged(_:)))
        let zoomIn = UITapGestureRecognizer(target: self, action: #selector(viewportGestureChanged(_:)))
        zoomIn.numberOfTapsRequired = 2
        let zoomOut = UITapGestureRecognizer(target: self, action: #selector(viewportGestureChanged(_:)))
        zoomOut.numberOfTouchesRequired = 2
        for gesture in [pan, pinch, rotation, zoomIn, zoomOut] as [UIGestureRecognizer] {
            gesture.cancelsTouchesInView = false
            gesture.delegate = self
            map.addGestureRecognizer(gesture)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        map.layoutMargins = mapLayoutMargins
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let resized = !map.bounds.isEmpty && map.bounds.size != bounds.size
        if usesFixedToolbar, map.bounds.width != bounds.width {
            map.layoutMargins = mapLayoutMargins
        }
        map.frame = bounds
        trailView.frame = bounds
        sceneView.frame = bounds
        hud.frame = bounds
        let compassSize: CGFloat = 44
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let compassX = isRightToLeft
            ? bounds.minX + max(controlsInset, safeAreaInsets.left)
            : bounds.maxX - max(controlsInset, safeAreaInsets.right) - compassSize
        compass.frame = CGRect(x: compassX, y: bounds.minY + safeAreaInsets.top + AircraftMapView.topControlsInset,
                               width: compassSize, height: compassSize)
        updateHeadingOrientation()
        updateUserHeadingIndicator()
        trailProjectionNeedsUpdate = true
        if resized { noteViewportMovement() }
        scheduleAirportRefresh()
    }

    func updateAirportCatalog(_ catalog: AirportCatalog?, selectedRoute: FlightMapRoute? = nil) {
        let routeChanged = self.selectedRoute != selectedRoute
        guard airportCatalog !== catalog || routeChanged else { return }
        airportCatalog = catalog
        self.selectedRoute = selectedRoute
        if routeChanged { trailView.destinationLine = nil }
        if catalog == nil, selectedRoute == nil {
            cancelAirportRefresh()
            map.removeAnnotations(Array(airportAnnotations.values))
            airportAnnotations.removeAll()
        } else {
            if routeChanged { refreshAirportAnnotations() }
            scheduleAirportRefresh()
        }
    }

    private func scheduleAirportRefresh() {
        guard airportCatalog != nil || selectedRoute != nil,
              displayLink != nil, airportRefreshTask == nil else { return }
        // Coalesce viewport callbacks, including follow camera updates.
        airportRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            self.airportRefreshTask = nil
            self.refreshAirportAnnotations()
        }
    }

    private func cancelAirportRefresh() {
        airportRefreshTask?.cancel()
        airportRefreshTask = nil
    }

    private func refreshAirportAnnotations() {
        guard !hasPendingCameraCommand, !map.bounds.isEmpty else { return }
        let visible = map.visibleMapRect
        let padded = visible.insetBy(dx: -visible.width * 0.15, dy: -visible.height * 0.15)
        let size = Airport.Size.visible(at: map.camera.centerCoordinateDistance)
        let visibleAirports = airportCatalog?.airports(in: padded, upTo: size) ?? []
        var airports = Dictionary(uniqueKeysWithValues: visibleAirports.map { ($0.id, $0) })
        let routeAirports = activeRoute?.airports ?? []
        let highlighted = Set(routeAirports.map(\.id))
        for airport in routeAirports { airports[airport.id] = airport }

        let removedIDs = airportAnnotations.compactMap { id, annotation -> Airport.ID? in
            guard let airport = airports[id] else { return id }
            let isHighlighted = highlighted.contains(id)
            return annotation.isRouteAirport != isHighlighted || (isHighlighted && annotation.airport != airport) ? id : nil
        }
        let removed = removedIDs.compactMap { airportAnnotations.removeValue(forKey: $0) }
        if !removed.isEmpty { map.removeAnnotations(removed) }

        var added: [AirportMapAnnotation] = []
        for airport in airports.values where airportAnnotations[airport.id] == nil {
            let annotation = AirportMapAnnotation(airport: airport, isRouteAirport: highlighted.contains(airport.id))
            airportAnnotations[airport.id] = annotation
            added.append(annotation)
        }
        if !added.isEmpty { map.addAnnotations(added) }
    }

    func updateTrail(_ trail: FlightTrail, aircraftID: String?, fitRevision: Int) {
        trailAircraftID = aircraftID
        if self.trail != trail {
            self.trail = trail
            trailSections = trail.historySegments.flatMap(Self.trailSections).map(TrailSection.init)
            trailProjectionNeedsUpdate = true
        }
        if lastTrailFitRevision != fitRevision {
            lastTrailFitRevision = fitRevision
            fitTrail()
        }
    }

    private static func trailSections(for vertices: [FlightTrail.Vertex]) -> [[FlightTrail.Vertex]] {
        guard let first = vertices.first else { return [] }
        var sections: [[FlightTrail.Vertex]] = []
        var section = [first]
        for (previous, next) in zip(vertices, vertices.dropFirst()) {
            let from = previous.position.longitude
            let to = next.position.longitude
            if abs(to - from) > 180 {
                let delta = from.angleDelta(to: to)
                let edge = from > 0 ? 180.0 : -180.0
                let fraction = delta == 0 ? 0 : (edge - from) / delta
                if fraction > 0 {
                    section.append(previous.interpolated(to: next, fraction: fraction, longitude: edge))
                }
                if section.count > 1 { sections.append(section) }
                section = fraction < 1 ? [previous.interpolated(to: next, fraction: fraction, longitude: -edge)] : []
            }
            if section.last?.position == next.position {
                section[section.count - 1] = next
            } else {
                section.append(next)
            }
            if section.count == 64 {
                sections.append(section)
                section = [next]
            }
        }
        if section.count > 1 { sections.append(section) }
        return sections
    }

    private struct TrailSection {
        let vertices: [(coordinate: CLLocationCoordinate2D, color: UIColor)]
        let bounds: MKMapRect

        init(_ vertices: [FlightTrail.Vertex]) {
            self.vertices = vertices.map { ($0.position.coordinate, TrailAltitudePalette.color(at: $0.altitudeMeters)) }
            bounds = self.vertices.reduce(.null) { rect, vertex in
                let point = MKMapPoint(vertex.coordinate)
                return rect.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
            }
        }
    }

    private func updateTrailProjection() {
        guard trailProjectionNeedsUpdate else { return }
        trailProjectionNeedsUpdate = false
        guard !trailSections.isEmpty else {
            trailView.history = []
            return
        }
        let rect = map.visibleMapRect
        let visible = rect.insetBy(dx: -rect.width * 0.05, dy: -rect.height * 0.05)
        let worldWidth = MKMapRect.world.width
        let west = visible.offsetBy(dx: -worldWidth, dy: 0)
        let east = visible.offsetBy(dx: worldWidth, dy: 0)
        trailView.history = trailSections.compactMap { section in
            guard visible.intersects(section.bounds) || west.intersects(section.bounds) || east.intersects(section.bounds) else { return nil }
            return section.vertices.map {
                AircraftTrailView.Vertex(point: map.convert($0.coordinate, toPointTo: map), color: $0.color)
            }
        }
    }

    private func fitTrail() {
        let segments = trail.segments
        guard let last = segments.last?.last?.position, !bounds.isEmpty else { return }
        let anchor = MKMapPoint(last.coordinate).x
        let worldWidth = MKMapRect.world.width
        let rect = segments.joined().reduce(MKMapRect.null) { rect, vertex in
            let point = MKMapPoint(vertex.position.coordinate)
            // Include points on either side of the antimeridian in the same view.
            let x = anchor + (point.x - anchor).remainder(dividingBy: worldWidth)
            return rect.union(MKMapRect(x: x, y: point.y, width: 1, height: 1))
        }
        let minimumSpan = MKMapPointsPerMeterAtLatitude(last.latitude) * 2_000
        let framedRect = rect.insetBy(dx: -max(0, minimumSpan - rect.width) / 2,
                                      dy: -max(0, minimumSpan - rect.height) / 2)
        userMovedMap = false
        followDistance = nil
        stopUserTracking()
        map.camera = MKMapCamera(lookingAtCenter: map.centerCoordinate,
                                 fromDistance: map.camera.centerCoordinateDistance, pitch: 0, heading: 0)
        let safeInsets = window?.safeAreaInsets ?? safeAreaInsets
        let typeSize = DynamicTypeSize(traitCollection.preferredContentSizeCategory) ?? .large
        let availableHeight = max(0, bounds.height - safeInsets.top - safeInsets.bottom)
        let summaryHeight = FlightInspector.summaryHeight(for: typeSize, availableHeight: availableHeight)
        // MapKit applies edge padding in addition to the map's layout margins.
        let margins = map.layoutMargins
        let padding = UIEdgeInsets(top: max(0, safeInsets.top + AircraftMapView.topControlsInset + 54 - margins.top),
                                   left: max(0, safeInsets.left + 24 - margins.left),
                                   bottom: max(0, safeInsets.bottom + summaryHeight + 20 - margins.bottom),
                                   right: max(0, safeInsets.right + 24 - margins.right))
        map.setVisibleMapRect(framedRect, edgePadding: padding, animated: true)
    }

    func setActive(_ active: Bool) {
        guard active != (displayLink != nil) else { return }
        if active {
            let target = DisplayTarget(view: self)
            displayTarget = target
            let link = CADisplayLink(target: target, selector: #selector(DisplayTarget.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
            scheduleAirportRefresh()
            if locationControl != nil, !store.isPreview {
                let status = locationManager.authorizationStatus
                if launchLocation == .pending {
                    launchLocation = .locating
                    if status == .notDetermined { locationManager.requestWhenInUseAuthorization() }
                }
                updateLocationAuthorization(status)
            }
        } else {
            cancelAirportRefresh()
            lastViewportChange = nil
            activeViewportGestures.removeAll()
            store.cancelMapRefresh()
            displayLink?.invalidate()
            displayLink = nil
            displayTarget = nil
            sceneView.isPlaying = false
            setHeadingUpdatesEnabled(false)
        }
    }

    func changeUserTracking() {
        guard let locationControl, !store.isPreview else { return }
        launchLocation = nil
        let status = locationManager.authorizationStatus
        switch status {
        case .notDetermined:
            followsWhenAuthorized = true
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            updateLocationAuthorization(status)
            startUserTracking(map.userTrackingMode == .follow ? .followWithHeading : .follow)
        default:
            locationControl.showsPermissionAlert = true
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        updateLocationAuthorization(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading heading: CLHeading) {
        guard isUpdatingHeading else { return }
        let direction = heading.trueHeading >= 0 ? heading.trueHeading : heading.magneticHeading
        userHeading = heading.headingAccuracy >= 0 && (0..<360).contains(direction) ? direction : nil
        updateUserHeadingIndicator()
    }

    private func updateLocationAuthorization(_ status: CLAuthorizationStatus) {
        let isAuthorized = status == .authorizedWhenInUse || status == .authorizedAlways
        if map.showsUserLocation != isAuthorized { map.showsUserLocation = isAuthorized }
        setHeadingUpdatesEnabled(isAuthorized && displayLink != nil && CLLocationManager.headingAvailable())
        if isAuthorized, followsWhenAuthorized {
            followsWhenAuthorized = false
            startUserTracking(.follow)
        } else if isAuthorized {
            centerOnLaunchLocation(map.userLocation.location)
        } else if status != .notDetermined {
            launchLocation = nil
            stopUserTracking()
        }
    }

    private func centerOnLaunchLocation(_ location: CLLocation?) {
        guard launchLocation != nil, displayLink != nil, map.showsUserLocation, !store.isDemo,
              store.selectedID == nil, let location, location.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(location.coordinate),
              location.timestamp.timeIntervalSinceNow >= -60 else { return }
        launchLocation = nil
        store.overviewCenter = GeoPoint(location.coordinate)
        // The first camera command uses the updated overview center if it hasn't run yet.
        if lastRevision != -1 { map.setCenter(location.coordinate, animated: false) }
    }

    private func setHeadingUpdatesEnabled(_ enabled: Bool) {
        guard enabled != isUpdatingHeading else { return }
        isUpdatingHeading = enabled
        if enabled {
            updateHeadingOrientation()
            locationManager.startUpdatingLocation()
            locationManager.startUpdatingHeading()
        } else {
            locationManager.stopUpdatingHeading()
            locationManager.stopUpdatingLocation()
            userHeading = nil
            userHeadingIndicator.isHidden = true
        }
    }

    private func updateHeadingOrientation() {
        guard isUpdatingHeading, let scene = window?.windowScene else { return }
        let orientation: CLDeviceOrientation
        switch scene.effectiveGeometry.interfaceOrientation {
        case .portrait: orientation = .portrait
        case .portraitUpsideDown: orientation = .portraitUpsideDown
        case .landscapeLeft: orientation = .landscapeRight
        case .landscapeRight: orientation = .landscapeLeft
        default: return
        }
        if locationManager.headingOrientation != orientation {
            locationManager.headingOrientation = orientation
            userHeading = nil
        }
    }

    private func updateUserHeadingIndicator() {
        guard let userHeading, map.showsUserLocation, let location = map.userLocation.location else {
            userHeadingIndicator.isHidden = true
            return
        }
        userHeadingIndicator.show(at: GeoPoint(location.coordinate), heading: userHeading, on: map)
    }

    private func startUserTracking(_ mode: MKUserTrackingMode) {
        applyCameraCommand()
        store.isFollowing = false
        followDistance = nil
        userMovedMap = true
        map.setUserTrackingMode(mode, animated: true)
    }

    private func stopUserTracking() {
        followsWhenAuthorized = false
        if map.userTrackingMode != .none { map.setUserTrackingMode(.none, animated: false) }
    }

    func applyCameraCommand(at date: Date = .now) {
        guard hasPendingCameraCommand else { return }
        let revision = store.cameraRevision
        let perspectiveRevision = store.perspectiveRevision
        let needsReframe = lastRevision != revision
        isApplyingInitialCamera = lastRevision == -1
        defer {
            lastRevision = revision
            lastPerspectiveRevision = perspectiveRevision
            lastCameraWasDemo = store.isDemo
            isApplyingInitialCamera = false
        }
        trailProjectionNeedsUpdate = true
        let demoOverview = store.isDemoOverview
        let pitch: CGFloat = store.is3D ? (demoOverview ? 30 : 58) : 0
        if !needsReframe {
            setCameraPitch(pitch)
            return
        }

        if store.isDemo && !lastCameraWasDemo && !isApplyingInitialCamera {
            liveCameraBeforeDemo = map.camera
        }
        userMovedMap = false
        followDistance = nil
        if !isApplyingInitialCamera { launchLocation = nil }
        stopUserTracking()
        // Assign from configured values so a camera change cannot reapply effective safe-area insets.
        map.layoutMargins = mapLayoutMargins
        if !store.isDemo, let liveCameraBeforeDemo {
            self.liveCameraBeforeDemo = nil
            map.setCamera(liveCameraBeforeDemo, animated: false)
            store.overviewCenter = GeoPoint(map.centerCoordinate)
            store.is3D = map.camera.pitch > 0.5
            noteViewportMovement()
            return
        }
        if store.isFollowing, let track = store.selected {
            let pose = track.pose(at: date)
            startFollowing(pose, pitch: pitch)
            if store.scanArea?.contains(pose.position) == false { noteViewportMovement() }
        } else if let airport = store.selectedAirport {
            centerAirport(airport, pitch: pitch)
            noteViewportMovement()
        } else if store.selectedID == nil {
            // Account for the demo altitude and leave room below the last row for labels.
            let center = demoOverview
                ? GeoPoint.frankfurt.destination(meters: DemoFlights.referenceAltitude * tan(Double(pitch).radians) - 900, bearing: 0)
                : store.overviewCenter
            let distance = demoOverview ? 32_000.0 : 180_000
            map.setCamera(MKMapCamera(lookingAtCenter: center.coordinate, fromDistance: distance,
                                     pitch: pitch, heading: 0), animated: false)
        } else {
            setCameraPitch(pitch)
        }
    }

    private func centerAirport(_ airport: Airport, pitch: CGFloat) {
        let visibleHeight = bounds.height - BottomSheet.expandedHeight - (window?.safeAreaInsets.bottom ?? 0)
        let anchor = SIMD2<Double>(bounds.midX, max(visibleHeight / 2, bounds.height * 0.2))
        let position = GeoPoint(airport.coordinate)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        map.setCamera(MKMapCamera(lookingAtCenter: airport.coordinate, fromDistance: 18_000,
                                 pitch: pitch, heading: map.camera.heading), animated: false)
        let camera = map.camera
        if let center = cameraCenter(for: position, altitude: 0, at: anchor, projection: mapProjection(for: camera)) {
            camera.centerCoordinate = center
            map.setCamera(camera, animated: false)
        }
        CATransaction.commit()
    }

    private func startFollowing(_ pose: FlightPose, pitch: CGFloat) {
        let heading = map.camera.heading
        let distance = max(5_000, pose.altitude / cos(Double(pitch).radians) + 5_000)
        let center = target(for: pose, pitch: pitch, heading: heading)

        // Measure the zoomed projection and apply the tracking anchor in the same render transaction.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        map.setCamera(MKMapCamera(lookingAtCenter: center, fromDistance: distance, pitch: pitch, heading: heading), animated: false)
        let camera = map.camera
        if let projection = mapProjection(for: camera) {
            camera.centerCoordinate = followTarget(for: pose, camera: camera, distance: camera.centerCoordinateDistance, projection: projection)
            map.setCamera(camera, animated: false)
        }
        followDistance = map.camera.centerCoordinateDistance
        CATransaction.commit()
    }

    private func setCameraPitch(_ pitch: CGFloat) {
        let current = map.camera
        let distance = current.centerCoordinateDistance
        if store.isFollowing { followDistance = distance }
        map.setCamera(MKMapCamera(lookingAtCenter: current.centerCoordinate, fromDistance: distance,
                                 pitch: pitch, heading: current.heading), animated: false)
    }

    private func target(for pose: FlightPose, pitch: CGFloat, heading: Double) -> CLLocationCoordinate2D {
        // MapKit targets the ground. Aim beyond the aircraft so its true altitude stays in frame.
        pose.position.destination(meters: pose.altitude * tan(Double(pitch).radians), bearing: heading).coordinate
    }

    private func followTarget(for pose: FlightPose, camera: MKMapCamera, distance: Double, projection: MapProjection?) -> CLLocationCoordinate2D {
        let anchor = SIMD2<Double>(bounds.midX, bounds.minY + bounds.height * 0.375)
        let altitude = distance < TrackerStore.modelThreshold ? pose.altitude : 0
        return cameraCenter(for: pose.position, altitude: altitude, at: anchor, projection: projection)
            ?? target(for: pose, pitch: camera.pitch, heading: camera.heading)
    }

    private func cameraCenter(for position: GeoPoint, altitude: Double, at anchor: SIMD2<Double>,
                              projection: MapProjection?) -> CLLocationCoordinate2D? {
        guard let offset = projection?.horizontalPosition(at: anchor, altitude: altitude) else {
            return nil
        }
        return position.destination(meters: hypot(offset.x, offset.y), bearing: atan2(-offset.x, -offset.y).degrees).coordinate
    }

    func mapProjection(for camera: MKMapCamera) -> MapProjection? {
        let center = MKMapPoint(camera.centerCoordinate)
        let metersPerPoint = MKMetersPerMapPointAtLatitude(camera.centerCoordinate.latitude)
        let sample = min(8_000, max(100, camera.centerCoordinateDistance * 0.08))
        let offsets: [SIMD2<Double>] = [SIMD2(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)]
        let samples = offsets.map { offset -> SIMD2<Double> in
            let point = MKMapPoint(x: center.x + offset.x * sample / metersPerPoint, y: center.y - offset.y * sample / metersPerPoint)
            let screen = map.convert(point.coordinate, toPointTo: map)
            return SIMD2(screen.x, screen.y)
        }
        return MapProjection(screenPoints: samples, sampleMeters: sample,
                             width: bounds.width, height: bounds.height,
                             heading: camera.heading, pitch: Double(camera.pitch), cameraDistance: camera.centerCoordinateDistance)
    }

    func renderFrame(at date: Date, timestamp: CFTimeInterval) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let cameraChanged = hasPendingCameraCommand
        applyCameraCommand(at: date)
        if !cameraChanged, let lastViewportChange, activeViewportGestures.isEmpty,
           timestamp - lastViewportChange >= Self.viewportSettleTime {
            self.lastViewportChange = nil
            updateScanArea(at: date)
            store.mapSettled()
        }
        let tracks = store.renderTracks(at: date)
        // Advance the follow camera and the model from the same pose on every render frame.
        if !cameraChanged, lastViewportChange == nil, store.isFollowing,
           let selected = tracks.first(where: { $0.id == store.selectedID }) {
            let pose = selected.pose(at: date)
            let current = map.camera
            let distance = followDistance ?? current.centerCoordinateDistance
            let center = followTarget(for: pose, camera: current, distance: distance, projection: followProjection)
            map.setCamera(MKMapCamera(lookingAtCenter: center,
                                     fromDistance: distance, pitch: current.pitch, heading: current.heading), animated: false)
            trailProjectionNeedsUpdate = true
        }
        let mapCamera = map.camera
        let distance = mapCamera.centerCoordinateDistance
        updateTrailProjection()
        trailView.lineWidth = AircraftTrailView.lineWidth(cameraDistance: distance)
        // Give the first camera position a frame to update MapKit's visible rectangle.
        if !cameraChanged, timestamp > nextStatusUpdate {
            updateScanArea(at: date)
            nextStatusUpdate = timestamp + 0.3
        }
        let origin = MKMapPoint(mapCamera.centerCoordinate)
        let metersPerPoint = MKMetersPerMapPointAtLatitude(mapCamera.centerCoordinate.latitude)
        let projection = mapProjection(for: mapCamera)
        followProjection = store.isFollowing ? projection : nil
        let useModels = distance < TrackerStore.modelThreshold && projection != nil
        sceneView.isHidden = !useModels
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        SCNTransaction.disableActions = true
        if let projection {
            camera.simdTransform = projection.cameraTransform
            camera.camera?.projectionTransform = SCNMatrix4(projection.cameraProjectionMatrix)
        }

        let ids = Set(tracks.map(\.id))
        for id in Array(nodes.keys) where !ids.contains(id) { nodes.removeValue(forKey: id)?.node.removeFromParentNode() }
        var markers: [AircraftHUDView.Marker] = []
        var liveTrail: AircraftTrailView.LiveTrail?
        var destinationLine: AircraftTrailView.DestinationLine?
        let destination = activeRoute?.destination.map { map.convert($0.coordinate, toPointTo: map) }
        let showDemoLabels = store.isDemoOverview
        for track in tracks {
            let pose = track.pose(at: date)
            let point = MKMapPoint(pose.position.coordinate)
            let x = (point.x - origin.x) * metersPerPoint
            let north = (origin.y - point.y) * metersPerPoint
            let selected = track.id == store.selectedID
            let ground = map.convert(pose.position.coordinate, toPointTo: map)
            if selected, let destination {
                destinationLine = AircraftTrailView.DestinationLine(from: ground, to: destination, clippedTo: bounds)
            }
            if selected, track.id == trailAircraftID, let tip = trail.tip(at: date) {
                let lastFix = trailVertex(tip.lastFix)
                liveTrail = AircraftTrailView.LiveTrail(
                    start: tip.start.map(trailVertex),
                    lastFix: lastFix,
                    head: .init(point: ground, color: TrailAltitudePalette.color(at: pose.altitude))
                )
            }
            var screen = ground
            var inFront = true
            let appearance = useModels || showDemoLabels ? track.appearance : nil
            if useModels, let projection, let appearance {
                let p = projection.project(east: x, north: north, altitude: pose.altitude)
                screen = CGPoint(x: p.x, y: p.y)
                inFront = p.z > 0.001
                let node: SCNNode
                if let existing = nodes[track.id], existing.appearance == appearance {
                    node = existing.node
                } else {
                    nodes[track.id]?.node.removeFromParentNode()
                    node = models.makeNode(for: appearance)
                    scene.rootNode.addChildNode(node)
                    nodes[track.id] = (appearance, node)
                }
                node.simdPosition = SIMD3(Float(x), Float(pose.altitude), Float(-north))
                node.simdOrientation = simd_quatf(angle: Float(-pose.heading.radians), axis: SIMD3(0, 1, 0))
                    * simd_quatf(angle: Float(pose.pitch.radians), axis: SIMD3(1, 0, 0))
                    * simd_quatf(angle: Float(-pose.roll.radians), axis: SIMD3(0, 0, 1))
                node.simdScale = SIMD3(repeating: Float(store.modelScale))
                node.opacity = date.timeIntervalSince(track.flight.observedAt) > 90 ? 0.4 : 1
                node.isHidden = !inFront
            }
            if inFront, screen.x.isFinite, screen.y.isFinite, bounds.insetBy(dx: -60, dy: -60).contains(screen) {
                markers.append(.init(id: track.id, point: screen, ground: ground, heading: pose.heading - map.camera.heading,
                                     label: showDemoLabels ? (appearance?.airframe.displayName ?? track.flight.callsign) : track.flight.callsign,
                                     selected: selected, isModel: useModels, icon: track.mapIcon, showLabel: showDemoLabels,
                                     labelOffset: showDemoLabels ? 12 : 35))
            }
        }
        SCNTransaction.commit()
        if let selectedIndex = markers.firstIndex(where: \.selected) {
            markers.append(markers.remove(at: selectedIndex))
        }
        hud.markers = markers
        hud.cameraDistance = distance
        trailView.liveTrail = liveTrail
        trailView.destinationLine = destinationLine
        hud.columnHeaders = showDemoLabels ? DemoFlights.columnHeaders.compactMap { header in
            let point = MKMapPoint(header.position.coordinate)
            let east = (point.x - origin.x) * metersPerPoint
            let north = (origin.y - point.y) * metersPerPoint
            if useModels, let projection {
                let p = projection.project(east: east, north: north, altitude: DemoFlights.referenceAltitude)
                guard p.z > 0.001 else { return nil }
                return (point: CGPoint(x: p.x, y: p.y), title: header.title)
            }
            return (point: map.convert(header.position.coordinate, toPointTo: map), title: header.title)
        } : []
        hud.setNeedsDisplay()
        // A single main-thread frame loop owns SceneKit mutations; no render-delegate races.
        sceneView.setNeedsDisplay()
    }

    private func trailVertex(_ vertex: FlightTrail.Vertex) -> AircraftTrailView.Vertex {
        .init(point: map.convert(vertex.position.coordinate, toPointTo: map),
              color: TrailAltitudePalette.color(at: vertex.altitudeMeters))
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        handleMapTap(at: recognizer.location(in: map))
    }

    func handleMapTap(at point: CGPoint) {
        let p = map.convert(point, to: hud)
        if let marker = hud.markers.min(by: { hypot($0.point.x - p.x, $0.point.y - p.y) < hypot($1.point.x - p.x, $1.point.y - p.y) }),
           hypot(marker.point.x - p.x, marker.point.y - p.y) < 40 {
            launchLocation = nil
            store.select(marker.id)
            return
        }

        var hit = map.hitTest(point, with: nil)
        while let view = hit, view !== map {
            if let marker = view as? AirportMarkerView, let annotation = marker.annotation {
                activateAirportAnnotation(annotation)
                return
            }
            hit = view.superview
        }
        // MapKit can draw markers in an internal container that handles UIKit hit-testing.
        let marker = airportMarkerViews.allObjects.compactMap { view -> (annotation: any MKAnnotation, distance: CGFloat)? in
            guard let annotation = view.annotation, view.cluster == nil,
                  !view.isHidden, view.alpha > 0.01, view.isDescendant(of: map),
                  !view.bounds.isEmpty else { return nil }
            let location = view.convert(point, from: map)
            guard view.bounds.insetBy(dx: -4, dy: -4).contains(location) else { return nil }
            return (annotation, hypot(location.x - view.bounds.midX, location.y - view.bounds.midY))
        }.min { $0.distance < $1.distance }
        if let marker { activateAirportAnnotation(marker.annotation) }
    }

    private func activateAirportAnnotation(_ annotation: any MKAnnotation) {
        launchLocation = nil
        if let annotation = annotation as? AirportMapAnnotation {
            store.selectAirport(annotation.airport)
        } else if let cluster = annotation as? MKClusterAnnotation {
            store.isFollowing = false
            followDistance = nil
            stopUserTracking()
            userMovedMap = true
            map.showAnnotations(cluster.memberAnnotations, animated: true)
        }
    }

    @objc private func viewportGestureChanged(_ recognizer: UIGestureRecognizer) {
        let id = ObjectIdentifier(recognizer)
        switch recognizer.state {
        case .began, .changed:
            launchLocation = nil
            activeViewportGestures.insert(id)
            if recognizer is UIPanGestureRecognizer, recognizer.state == .began {
                userMovedMap = true
                store.isFollowing = false
                followDistance = nil
                if recognizer.numberOfTouches == 1 { stopUserTracking() }
            }
            noteViewportMovement()
        case .ended:
            launchLocation = nil
            activeViewportGestures.remove(id)
            noteViewportMovement()
        case .cancelled, .failed:
            if activeViewportGestures.remove(id) != nil { noteViewportMovement() }
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        let airportAnnotation = annotation as? AirportMapAnnotation
        let airport = airportAnnotation?.airport
        let isHighlighted = airportAnnotation?.isRouteAirport == true
        let cluster = annotation as? MKClusterAnnotation
        guard airport != nil || cluster != nil else { return nil }
        let reuseIdentifier = cluster == nil ? AirportMarkerView.reuseIdentifier : MKMapViewDefaultClusterAnnotationViewReuseIdentifier
        guard let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuseIdentifier,
                                                               for: annotation) as? AirportMarkerView else { return nil }
        view.markerTintColor = isHighlighted ? TrackerTheme.accentColor : TrackerTheme.indigoColor
        view.glyphTintColor = isHighlighted ? TrackerTheme.surfaceColor : .white
        view.displayPriority = isHighlighted ? .required : .defaultLow
        view.titleVisibility = isHighlighted ? .visible : .adaptive
        view.transform = isHighlighted ? CGAffineTransform(scaleX: 1.25, y: 1.25) : .identity
        view.canShowCallout = false
        view.clusteringIdentifier = airport == nil || isHighlighted ? nil : AirportMarkerView.reuseIdentifier
        if let cluster {
            view.glyphImage = nil
            view.glyphText = cluster.memberAnnotations.count.formatted()
        } else {
            view.glyphText = nil
            view.glyphImage = UIImage(systemName: "airplane")
        }
        view.isAccessibilityElement = true
        view.accessibilityTraits = .button
        view.accessibilityLabel = airport.map { "\($0.name), \($0.displayCode)" }
            ?? "\(cluster?.memberAnnotations.count ?? 0) airports"
        view.onActivate = { [weak self] in self?.activateAirportAnnotation(annotation) }
        airportMarkerViews.add(view)
        return view
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        // The shared map tap handler orders aircraft and airport selection.
        guard view is AirportMarkerView, let annotation = view.annotation else { return }
        mapView.deselectAnnotation(annotation, animated: false)
    }

    func mapView(_ mapView: MKMapView, didChange mode: MKUserTrackingMode, animated: Bool) {
        if locationControl?.trackingMode != mode { locationControl?.trackingMode = mode }
    }

    func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
        centerOnLaunchLocation(userLocation.location)
        updateUserHeadingIndicator()
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        updateUserHeadingIndicator()
        syncPerspective(with: mapView.camera)
        if store.isFollowing {
            followDistance = mapView.camera.centerCoordinateDistance
        } else {
            if userMovedMap, !store.isDemo { store.overviewCenter = GeoPoint(mapView.centerCoordinate) }
            updateScanArea(at: .now)
        }
        if lastViewportChange != nil { noteViewportMovement() }
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        scheduleAirportRefresh()
        updateUserHeadingIndicator()
        syncPerspective(with: mapView.camera)
        trailProjectionNeedsUpdate = true
        if !store.isFollowing || lastViewportChange != nil { noteViewportMovement() }
    }

    private func syncPerspective(with camera: MKMapCamera) {
        // A pending camera command still needs the perspective requested by the app.
        guard !hasPendingCameraCommand, lastTrailFitRevision == store.trailFitRevision else { return }
        let is3D = camera.pitch > 0.5
        if store.is3D != is3D { store.is3D = is3D }
    }

    private func noteViewportMovement() {
        guard displayLink != nil, !store.isDemo, !isApplyingInitialCamera else { return }
        lastViewportChange = CACurrentMediaTime()
        store.mapMoved()
    }

    private func updateScanArea(at date: Date) {
        guard !hasPendingCameraCommand, !store.isDemo, !map.bounds.isEmpty,
              CLLocationCoordinate2DIsValid(map.centerCoordinate) else { return }
        let rect = map.visibleMapRect
        let world = MKMapRect.world
        guard !rect.isNull, !rect.isEmpty, rect.width.isFinite, rect.height.isFinite else { return }

        let screen = map.bounds
        var corners = [
            CGPoint(x: screen.minX, y: screen.minY),
            CGPoint(x: screen.maxX, y: screen.minY),
            CGPoint(x: screen.minX, y: screen.maxY),
            CGPoint(x: screen.maxX, y: screen.maxY)
        ].map { map.convert($0, toCoordinateFrom: map) }
        if !corners.allSatisfy(CLLocationCoordinate2DIsValid) {
            // A corner can point above the ground when the map is tilted.
            corners = [rect.minX, rect.maxX].flatMap { x in
                let wrappedX = x - floor(x / world.width) * world.width
                return [rect.minY, rect.maxY].map { y in
                    MKMapPoint(x: wrappedX, y: min(world.maxY, max(world.minY, y))).coordinate
                }
            }
        }
        guard corners.allSatisfy(CLLocationCoordinate2DIsValid) else { return }

        var aircraft: [GeoPoint] = []
        if let selected = store.selected {
            let position = selected.pose(at: date).position
            if store.isFollowing || screen.contains(map.convert(position.coordinate, toPointTo: map)) {
                aircraft = [position, selected.flight.position]
            }
        }
        store.updateScanArea(ScanArea(center: GeoPoint(map.centerCoordinate), corners: corners.map(GeoPoint.init),
                                     keeping: aircraft, spansWorld: rect.width >= world.width / 2))
    }

    @MainActor private final class DisplayTarget: NSObject {
        weak var view: AircraftMapContainer?
        init(view: AircraftMapContainer) { self.view = view }
        @objc func tick(_ link: CADisplayLink) { view?.renderFrame(at: .now, timestamp: link.timestamp) }
    }
}

private final class AirportMapAnnotation: NSObject, MKAnnotation {
    let airport: Airport
    let isRouteAirport: Bool
    var coordinate: CLLocationCoordinate2D { airport.coordinate }
    var title: String? { airport.displayCode }

    init(airport: Airport, isRouteAirport: Bool) {
        self.airport = airport
        self.isRouteAirport = isRouteAirport
    }
}

private final class AirportMarkerView: MKMarkerAnnotationView {
    static let reuseIdentifier = "Airport"
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let onActivate else { return super.accessibilityActivate() }
        onActivate()
        return true
    }
}

final class UserHeadingIndicator: UIView {
    private static let radius: CGFloat = 48

    init() {
        let diameter = Self.radius * 2
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isHidden = true

        let origin = CGPoint(x: bounds.midX, y: bounds.midY)
        let startAngle: CGFloat = -.pi / 2 - .pi / 9
        let endAngle: CGFloat = -.pi / 2 + .pi / 9
        let path = UIBezierPath(arcCenter: origin, radius: Self.radius, startAngle: startAngle,
                                endAngle: endAngle, clockwise: true)
        // Leave a gap for the native location dot and its white rim.
        path.addArc(withCenter: origin, radius: 12, startAngle: endAngle, endAngle: startAngle, clockwise: false)
        path.close()
        let mask = CAShapeLayer()
        mask.frame = bounds
        mask.path = path.cgPath

        let tint = UIColor.systemBlue
        let gradient = CAGradientLayer()
        gradient.frame = bounds
        gradient.startPoint = CGPoint(x: 0.5, y: 0.38)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        gradient.colors = [tint.withAlphaComponent(0.55).cgColor, tint.withAlphaComponent(0).cgColor]
        gradient.mask = mask
        layer.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(at location: GeoPoint, heading: CLLocationDirection, on map: MKMapView) {
        let origin = map.convert(location.coordinate, toPointTo: map)
        guard map.bounds.contains(origin) else {
            isHidden = true
            return
        }
        // Project the bearing through MapKit so the indicator follows map rotation and perspective.
        let distance = max(10, map.camera.centerCoordinateDistance * 0.001)
        let ahead = location.destination(meters: distance, bearing: heading)
        let point = map.convert(ahead.coordinate, toPointTo: map)
        let dx = point.x - origin.x
        let dy = point.y - origin.y
        guard dx.isFinite, dy.isFinite, abs(dx) + abs(dy) > 0 else {
            isHidden = true
            return
        }
        center = origin
        transform = CGAffineTransform(rotationAngle: atan2(dx, -dy))
        isHidden = false
    }
}

extension GeoPoint {
    init(_ coordinate: CLLocationCoordinate2D) {
        self.init(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

enum TrailAltitudePalette {
    struct Stop {
        let feet: Double
        let rgb: SIMD3<Double>

        init(_ feet: Double, _ hex: UInt32) {
            self.feet = feet
            rgb = SIMD3(Double(hex >> 16), Double((hex >> 8) & 255), Double(hex & 255)) / 255
        }

        var color: UIColor { TrailAltitudePalette.color(rgb) }
    }

    static let stops = [
        Stop(0, 0x667BEF),
        Stop(10_000, 0x53ADEE),
        Stop(20_000, 0x50DDD3),
        Stop(30_000, 0xACEB9D),
        Stop(40_000, 0xFFE381)
    ]
    private static let unknown = Stop(0, 0x9CA6B5)

    static func color(at altitudeMeters: Double?) -> UIColor {
        guard let altitudeMeters, altitudeMeters.isFinite else { return unknown.color }
        let feet = max(0, altitudeMeters / 0.3048)
        guard let upper = stops.firstIndex(where: { $0.feet >= feet }) else { return stops[stops.count - 1].color }
        guard upper > 0 else { return stops[0].color }
        let low = stops[upper - 1]
        let high = stops[upper]
        let fraction = (feet - low.feet) / (high.feet - low.feet)
        return color(low.rgb + (high.rgb - low.rgb) * fraction)
    }

    private static func color(_ rgb: SIMD3<Double>) -> UIColor {
        UIColor(red: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
    }
}

@MainActor
final class AircraftTrailView: UIView {
    struct Vertex: Equatable {
        let point: CGPoint
        let color: UIColor
    }

    struct LiveTrail: Equatable {
        let start: Vertex?
        let lastFix: Vertex
        let head: Vertex
    }

    struct DestinationLine: Equatable {
        let start: CGPoint
        let end: CGPoint

        init?(from start: CGPoint, to end: CGPoint, clippedTo bounds: CGRect) {
            let dx = end.x - start.x
            let dy = end.y - start.y
            guard dx.isFinite, dy.isFinite, dx != 0 || dy != 0 else { return nil }
            // Clip before stroking so an offscreen destination does not generate offscreen dashes.
            let edges = [(-dx, start.x - bounds.minX), (dx, bounds.maxX - start.x),
                         (-dy, start.y - bounds.minY), (dy, bounds.maxY - start.y)]
            var first: CGFloat = 0
            var last: CGFloat = 1
            for (direction, distance) in edges {
                if direction < 0 {
                    first = max(first, distance / direction)
                } else if direction > 0 {
                    last = min(last, distance / direction)
                } else if distance < 0 {
                    return nil
                }
            }
            guard first < last else { return nil }
            self.start = CGPoint(x: start.x + first * dx, y: start.y + first * dy)
            self.end = CGPoint(x: start.x + last * dx, y: start.y + last * dy)
        }
    }

    var history: [[Vertex]] = [] {
        didSet { setNeedsDisplay() }
    }
    var liveTrail: LiveTrail? {
        didSet { if liveTrail != oldValue { setNeedsDisplay() } }
    }
    var destinationLine: DestinationLine? {
        didSet { if destinationLine != oldValue { setNeedsDisplay() } }
    }
    var lineWidth: CGFloat = 2.5 {
        didSet { if lineWidth != oldValue { setNeedsDisplay() } }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if let destinationLine {
            context.saveGState()
            context.setStrokeColor(UIColor.systemGray.cgColor)
            context.setLineWidth(1.75)
            context.setLineCap(.round)
            context.setLineDash(phase: 0, lengths: [6, 5])
            context.move(to: destinationLine.start)
            context.addLine(to: destinationLine.end)
            context.strokePath()
            context.restoreGState()
        }
        for section in history {
            for (start, end) in zip(section, section.dropFirst()) {
                drawEdge(from: start, to: end, in: context)
            }
        }
        if let liveTrail {
            if let start = liveTrail.start { drawEdge(from: start, to: liveTrail.lastFix, in: context) }
            drawEdge(from: liveTrail.lastFix, to: liveTrail.head, in: context)
        }
    }

    static func lineWidth(cameraDistance: Double) -> CGFloat {
        let zoom = min(1, max(0, log(max(cameraDistance, 35_000) / 35_000) / log(200_000.0 / 35_000)))
        return CGFloat(2.5 - 1.25 * zoom)
    }

    private func drawEdge(from start: Vertex, to end: Vertex, in context: CGContext) {
        let length = hypot(end.point.x - start.point.x, end.point.y - start.point.y)
        guard length.isFinite, length > 0 else { return }
        context.saveGState()
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.move(to: start.point)
        context.addLine(to: end.point)
        if start.color != end.color,
           let gradient = CGGradient(colorsSpace: nil, colors: [start.color.cgColor, end.color.cgColor] as CFArray, locations: [0, 1]) {
            context.replacePathWithStrokedPath()
            context.clip()
            context.drawLinearGradient(gradient, start: start.point, end: end.point,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        } else {
            context.setStrokeColor(end.color.cgColor)
            context.strokePath()
        }
        context.restoreGState()
    }
}

@MainActor
final class AircraftHUDView: UIView {
    struct Marker {
        let id: String
        let point: CGPoint
        let ground: CGPoint
        let heading: Double
        let label: String
        let selected: Bool
        let isModel: Bool
        let icon: AircraftMapIcon
        let showLabel: Bool
        let labelOffset: CGFloat
    }
    var markers: [Marker] = []
    var columnHeaders: [(point: CGPoint, title: String)] = []
    var cameraDistance = TrackerStore.modelThreshold
    private static let lightMarkerColors = (
        fill: UIColor(red: 39 / 255, green: 55 / 255, blue: 120 / 255, alpha: 1),
        outline: UIColor(red: 245 / 255, green: 247 / 255, blue: 1, alpha: 1)
    )
    private static let darkMarkerColors = (
        fill: TrackerTheme.periwinkleColor,
        outline: UIColor(red: 20 / 255, green: 29 / 255, blue: 54 / 255, alpha: 1)
    )
    private static let markerOutlineWidth: CGFloat = 1.55
    private static let lightGenericPlane = makeGenericPlane(fill: lightMarkerColors.fill, outline: lightMarkerColors.outline)
    private static let darkGenericPlane = makeGenericPlane(fill: darkMarkerColors.fill, outline: darkMarkerColors.outline)

    private static func makeGenericPlane(fill: UIColor, outline: UIColor) -> UIImage? {
        let size = AircraftMapIcon.canvasSize
        let configuration = UIImage.SymbolConfiguration(pointSize: size, weight: .bold)
        guard let symbol = UIImage(systemName: "airplane", withConfiguration: configuration) else { return nil }
        let fillImage = symbol.withTintColor(fill, renderingMode: .alwaysOriginal)
        let outlineImage = symbol.withTintColor(outline, renderingMode: .alwaysOriginal)
        let radius = markerOutlineWidth / 2
        let imageSize = size + markerOutlineWidth
        let bounds = CGRect(x: radius, y: radius, width: size, height: size)
        return UIGraphicsImageRenderer(size: CGSize(width: imageSize, height: imageSize)).image { _ in
            // Render the halo once per appearance so the fallback stays cheap to draw.
            for step in 0..<8 {
                let angle = CGFloat(step) * .pi / 4
                outlineImage.draw(in: bounds.offsetBy(dx: radius * cos(angle), dy: radius * sin(angle)))
            }
            fillImage.draw(in: bounds)
        }
    }

    static func planeIconSize(cameraDistance: Double) -> CGFloat {
        let zoomScale = TrackerStore.modelThreshold / max(cameraDistance, TrackerStore.modelThreshold)
        return max(11, 26 * CGFloat(pow(zoomScale, 0.25)))
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let labelColor = UIColor.label.resolvedColor(with: traitCollection)
        let labelBackground = TrackerTheme.surfaceColor.resolvedColor(with: traitCollection)
        let selectionColor = TrackerTheme.accentColor.resolvedColor(with: traitCollection)
        let isDark = traitCollection.userInterfaceStyle == .dark
        let markerColors = isDark ? Self.darkMarkerColors : Self.lightMarkerColors
        let planeIconSize = Self.planeIconSize(cameraDistance: cameraDistance)
        let showsPlaneDetails = cameraDistance <= 230_000
        for marker in markers {
            if marker.selected {
                context.setStrokeColor(selectionColor.withAlphaComponent(0.65).cgColor)
                context.setLineWidth(1)
                if marker.isModel {
                    context.move(to: marker.ground)
                    context.addLine(to: marker.point)
                    context.strokePath()
                    context.strokeEllipse(in: CGRect(x: marker.ground.x - 5, y: marker.ground.y - 5, width: 10, height: 10))
                }
                context.strokeEllipse(in: CGRect(x: marker.point.x - 31, y: marker.point.y - 31, width: 62, height: 62))
            }
            if !marker.isModel {
                let size = marker.selected ? max(18, planeIconSize) : planeIconSize
                context.saveGState()
                context.translateBy(x: marker.point.x, y: marker.point.y)
                let scale = size / AircraftMapIcon.canvasSize
                if let silhouette = marker.icon.silhouette {
                    context.rotate(by: CGFloat(marker.heading.radians))
                    context.scaleBy(x: scale, y: scale)
                    context.setLineJoin(.round)
                    context.setLineWidth(Self.markerOutlineWidth)
                    context.setStrokeColor(markerColors.outline.cgColor)
                    context.addPath(silhouette)
                    context.strokePath()
                    context.setFillColor(markerColors.fill.cgColor)
                    context.addPath(silhouette)
                    context.fillPath()
                } else {
                    context.rotate(by: CGFloat((marker.heading - 90).radians))
                    let genericPlane = isDark ? Self.darkGenericPlane : Self.lightGenericPlane
                    let outlinedSize = size + Self.markerOutlineWidth * scale
                    genericPlane?.draw(in: CGRect(x: -outlinedSize / 2, y: -outlinedSize / 2,
                                                  width: outlinedSize, height: outlinedSize))
                }
                context.restoreGState()
            }
            if marker.selected || marker.showLabel || (!marker.isModel && showsPlaneDetails && markers.count < 35) {
                let text = marker.label as NSString
                let font = marker.showLabel ? UIFont.systemFont(ofSize: 9, weight: .semibold)
                                            : UIFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: labelColor]
                let size = text.size(withAttributes: attributes)
                let width = size.width + 12
                let left = marker.point.x - width / 2
                let x = marker.showLabel ? min(max(left, bounds.minX + 8), bounds.maxX - width - 8) : left
                let box = CGRect(x: x, y: marker.point.y + marker.labelOffset, width: width, height: marker.showLabel ? 18 : 20)
                labelBackground.withAlphaComponent(0.88).setFill()
                UIBezierPath(roundedRect: box, cornerRadius: 5).fill()
                text.draw(at: CGPoint(x: box.minX + 6, y: box.minY + 4), withAttributes: attributes)
            }
        }
        for header in columnHeaders where header.point.x.isFinite && header.point.y.isFinite {
            let text = header.title as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 10, weight: .bold),
                .foregroundColor: labelColor
            ]
            let size = text.size(withAttributes: attributes)
            let box = CGRect(x: header.point.x - size.width / 2 - 7,
                             y: header.point.y - 12, width: size.width + 14, height: 24)
            labelBackground.withAlphaComponent(0.96).setFill()
            UIBezierPath(roundedRect: box, cornerRadius: 6).fill()
            text.draw(at: CGPoint(x: box.minX + 7, y: box.minY + 6), withAttributes: attributes)
        }
    }
}
