import SwiftUI
import MapKit
import UIKit

struct BottomSheet: View {
    private struct SearchRequest: Equatable {
        let query: LiveFlightQuery
        let id = UUID()
    }

    static let compactHeight: CGFloat = 80
    static let compactDetent = PresentationDetent.height(compactHeight)
    nonisolated static let expandedHeight: CGFloat = 350
    static let expandedDetent = PresentationDetent.height(expandedHeight)
    static let mapBottomInset: CGFloat = 55

    static func usesFixedToolbar(in sizeClass: UserInterfaceSizeClass?) -> Bool {
        UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular
    }

    @Binding var sheetDetent: PresentationDetent
    var onSearchFocusChange: (Bool) -> Void = { _ in }
    @Environment(TrackerStore.self) private var store: TrackerStore?
    @FocusState private var isFocused: Bool
    
    @State private var searchText = ""
    @State private var searchRequest: SearchRequest?
    @State private var worldwideState: WorldwideFlightResults.State?
    
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                searchContent
            }
        }
        .safeAreaInset(edge: .top) {
            HStack(spacing: 10) {
                HStack(spacing: 0) {
                    Button {
                        isFocused = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .fontWeight(.medium)
                            .frame(minWidth: 32, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Focus search field")
                    .padding(.leading, 8)

                    TextField(store?.isDemo == true ? "Search demo aircraft" : "Search flights or airports", text: $searchText)
                        .focused($isFocused)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { isFocused = false }
                        .padding(.vertical, 12)

                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .symbolRenderingMode(.monochrome)
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(.primary)
                                .frame(minWidth: 32, minHeight: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                        .padding(.trailing, 8)
                    }
                }
                .glassEffect(.regular, in: .capsule)
                                
                if isFocused {
                    Button {
                        isFocused = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.title2)
                            .fontWeight(.semibold)
                            .tint(.primary)
                            .frame(width: 48, height: 48)
                            .glassEffect(in: .circle)
                            .transition(.blurReplace)
                    }
                } else {
                    Menu {
                        Button {
                            
                        } label: {
                            Label("TODO", systemImage: "xmark")
                        }
                        Button{
                            
                        } label: {
                            Label("TODO", systemImage: "xmark")
                        }
                        if let store {
                            Button("Settings", systemImage: "gear") {
                                store.showSettings = true
                            }
                        }
                    } label: {
                        Image(systemName: "person")
                            .font(.title2.bold())
                            .tint(.primary)
                            .frame(width: 48, height: 48)
                            .glassEffect(in: .circle)
                            .transition(.blurReplace)
                    }
                    .accessibilityLabel("More options")
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 64)
            .padding(.top, 7)
        }
        .animation(
            .interpolatingSpring(duration: 0.3, bounce: 0, initialVelocity: 0),
            value: isFocused
        )
        .onChange(of: isFocused) { _, focused in
            onSearchFocusChange(focused)
            if focused {
                sheetDetent = .large
            } else if sheetDetent == .large {
                sheetDetent = Self.expandedDetent
            }
        }
        .onChange(of: searchText) {
            searchRequest = nil
            worldwideState = nil
        }
        .task(id: searchRequest) { [searchRequest] in
            guard let searchRequest else { return }
            await loadWorldwideResults(for: searchRequest)
        }
    }

    @ViewBuilder private var searchContent: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty, let store, !store.isDemo, let catalog = store.airportCatalog {
            AirportSearchResults(catalog: catalog, query: query) { airport in
                store.focusAirportSearchResult(airport)
                collapse()
            }
            .id(query)
        }

        if let worldwideState, store?.isDemo == false {
            WorldwideFlightResults(state: worldwideState, retry: submitSearch, select: focusResult)
        } else if let store {
            FlightList(store: store, search: query, collapseSheet: collapse, searchWorldwide: submitSearch)
        }
    }

    private func focusResult(_ flight: Flight) {
        if store?.focusSearchResult(flight) == true {
            collapse()
        } else {
            worldwideState = .expired
        }
    }

    private func submitSearch() {
        isFocused = false
        guard let store, !store.isDemo, !store.isPreview,
              !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if sheetDetent == Self.compactDetent { sheetDetent = Self.expandedDetent }
        guard let query = LiveFlightQuery(searchText) else {
            searchRequest = nil
            worldwideState = .invalidQuery
            return
        }
        searchRequest = SearchRequest(query: query)
        worldwideState = .loading
    }

    private func loadWorldwideResults(for request: SearchRequest) async {
        do {
            let flights = try await ADSBService.shared.search(request.query)
            guard !Task.isCancelled, searchRequest == request else { return }
            worldwideState = .results(flights)
        } catch {
            guard !Task.isCancelled, searchRequest == request else { return }
            if case .http(429)? = error as? ADSBService.ServiceError {
                worldwideState = .rateLimited
            } else {
                worldwideState = .failure
            }
        }
    }

    private func collapse() {
        sheetDetent = Self.compactDetent
        isFocused = false
        searchText = ""
    }
}

