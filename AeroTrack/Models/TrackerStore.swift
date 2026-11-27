import Foundation
import Observation

struct ScanActivity {
    static let pulseDuration: TimeInterval = 0.9

    private(set) var activeRequest: UUID?
    private(set) var pulseStartedAt: ContinuousClock.Instant?
    var isFetching: Bool { activeRequest != nil }

    mutating func start(_ request: UUID, at time: ContinuousClock.Instant) {
        activeRequest = request
        if let pulseStartedAt, pulseStartedAt.duration(to: time) < .seconds(Self.pulseDuration) { return }
        pulseStartedAt = time
    }

    mutating func finish(_ request: UUID) {
        if activeRequest == request { activeRequest = nil }
    }
}

struct MapScanRefresh {
    private(set) var revision = 0
    private(set) var isMoving = false
    private var needsRefresh = false

    mutating func moved() {
        guard !isMoving else { return }
        revision += 1
        isMoving = true
        needsRefresh = false
    }

    mutating func settled() {
        guard isMoving else { return }
        isMoving = false
        needsRefresh = true
    }

    mutating func cancel() {
        guard isMoving || needsRefresh else { return }
        revision += 1
        isMoving = false
        needsRefresh = false
    }

    func trigger(regularScanIsDue: Bool) -> ScanTrigger? {
        if isMoving { return nil }
        if needsRefresh { return .mapSettled }
        return regularScanIsDue ? .scheduled : nil
    }

    mutating func attempted(revision: Int) {
        if self.revision == revision { needsRefresh = false }
    }
}

struct FlightStatusRequest: Equatable, Sendable {
    let aircraftID: String
    let target: FlightStatusTarget
    let credentialID: UUID
}

@MainActor @Observable
final class TrackerStore {
    private enum Selection {
        case aircraft(String)
        case airport(Airport)
    }

    private var selection: Selection?
    private var isSearchSelection = false
    var tracks: [FlightTrack] = []
    private(set) var airportCatalog: AirportCatalog?
    var isDemo = false
    var is3D = true
    var isFollowing = false
    var pollingInterval: TimeInterval = {
        let saved = UserDefaults.standard.object(forKey: PollingInterval.settingsKey) as? Double
        return PollingInterval.clamped(saved ?? PollingInterval.recommended)
    }() {
        didSet { UserDefaults.standard.set(pollingInterval, forKey: PollingInterval.settingsKey) }
    }
    var correctionDuration: TimeInterval { PollingInterval.correctionDuration(for: pollingInterval) }
    var modelScale: Double = 20
    let isPreview: Bool
    var cameraRevision = 0
    private(set) var perspectiveRevision = 0
    var overviewCenter = GeoPoint.frankfurt
    @ObservationIgnored private(set) var scanArea: ScanArea?
    private(set) var scanCoverage: ScanArea.Coverage?
    private(set) var mapScanRefresh = MapScanRefresh()
    private(set) var scanActivity = ScanActivity()
    var isLoading: Bool { scanActivity.isFetching }
    var lastUpdate: Date?
    var errorMessage: String?
    var showSettings = false
    private(set) var selectedTrail = FlightTrail()
    private(set) var isLoadingTrail = false
    private(set) var trailFitRevision = 0
    private(set) var flightStatusQuota: AeroDataBoxQuota?
    private var flightStatusCredentialID: UUID?
    private var selectedFlightStatus: (request: FlightStatusRequest, result: FlightStatusResult)?
    @ObservationIgnored private var flightStatusAPIKey: String?

    var hasFlightStatusKey: Bool { flightStatusCredentialID != nil }

    private var demoEpoch = Date.now
    private let service = ADSBService.shared
    private static let flightStatusQuotaKey = "aerodatabox.quota"
    static let modelThreshold: Double = 70_000

