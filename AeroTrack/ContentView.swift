import SwiftUI
import UIKit

struct ContentView: View {
    @State private var store: TrackerStore
    @State private var locationControl = MapLocationControl()
    @State private var mapControlsInset = AircraftMapView.defaultControlsInset
    @State private var scanErrorAlertMessage: String?
    @State private var isWindowedOnIPad = false
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ScanIndicatorStyle.settingsKey) private var scanIndicatorStyle = ScanIndicatorStyle.defaultStyle
    @AppStorage(AircraftMapStyle.settingsKey) private var mapStyle = AircraftMapStyle.standard

    init(previewAircraft: AircraftAppearance? = nil, previewDemo: Bool = false) {
        _store = State(initialValue: TrackerStore(previewAircraft: previewAircraft, previewDemo: previewDemo))
    }

    var body: some View {
        let selected = store.selected
        let trailID = scenePhase == .active && !store.isDemo ? selected?.id : nil
        let statusRequest = scenePhase == .active ? selected.flatMap { store.flightStatusRequest(for: $0.flight) } : nil
        let trail = selected == nil || store.isDemo ? FlightTrail() : store.selectedTrail
        let route = selected.flatMap {
            FlightMapRoute(flightID: $0.id, status: store.flightStatus(for: $0.flight), catalog: store.airportCatalog)
        }
        ZStack {
            MapWithBottomSheet(selected: selected, airport: store.selectedAirport,
                               onToolbarInsetChange: { mapControlsInset = $0 },
                               mapStyle: $mapStyle, scanErrorAlertMessage: $scanErrorAlertMessage,
                               locationControl: locationControl) {
                AircraftMapView(store: store, isActive: scenePhase == .active || store.isPreview,
                                trail: trail, trailAircraftID: selected?.id, trailFitRevision: store.trailFitRevision,
                                controlsInset: mapControlsInset, mapStyle: mapStyle, locationControl: locationControl,
                                airportCatalog: store.isDemo ? nil : store.airportCatalog, selectedRoute: route)
                    .ignoresSafeArea()
                    .accessibilityLabel("Aircraft map. Open the bottom sheet to search for flights and airports.")
            }
            .environment(store)
            VStack(spacing: 14) {
                HStack(alignment: .top) {
                    if store.isDemoOverview {
                        Button("Back to live flights", systemImage: "chevron.backward", action: store.toggleDemo)
                            .font(.subheadline.weight(.semibold))
                            .controlSize(.large)
                            .buttonBorderShape(.capsule)
                            .buttonStyle(.glass)
                            .tint(.primary)
                    } else if !store.isDemo {
                        scanIndicator
                            .padding(.top, isWindowedOnIPad ? 44 : 0)
                    }
                    Spacer()
                }
                .padding(.horizontal, mapControlsInset)
                .ignoresSafeArea(.container, edges: .horizontal)
                Spacer(minLength: 8)
            }
            .padding(.top, AircraftMapView.topControlsInset)
        }
        .background {
            if UIDevice.current.userInterfaceIdiom == .pad {
                WindowSizeReader(isWindowed: $isWindowedOnIPad)
                    .allowsHitTesting(false)
            }
        }
        .tint(TrackerTheme.accent)
        .task(id: scenePhase) { if scenePhase == .active { await store.run() } }
        .task(id: store.isDemo) { await store.loadAirports() }
        .task(id: trailID) { if let trailID { await store.loadSelectedTrail(for: trailID) } }
        .task(id: statusRequest) { if let statusRequest { await store.loadSelectedFlightStatus(for: statusRequest) } }
    }

    private var showsExpandedScanIndicator: Bool {
        !store.isDemo && scanIndicatorStyle == .expanded
    }

    @ViewBuilder private var scanIndicator: some View {
        if showsExpandedScanIndicator {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                ScanIndicator(
                    activity: store.scanActivity,
                    errorMessage: store.errorMessage,
                    details: .init(aircraftCount: store.renderTracks(at: context.date).count, coverage: store.scanCoverage)
                ) { scanErrorAlertMessage = $0 }
            }
        } else {
            ScanIndicator(activity: store.scanActivity, errorMessage: store.errorMessage, details: nil) {
                scanErrorAlertMessage = $0
            }
        }
    }
}

private struct WindowSizeReader: UIViewRepresentable {
    @Binding var isWindowed: Bool

    func makeUIView(context: Context) -> ReaderView { ReaderView() }

    func updateUIView(_ view: ReaderView, context: Context) {
        view.isWindowed = $isWindowed
    }

    final class ReaderView: UIView {
        var isWindowed: Binding<Bool>?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // Read the latest size after layout so SwiftUI state changes outside the layout pass.
            Task { @MainActor [weak self] in
                guard let window = self?.window, let screen = window.windowScene?.screen,
                      let isWindowed = self?.isWindowed else { return }
                let windowed = window.bounds.size != screen.bounds.size
                if isWindowed.wrappedValue != windowed { isWindowed.wrappedValue = windowed }
            }
        }
    }
}