private struct AirportSearchResults: View {
    let catalog: AirportCatalog
    let query: String
    let select: (Airport) -> Void

    @State private var matches: [Airport] = []
    @State private var showsAll = false
    private let previewCount = 3

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if !matches.isEmpty {
                HStack {
                    Text("Airports")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if showsAll {
                        Button("Show fewer", systemImage: "chevron.up") { showsAll = false }
                            .font(.subheadline)
                            .accessibilityLabel("Show fewer airports")
                    }
                }
                .padding(.bottom, 8)

                ForEach(matches.prefix(showsAll ? matches.count : previewCount)) { airport in
                    Button { select(airport) } label: { AirportSearchRow(airport: airport) }
                        .buttonStyle(.plain)
                    Divider()
                }

                if !showsAll, matches.count > previewCount {
                    Button("Show all \(matches.count) airports", systemImage: "chevron.down") { showsAll = true }
                        .font(.subheadline)
                        .padding(.top, 12)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, matches.isEmpty ? 0 : 8)
        .task {
            let results = await catalog.search(query)
            if !Task.isCancelled { matches = results }
        }
    }
}

private struct AirportSearchRow: View {
    let airport: Airport

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: "mappin.circle.fill")
                .foregroundStyle(TrackerTheme.accent)
                .frame(width: 36, height: 36)
                .background(TrackerTheme.accent.opacity(0.1), in: .rect(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(airport.name)
                    .font(.headline)
                Text(airport.displayLocation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(airport.displayCode).bold()
                if let icao = airport.icao, icao != airport.displayCode {
                    Text(icao).foregroundStyle(.secondary)
                }
            }
            .font(.system(.caption, design: .monospaced))
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 8)
        .contentShape(.rect)
    }
}

private struct SheetToolbarPosition: Equatable {
    let bottom: CGFloat
    let opacity: Double
    let compactTrailingInset: CGFloat
}

private struct SheetToolbarPositionReader: UIViewRepresentable {
    let trackedHeight: CGFloat
    let onChange: (SheetToolbarPosition) -> Void

    func makeUIView(context: Context) -> PositionView {
        let view = PositionView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: PositionView, context: Context) {
        view.trackedHeight = trackedHeight
        view.onChange = onChange
    }

    final class PositionView: UIView {
        var trackedHeight: CGFloat = 0
        var onChange: ((SheetToolbarPosition) -> Void)?

        private var displayLink: CADisplayLink?
        private weak var presentedSheet: UIView?
        private var previousSample: (time: CFTimeInterval, top: CGFloat)?
        private var previousPosition: SheetToolbarPosition?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            displayLink?.invalidate()
            displayLink = nil
            presentedSheet = nil
            previousSample = nil
            previousPosition = nil
            guard window != nil else { return }

            let displayLink = CADisplayLink(target: self, selector: #selector(updatePosition(_:)))
            displayLink.add(to: .main, forMode: .common)
            self.displayLink = displayLink
        }