    init(previewAircraft: AircraftAppearance? = nil, previewDemo: Bool = false) {
        isPreview = previewDemo || previewAircraft != nil
        if !isPreview, let key = AeroDataBoxKeychain.readKey() {
            flightStatusAPIKey = key
            flightStatusCredentialID = UUID()
            if let savedQuota = UserDefaults.standard.data(forKey: Self.flightStatusQuotaKey) {
                flightStatusQuota = try? JSONDecoder().decode(AeroDataBoxQuota.self, from: savedQuota)
            }
        }
        if isPreview {
            showDemo()
            if let previewAircraft { focusDemoAircraft(previewAircraft) }
        }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if !isPreview, arguments.contains("--demo") {
            showDemo()
            if let appearance = DemoFlights.appearance(forLaunchArguments: arguments) {
                focusDemoAircraft(appearance)
            }
        }
        #endif
    }

    var isDemoOverview: Bool { isDemo && selectedID == nil }
    var selectedID: String? {
        if case .aircraft(let id) = selection { return id }
        return nil
    }

    var selectedAirport: Airport? {
        if case .airport(let airport) = selection { return airport }
        return nil
    }

    var selected: FlightTrack? { renderTracks(at: .now).first { $0.id == selectedID } }

    func loadAirports() async {
        guard !isDemo, !isPreview, airportCatalog == nil,
              let catalog = try? await AirportCatalog.loadBundled(), !Task.isCancelled else { return }
        airportCatalog = catalog
    }

    func renderTracks(at date: Date) -> [FlightTrack] {
        if isDemo { return DemoFlights.tracks(at: date, epoch: demoEpoch) }
        return tracks.filter { $0.flight.hasLivePosition(at: date) }
    }

    func updateScanArea(_ area: ScanArea) {
        scanArea = area
        if scanCoverage != area.coverage { scanCoverage = area.coverage }
    }

    func mapMoved() {
        if !mapScanRefresh.isMoving { mapScanRefresh.moved() }
    }

    func mapSettled() { mapScanRefresh.settled() }

    func cancelMapRefresh() {
        if mapScanRefresh.isMoving || mapScanRefresh.trigger(regularScanIsDue: false) != nil {
            mapScanRefresh.cancel()
        }
    }

    func run() async {
        guard !isPreview else { return }
        while !Task.isCancelled {
            if !isDemo, scanArea != nil {
                let scheduledScanIsDue = await service.canStartScheduledScan(interval: pollingInterval)
                if !Task.isCancelled, !isDemo, let scanArea,
                   let trigger = mapScanRefresh.trigger(regularScanIsDue: scheduledScanIsDue) {
                    await scan(area: scanArea, trigger: trigger)
                }
            }
            do { try await Task.sleep(for: .seconds(0.25)) } catch { return }
        }
    }

    private func scan(area: ScanArea, trigger: ScanTrigger) async {
        let revision = mapScanRefresh.revision
        let request = UUID()
        defer {
            if scanActivity.activeRequest == request { scanActivity.finish(request) }
        }
        do {
            let flights = try await service.fetch(area: area, interval: pollingInterval, trigger: trigger) {
                guard !Task.isCancelled, !self.isDemo, !self.mapScanRefresh.isMoving,
                      revision == self.mapScanRefresh.revision else { return false }
                self.scanActivity.start(request, at: .now)
                return true
            }
            guard let flights,
                  !Task.isCancelled, !isDemo, revision == mapScanRefresh.revision else { return }
            mapScanRefresh.attempted(revision: revision)
            merge(flights, scannedArea: area, at: .now)
        } catch {
            guard !Task.isCancelled, !isDemo, revision == mapScanRefresh.revision else { return }
            mapScanRefresh.attempted(revision: revision)
            errorMessage = error.localizedDescription
        }
    }