enum TrackerTheme {
    static let accentColor = UIColor(named: "AccentColor") ?? .systemIndigo
    static let periwinkleColor = accentColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
    static let indigoColor = UIColor(red: 59 / 255, green: 71 / 255, blue: 122 / 255, alpha: 1)

    static let surfaceColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 34 / 255, green: 39 / 255, blue: 71 / 255, alpha: 1)
            : UIColor(red: 241 / 255, green: 243 / 255, blue: 1, alpha: 1)
    }

    static let accent = Color(uiColor: accentColor)
    static let surface = Color(uiColor: surfaceColor)
    static let instrumentAccent = Color(uiColor: periwinkleColor)
    static let instrumentSky = Color(uiColor: indigoColor)
    static let instrumentGround = Color(red: 27 / 255, green: 28 / 255, blue: 59 / 255)
    static let warning = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemOrange : UIColor(red: 0.58, green: 0.25, blue: 0, alpha: 1)
    })
}

#Preview("All demo aircraft") {
    ContentView(previewDemo: true)
}

#Preview("A330-200 · White") {
    ContentView(previewAircraft: .init(airframe: .a330200))
}

#Preview("A330-300 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .a330300, liveryID: "lufthansa"))
}

#Preview("A330-300 · White") {
    ContentView(previewAircraft: .init(airframe: .a330300))
}

#Preview("A330-800neo · White") {
    ContentView(previewAircraft: .init(airframe: .a330800neo))
}

#Preview("A330-900neo · White") {
    ContentView(previewAircraft: .init(airframe: .a330900neo))
}

#Preview("A340-300 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .a340300, liveryID: "lufthansa"))
}

#Preview("A340-300 · White") {
    ContentView(previewAircraft: .init(airframe: .a340300))
}

#Preview("A350-900 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .a350900, liveryID: "lufthansa"))
}

#Preview("A350-900 · White") {
    ContentView(previewAircraft: .init(airframe: .a350900))
}

#Preview("A350-1000 · White") {
    ContentView(previewAircraft: .init(airframe: .a3501000))
}

#Preview("A350-1000 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .a3501000, liveryID: "lufthansa"))
}

#Preview("A220-100 · White") {
    ContentView(previewAircraft: .init(airframe: .a220100))
}

#Preview("A220-300 · White") {
    ContentView(previewAircraft: .init(airframe: .a220300))
}

#Preview("A319-100 · White") {
    ContentView(previewAircraft: .init(airframe: .a319100))
}

#Preview("A319-100 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .a319100, liveryID: "lufthansa"))
}

#Preview("A380 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .a380, liveryID: "lufthansa"))
}

#Preview("A380 · White") {
    ContentView(previewAircraft: .init(airframe: .a380))
}

#Preview("737 MAX 8 · White") {
    ContentView(previewAircraft: .init(airframe: .b737Max8))
}

#Preview("747-400 · White") {
    ContentView(previewAircraft: .init(airframe: .b747400))
}

#Preview("747-400 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .b747400, liveryID: "lufthansa"))
}

#Preview("747-8 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .b7478, liveryID: "lufthansa"))
}

#Preview("747-8 · White") {
    ContentView(previewAircraft: .init(airframe: .b7478))
}

#Preview("767-300 · White") {
    ContentView(previewAircraft: .init(airframe: .b767300))
}

#Preview("777-200ER · White") {
    ContentView(previewAircraft: .init(airframe: .b777200er))
}

#Preview("777-300ER · White") {
    ContentView(previewAircraft: .init(airframe: .b777300er))
}

#Preview("777 Freighter · White") {
    ContentView(previewAircraft: .init(airframe: .b777f))
}

#Preview("787-9 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .b7879, liveryID: "lufthansa"))
}

#Preview("787-9 · White") {
    ContentView(previewAircraft: .init(airframe: .b7879))
}

#Preview("Embraer 190 · White") {
    ContentView(previewAircraft: .init(airframe: .e190))
}

#Preview("Embraer 195 · White") {
    ContentView(previewAircraft: .init(airframe: .e195))
}

#Preview("Embraer 195 · Austrian") {
    ContentView(previewAircraft: .init(airframe: .e195, liveryID: "austrian"))
}

#Preview("E195-E2 · White") {
    ContentView(previewAircraft: .init(airframe: .e195e2))
}

#Preview("A320-200 · White") {
    ContentView(previewAircraft: .init(airframe: .a320200))
}

#Preview("A320-200 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .a320200, liveryID: "lufthansa"))
}

#Preview("A320neo · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .a320neo, liveryID: "lufthansa"))
}

#Preview("A320neo · White") {
    ContentView(previewAircraft: .init(airframe: .a320neo))
}

#Preview("A321 · White") {
    ContentView(previewAircraft: .init(airframe: .a321))
}

#Preview("A321 · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .a321, liveryID: "lufthansa"))
}

#Preview("A321neo · White") {
    ContentView(previewAircraft: .init(airframe: .a321neo))
}

#Preview("A321neo · Lufthansa") {
    ContentView(previewAircraft: .init(airframe: .a321neo, liveryID: "lufthansa"))
}