        @objc private func updatePosition(_ displayLink: CADisplayLink) {
            guard let window, let windowLayer = window.layer.presentation(), bounds.height > 0 else { return }
            if presentedSheet == nil {
                presentedSheet = enclosingSheet()
            }
            guard let presentedSheet, let presentation = presentedSheet.layer.presentation() else { return }
            let modelSheetFrame = presentedSheet.convert(presentedSheet.bounds, to: window)
            guard !modelSheetFrame.isEmpty else { return }

            // At the compact detent, the content can extend above the native sheet edge.
            let visibleTop = presentation.convert(presentation.bounds, to: windowLayer).minY
            let sheetTop = nextFrameTop(from: visibleTop, toward: modelSheetFrame.minY, displayLink: displayLink)
            let contentScale = convert(bounds, to: window).height / bounds.height
            // The window inset stays independent of the search keyboard.
            let trackingHeight = trackedHeight + window.safeAreaInsets.bottom
            let trackingLimit = modelSheetFrame.minY + (bounds.height - trackingHeight) * contentScale
            let distancePastLimit = max(trackingLimit - sheetTop, 0)

            // The sheet starts at its compact detent. Keep that inset as it widens.
            let compactTrailingInset = previousPosition?.compactTrailingInset
                ?? max(window.bounds.maxX - modelSheetFrame.maxX, 0)
            let position = SheetToolbarPosition(
                bottom: max(sheetTop, trackingLimit),
                opacity: Double(1 - min(distancePastLimit / 50, 1)),
                compactTrailingInset: compactTrailingInset
            )

            guard position != previousPosition else { return }
            previousPosition = position
            onChange?(position)
        }

        private func enclosingSheet() -> UIView? {
            var responder = next
            while let current = responder {
                if let controller = current as? UIViewController,
                   let sheet = controller.sheetPresentationController?.presentedView,
                   isDescendant(of: sheet) {
                    return sheet
                }
                responder = current.next
            }
            return nil
        }

        private func nextFrameTop(from visibleTop: CGFloat, toward modelTop: CGFloat, displayLink: CADisplayLink) -> CGFloat {
            let sampleTime = displayLink.timestamp
            defer { previousSample = (sampleTime, visibleTop) }
            guard let previousSample, sampleTime > previousSample.time else { return visibleTop }

            // The toolbar commits on the upcoming refresh. Limit the correction to the sheet's current target.
            let elapsed = sampleTime - previousSample.time
            let remaining = displayLink.targetTimestamp - sampleTime
            let displacement = (visibleTop - previousSample.top) * min(remaining / elapsed, 1)
            let distanceToTarget = modelTop - visibleTop
            return visibleTop + min(max(displacement, min(0, distanceToTarget)), max(0, distanceToTarget))
        }
    }
}

@MainActor
private final class SheetToolbarMotion {
    weak var overlay: SheetToolbarOverlayView? {
        didSet { updateOverlay() }
    }

    var position: SheetToolbarPosition? {
        didSet { updateOverlay() }
    }

    var isSearchFocused = false {
        didSet { updateOverlay() }
    }

    private func updateOverlay() {
        let visiblePosition = isSearchFocused ? nil : position
        guard let overlay, overlay.position != visiblePosition else { return }
        overlay.position = visiblePosition
    }
}

private struct SheetToolbarOverlay<Content: View>: UIViewRepresentable {
    let content: Content
    let motion: SheetToolbarMotion
    let gap: CGFloat

    private var configuration: some UIContentConfiguration {
        UIHostingConfiguration { content }.margins(.all, 0)
    }

    func makeUIView(context: Context) -> SheetToolbarOverlayView {
        let overlay = SheetToolbarOverlayView(configuration: configuration, gap: gap)
        motion.overlay = overlay
        return overlay
    }

    func updateUIView(_ overlay: SheetToolbarOverlayView, context: Context) {
        overlay.configure(configuration, gap: gap)
    }
}

private final class SheetToolbarOverlayView: UIView {
    var position: SheetToolbarPosition? {
        didSet { placeToolbar() }
    }

    private let toolbar: UIView & UIContentView
    private var gap: CGFloat