    private func merge(_ flights: [Flight], scannedArea: ScanArea, at date: Date) {
        let previous = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { _, newest in newest })
        var unique = Dictionary(flights.map { ($0.id, $0) }, uniquingKeysWith: { _, newest in newest })
        if isSearchSelection, let selectedID, let scanned = unique[selectedID],
           let last = previous[selectedID], scanned.observedAt < last.flight.observedAt {
            unique.removeValue(forKey: selectedID)
        }
        var updated = unique.values.map { flight in
            FlightTrack(flight: flight, correctionFrom: previous[flight.id]?.pose(at: date), receivedAt: date, correctionDuration: correctionDuration)
        }
        if let selectedID {
            if let flight = unique[selectedID] {
                isSearchSelection = false
                let transition = previous[selectedID].map { _ in
                    FlightTrail.Transition(startedAt: date, duration: correctionDuration)
                }
                selectedTrail.append(flight, transition: transition)
            } else if let last = previous[selectedID], last.flight.hasLivePosition(at: date) {
                let position = last.pose(at: date).position
                if isSearchSelection || (!scannedArea.contains(position) && (isFollowing || scanArea?.contains(position) == true)) {
                    // A searched aircraft can lead the first area scan after moving the camera.
                    updated.append(last)
                } else {
                    deselect()
                }
            } else {
                deselect()
            }
        }
        tracks = updated.sorted { $0.flight.callsign < $1.flight.callsign }
        lastUpdate = date
        errorMessage = nil
    }

    func select(_ id: String) {
        guard selectedID != id else { return }
        changeSelection(to: .aircraft(id))
        if !isDemo, let flight = selected?.flight { selectedTrail.append(flight) }
    }

    @discardableResult
    func focusSearchResult(_ flight: Flight) -> Bool {
        guard !isDemo else { return false }
        let now = Date.now
        let index = tracks.firstIndex { $0.id == flight.id }
        let previous = index.map { tracks[$0] }
        if let previous, previous.flight.observedAt >= flight.observedAt {
            guard previous.flight.hasLivePosition(at: now) else { return false }
        } else {
            guard flight.hasLivePosition(at: now) else { return false }
            let track = FlightTrack(flight: flight, receivedAt: now)
            if let index { tracks[index] = track } else { tracks.append(track) }
        }
        select(flight.id)
        isSearchSelection = true
        followSelectedAircraft()
        return true
    }

    func selectAirport(_ airport: Airport) {
        guard selectedAirport?.id != airport.id else { return }
        changeSelection(to: .airport(airport))
    }

    func focusAirportSearchResult(_ airport: Airport) {
        selectAirport(airport)
        cameraRevision += 1
    }

    func followSelectedAircraft() {
        guard !isFollowing, selected != nil else { return }
        isFollowing = true
        cameraRevision += 1
    }

    func loadSelectedTrail(for id: String) async {
        guard !isPreview, !isDemo, selectedID == id else { return }
        isLoadingTrail = true
        defer {
            if !Task.isCancelled, selectedID == id { isLoadingTrail = false }
        }
        do {
            try await Task.sleep(for: .milliseconds(250))
            guard selectedID == id, let observedAt = selected?.flight.observedAt else { return }
            let (full, recent) = try await service.fetchTrace(for: id, through: observedAt)
            guard let trace = full ?? recent, !Task.isCancelled,
                  !isDemo, selectedID == id, let flight = selected?.flight else { return }
            var trail = trace.trail(through: flight.observedAt, continuingWith: full == nil ? nil : recent)
            for point in selectedTrail.points { trail.append(point) }
            selectedTrail = trail
        } catch {
            // Live observations still extend the trail if the history request fails.
        }
    }

    func setFlightStatusKey(_ key: String?) throws {
        let keyChanged = key != flightStatusAPIKey
        let previousQuota = flightStatusQuota
        if keyChanged { saveFlightStatusQuota(nil) }
        do {
            try AeroDataBoxKeychain.saveKey(key)
        } catch {
            if keyChanged { saveFlightStatusQuota(previousQuota) }
            throw error
        }
        flightStatusAPIKey = key
        flightStatusCredentialID = key.map { _ in UUID() }
        selectedFlightStatus = nil
    }

    private func saveFlightStatusQuota(_ quota: AeroDataBoxQuota?) {
        flightStatusQuota = quota
        let data = quota.flatMap { try? JSONEncoder().encode($0) }
        UserDefaults.standard.set(data, forKey: Self.flightStatusQuotaKey)
    }

    func flightStatusRequest(for flight: Flight) -> FlightStatusRequest? {
        guard !isDemo, !isPreview, let credentialID = flightStatusCredentialID else { return nil }
        let target = FlightStatusTarget(flight: flight)
        guard target.canLookUp else { return nil }
        return FlightStatusRequest(aircraftID: flight.id, target: target, credentialID: credentialID)
    }

    func flightStatus(for flight: Flight) -> FlightStatusResult? {
        guard let request = flightStatusRequest(for: flight) else { return .noMatch }
        return selectedFlightStatus?.request == request ? selectedFlightStatus?.result : nil
    }

    func loadSelectedFlightStatus(for request: FlightStatusRequest) async {
        do {
            guard let flight = selected?.flight, flightStatusRequest(for: flight) == request,
                  let apiKey = flightStatusAPIKey else { return }
            let result = try await AeroDataBoxService.shared.status(
                for: request.target, observedAt: flight.observedAt, onGround: flight.onGround,
                apiKey: apiKey, credentialID: request.credentialID
            ) { quota in
                guard self.flightStatusCredentialID == request.credentialID else { return }
                self.saveFlightStatusQuota(quota)
            }
            guard !Task.isCancelled, let current = selected?.flight, flightStatusRequest(for: current) == request else { return }
            selectedFlightStatus = (request, result)
        } catch {
            // The service returns provider failures as results and throws on cancellation.
        }
    }

    func fitSelectedTrail() {
        isFollowing = false
        is3D = false
        trailFitRevision += 1
    }

    private func clearTrail() {
        selectedTrail = FlightTrail()
        isLoadingTrail = false
    }

    func toggle3D() { is3D.toggle(); perspectiveRevision += 1 }

    func toggleDemo() {
        guard isDemo else { showDemo(); return }
        isDemo = false
        scanArea = nil
        scanCoverage = nil
        overview()
    }

    func showDemo() {
        if !isDemo {
            cancelMapRefresh()
            demoEpoch = .now
            modelScale = 6
            isDemo = true
        }
        overview()
    }

    private func focusDemoAircraft(_ appearance: AircraftAppearance) {
        modelScale = appearance.airframe.isWidebody ? 10 : 20
        select(DemoFlights.id(for: appearance))
        followSelectedAircraft()
    }

    func deselect() {
        changeSelection(to: nil)
    }

    private func changeSelection(to selection: Selection?) {
        isFollowing = false
        isSearchSelection = false
        self.selection = selection
        selectedFlightStatus = nil
        clearTrail()
    }

    func overview() {
        deselect()
        cameraRevision += 1
    }

    func appearance(for flight: Flight) -> AircraftAppearance {
        if isDemo, let appearance = DemoFlights.appearancesByID[flight.id] { return appearance }
        return LiveryCatalog.bundled.liveAppearance(for: flight)
    }
}