    init(configuration: any UIContentConfiguration, gap: CGFloat) {
        toolbar = configuration.makeContentView()
        self.gap = gap
        super.init(frame: .zero)
        toolbar.alpha = 0
        toolbar.accessibilityElementsHidden = true
        addSubview(toolbar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ configuration: any UIContentConfiguration, gap: CGFloat) {
        toolbar.configuration = configuration
        self.gap = gap
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        toolbar.bounds.size = toolbar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        placeToolbar()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        toolbar.hitTest(convert(point, to: toolbar), with: event)
    }

    private func placeToolbar() {
        guard let position, let window else {
            UIView.performWithoutAnimation { toolbar.alpha = 0 }
            toolbar.accessibilityElementsHidden = true
            return
        }

        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let trailingEdge = isRightToLeft
            ? window.bounds.minX + position.compactTrailingInset
            : window.bounds.maxX - position.compactTrailingInset
        let anchor = convert(CGPoint(x: trailingEdge, y: position.bottom - gap), from: window)
        let halfWidth = toolbar.bounds.width / 2

        // Move the hosted toolbar during the same display-link callback that samples the sheet.
        UIView.performWithoutAnimation {
            toolbar.center = CGPoint(
                x: anchor.x + (isRightToLeft ? halfWidth : -halfWidth),
                y: anchor.y - toolbar.bounds.height / 2
            )
            toolbar.alpha = position.opacity
        }
        let isHidden = position.opacity == 0
        if toolbar.accessibilityElementsHidden != isHidden {
            toolbar.accessibilityElementsHidden = isHidden
        }
    }
}

struct MapWithBottomSheet<MapContent: View>: View {
    var selected: FlightTrack? = nil
    var airport: Airport? = nil
    var onToolbarInsetChange: (CGFloat) -> Void = { _ in }
    @Binding var mapStyle: AircraftMapStyle
    @Binding var scanErrorAlertMessage: String?
    let locationControl: MapLocationControl
    @ViewBuilder let map: MapContent

    @Environment(TrackerStore.self) private var store: TrackerStore?
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showBottomSheet = true
    @State private var sheetDetent = BottomSheet.compactDetent
    @State private var inspectorDetent = FlightInspector.summaryDetent
    @State private var airportDetent = BottomSheet.expandedDetent
    @State private var toolbarMotion = SheetToolbarMotion()
    private let toolbarGap: CGFloat = 15

    private enum Inspection: Equatable {
        case aircraft(String)
        case airport(Airport.ID)
    }

    private var inspection: Inspection? {
        if let airport { return .airport(airport.id) }
        return selected.map { .aircraft($0.id) }
    }
    
    private var floatingToolbar: some View {
        let is3D = store?.is3D == true
        let isHybrid = mapStyle == .hybrid
        return VStack(spacing: 26) {
            Button {
                store?.toggle3D()
            } label: {
                Image(systemName: is3D ? "view.2d" : "view.3d")
            }
            .disabled(store == nil)
            .accessibilityLabel(is3D ? Text("Switch to 2D") : Text("Switch to 3D"))
            
            Button {
                mapStyle = isHybrid ? .standard : .hybrid
            } label: {
                Image(systemName: isHybrid ? "map.fill" : "globe.americas.fill")
            }
            .accessibilityLabel(isHybrid ? Text("Switch to Standard map") : Text("Switch to Hybrid map"))
            .accessibilityValue(Text(mapStyle.title))

            locationButton
        }
        .font(.title3)
        .foregroundStyle(.primary)
        .padding(.vertical, 20)
        .padding(.horizontal, 10)
        .glassEffect(.regular, in: .capsule)
    }

    private var locationButton: some View {
        let title: LocalizedStringKey
        let symbol: String
        switch locationControl.trackingMode {
        case .follow:
            title = "Show Device Heading"
            symbol = "location.fill"
        case .followWithHeading:
            title = "Show North Up"
            symbol = "location.north.line.fill"
        default:
            title = "Show My Location"
            symbol = "location"
        }
        return Button(title, systemImage: symbol) {
            locationControl.mapContainer?.changeUserTracking()
        }
        .labelStyle(.iconOnly)
        .disabled(store?.isPreview != false)
    }
    
    var body: some View {
        @Bindable var locationControl = locationControl
        let usesFixedToolbar = BottomSheet.usesFixedToolbar(in: horizontalSizeClass)
        let isInspecting = inspection != nil
        let detents: Set<PresentationDetent> = selected != nil
            ? [BottomSheet.compactDetent, FlightInspector.summaryDetent, FlightInspector.expandedDetent]
            : [BottomSheet.compactDetent, BottomSheet.expandedDetent, .large]
        let detent = airport != nil ? $airportDetent : (selected != nil ? $inspectorDetent : $sheetDetent)
        map
            .safeAreaInset(edge: .bottom) {
                if !usesFixedToolbar {
                    Color.clear.frame(height: BottomSheet.mapBottomInset)
                }
            }
            .sheet(isPresented: $showBottomSheet) {
                sheetContent
                    .background(TrackerTheme.surface.opacity(0.25))
                    .alert("Location Access", isPresented: $locationControl.showsPermissionAlert) {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Allow AeroTrack to use your location in Settings to center the map on you.")
                    }
                    .scanErrorAlert(message: $scanErrorAlertMessage)
                    .presentationDetents(
                        detents,
                        selection: detent
                    )
                    .presentationCompactAdaptation(isInspecting ? .sheet : .automatic)
                    .presentationDragIndicator(isInspecting ? .visible : .automatic)
                    .presentationContentInteraction(.resizes)
                    .presentationBackgroundInteraction(.enabled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        if !usesFixedToolbar {
                            SheetToolbarPositionReader(trackedHeight: BottomSheet.expandedHeight) { position in
                                let insetChanged = toolbarMotion.position?.compactTrailingInset != position.compactTrailingInset
                                toolbarMotion.position = position
                                if insetChanged {
                                    onToolbarInsetChange(position.compactTrailingInset)
                                }
                            }
                        }
                    }
                    .ignoresSafeArea(.container, edges: .bottom)
                    .interactiveDismissDisabled()
            }
            .overlay {
                if usesFixedToolbar {
                    floatingToolbar
                        .padding(.trailing, AircraftMapView.defaultControlsInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                } else {
                    SheetToolbarOverlay(content: floatingToolbar, motion: toolbarMotion, gap: toolbarGap)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .onChange(of: usesFixedToolbar) {
                if usesFixedToolbar {
                    toolbarMotion.position = nil
                    onToolbarInsetChange(AircraftMapView.defaultControlsInset)
                }
            }
            .onChange(of: inspection) {
                inspectorDetent = FlightInspector.summaryDetent
                airportDetent = BottomSheet.expandedDetent
                sheetDetent = BottomSheet.compactDetent
                toolbarMotion.isSearchFocused = false
            }
            .onChange(of: inspectorDetent) {
                if selected != nil, inspectorDetent == BottomSheet.compactDetent {
                    store?.deselect()
                }
            }
            .onChange(of: airportDetent) {
                if airport != nil, airportDetent == BottomSheet.compactDetent {
                    store?.deselect()
                }
            }
    }

    @ViewBuilder private var sheetContent: some View {
        if let store {
            @Bindable var store = store
            Group {
                if let airport {
                    AirportInspector(airport: airport, close: store.deselect)
                        .id(airport.id)
                } else if let selected {
                    FlightInspector(track: selected, store: store, detent: $inspectorDetent)
                        .id(selected.id)
                } else {
                    flightBrowser
                }
            }
            .sheet(isPresented: $store.showSettings) { DisplaySettings(store: store) }
        } else {
            flightBrowser
        }
    }

    private var flightBrowser: some View {
        BottomSheet(sheetDetent: $sheetDetent) { focused in
            toolbarMotion.isSearchFocused = focused
        }
    }
}

#Preview {
    MapWithBottomSheet(mapStyle: .constant(.standard), scanErrorAlertMessage: .constant(nil),
                       locationControl: MapLocationControl()) {
        Map()
    }
}