enum DemoFlights {
    static let referenceAltitude = 1_500.0

    struct GridSlot {
        let appearance: AircraftAppearance
        let row: Int
        let column: Int
        let center: GeoPoint
    }

    private static func columns(in catalog: LiveryCatalog) -> [String?] {
        [nil] + Set(catalog.entries.map(\.id)).sorted().map { Optional($0) }
    }

    private static func gridCenter(row: Double, column: Int, columnCount: Int) -> GeoPoint {
        let middleRow = Double(AircraftModelKind.allCases.count - 1) / 2
        let middleColumn = Double(columnCount - 1) / 2
        return GeoPoint.frankfurt
            .destination(meters: (middleRow - row) * 685, bearing: 0)
            .destination(meters: (Double(column) - middleColumn) * 1_640, bearing: 90)
    }

    static let columnHeaders = columns(in: .bundled).enumerated().map { column, liveryID in
        let title = LiveryCatalog.bundled.entries.first { $0.id == liveryID }?.displayName ?? "Generic / White"
        return (title: title, position: gridCenter(row: -1, column: column,
                                                   columnCount: columns(in: .bundled).count))
    }

    static func grid(in catalog: LiveryCatalog) -> [GridSlot] {
        // A livery keeps the same column across every airframe, regardless of
        // catalog order. Missing paints leave holes instead of shifting cells.
        let columns = columns(in: catalog)
        return AircraftModelKind.allCases.enumerated().flatMap { row, airframe in
            columns.enumerated().compactMap { column, liveryID -> GridSlot? in
                let appearance = AircraftAppearance(airframe: airframe, liveryID: liveryID)
                guard liveryID == nil || catalog.entry(for: appearance) != nil else { return nil }
                let center = gridCenter(row: Double(row), column: column, columnCount: columns.count)
                return GridSlot(appearance: appearance, row: row, column: column, center: center)
            }
        }
    }

    static func appearances(in catalog: LiveryCatalog) -> [AircraftAppearance] {
        let byAirframe = Dictionary(grouping: catalog.entries, by: \.airframe)
        return AircraftModelKind.allCases.flatMap { airframe in
            [AircraftAppearance(airframe: airframe)] + (byAirframe[airframe] ?? []).map(\.appearance)
        }
    }

    private static let appearances = appearances(in: .bundled)
    static let appearancesByID = Dictionary(uniqueKeysWithValues: appearances.map { (id(for: $0), $0) })

    static func id(for appearance: AircraftAppearance) -> String { "demo-\(appearance.id)" }

    static func appearance(forLaunchArguments arguments: [String], catalog: LiveryCatalog = .bundled) -> AircraftAppearance? {
        let aliases = [
            "--a220": "--a220-300-white",
            "--a319-generic": "--a319-100-white",
            "--a319-white": "--a319-100-white",
            "--a319-lufthansa": "--a319-100-lufthansa",
            "--a319-lufthansa-city": "--a319-100-lufthansa-city",
            "--a319-eurowings": "--a319-100-eurowings",
            "--a319-brussels-airlines": "--a319-100-brussels-airlines",
            "--a320-white": "--a320-200-white",
            "--a320-lufthansa": "--a320-200-lufthansa",
            "--a320-eurowings": "--a320-200-eurowings",
            "--a320-swiss": "--a320-200-swiss",
            "--a320-austrian": "--a320-200-austrian",
            "--a320-brussels-airlines": "--a320-200-brussels-airlines",
            "--a321-generic": "--a321-white",
            "--a330-white": "--a330-300-white",
            "--a330-lufthansa": "--a330-300-lufthansa",
            "--a330-swiss": "--a330-300-swiss",
            "--a330-brussels-airlines": "--a330-300-brussels-airlines",
            "--a340-white": "--a340-300-white",
            "--a340-lufthansa": "--a340-300-lufthansa",
            "--a350": "--a350-1000-white",
            "--a350-lufthansa": "--a350-1000-lufthansa"
        ]
        let byFlag = Dictionary(uniqueKeysWithValues: appearances(in: catalog).map { ("--\($0.id)", $0) })
        return arguments.reversed().lazy.compactMap { byFlag[aliases[$0] ?? $0] }.first
    }

    // Synchronized orbits preserve the model rows and livery columns in flight.
    private static let lineup = grid(in: .bundled).enumerated().map { index, slot in
        (id: id(for: slot.appearance), callsign: "DEMO \(index + 1)",
         appearance: slot.appearance, center: slot.center)
    }

    /// Local synthetic telemetry for a repeatable attitude test; never calls the API.
    static func tracks(at date: Date, epoch: Date) -> [FlightTrack] {
        let t = date.timeIntervalSince(epoch)
        let turnRate = 6.0
        let phase = t * turnRate
        let radius = 330.0
        let heading = (phase + 90).wrappedHeading
        let speed = radius * turnRate.radians
        let altitude = referenceAltitude + 90 * sin(t / 12)
        return lineup.map { aircraft in
            let position = aircraft.center.destination(meters: radius, bearing: phase)
            let flight = Flight(id: aircraft.id, callsign: aircraft.callsign,
                                registration: "Synthetic flight", aircraftType: aircraft.appearance.airframe.icaoType,
                                position: position,
                                altitudeMeters: altitude, geometricAltitude: true, speedKnots: speed / 0.514444,
                                track: heading, trueHeading: (heading - 4).wrappedHeading,
                                roll: atan(speed * turnRate.radians / 9.80665).degrees,
                                trackRate: turnRate, verticalRate: 7.5 * cos(t / 12) / 0.00508,
                                trueAirspeed: speed / 0.514444, observedAt: date, onGround: false)
            return FlightTrack(flight: flight, receivedAt: date, appearance: aircraft.appearance)
        }
    }
}
