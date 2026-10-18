import SwiftUI
import UIKit

struct ContentView: View {
    @State private var store: TrackerStore
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ScanIndicatorStyle.settingsKey) private var scanIndicatorStyle = ScanIndicatorStyle.defaultStyle

    init(previewAircraft: AircraftAppearance? = nil, previewDemo: Bool = false) {
        _store = State(initialValue: TrackerStore(previewAircraft: previewAircraft, previewDemo: previewDemo))
    }

    var body: some View {
        let selected = store.selected
        let trailID = scenePhase == .active && !store.isDemo ? selected?.id : nil
        let trail = selected == nil || store.isDemo ? FlightTrail() : store.selectedTrail
        ZStack {
            MapWithBottomSheet {
                AircraftMapView(store: store, isActive: scenePhase == .active || store.isPreview,
                                trail: trail, trailAircraftID: selected?.id, trailFitRevision: store.trailFitRevision)
                    .ignoresSafeArea()
                    .accessibilityLabel("Aircraft map. Open the bottom sheet to browse nearby flights.")
            } sheet: { bottomSheet in
                bottomSheet
                    .environment(store)
                    .sheet(isPresented: $store.showSettings) { DisplaySettings(store: store) }
            }
            VStack(spacing: 14) {
                HStack(alignment: .top) {
                    if store.isDemoOverview {
                        Button("Live data", systemImage: "antenna.radiowaves.left.and.right", action: store.toggleDemo)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(TrackerTheme.panel, in: .rect(cornerRadius: 14))
                    } else if !store.isDemo {
                        scanIndicator
                    }
                    Spacer()
                    let controls = store.isDemoOverview ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
                    controls {
                        mapButton(store.is3D ? "3D" : "2D", symbol: nil, accessibility: "Toggle map perspective", action: store.toggle3D)
                        mapButton(nil, symbol: "slider.horizontal.3", accessibility: "Display settings") { store.showSettings = true }
                    }
                }
                Spacer(minLength: 8)
                if let selected {
                    FlightInspector(track: selected, store: store, hasFlightTrail: !trail.segments.isEmpty)
                        .padding(.bottom, BottomSheet.compactHeight)
                }
            }
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 8)
        }
        .tint(TrackerTheme.accent)
        .task(id: scenePhase) { if scenePhase == .active { await store.run() } }
        .task(id: trailID) { if let trailID { await store.loadSelectedTrail(for: trailID) } }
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
                )
            }
        } else {
            ScanIndicator(activity: store.scanActivity, errorMessage: store.errorMessage, details: nil)
        }
    }

    private func mapButton(_ text: String?, symbol: String?, accessibility: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let text { Text(text).font(.system(size: 14, weight: .bold, design: .rounded)) }
                else if let symbol { Image(systemName: symbol).font(.system(size: 17, weight: .medium)) }
            }.frame(width: 44, height: 44)
        }.background(TrackerTheme.panel, in: .rect(cornerRadius: 14)).accessibilityLabel(accessibility)
    }
}

enum TrackerTheme {
    private static let darkAccent = UIColor(red: 0.35, green: 0.89, blue: 0.93, alpha: 1)

    static let panelColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.035, green: 0.065, blue: 0.10, alpha: 0.96)
            : UIColor(white: 1, alpha: 0.96)
    }

    static let accentColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? darkAccent : UIColor(red: 0, green: 0.35, blue: 0.40, alpha: 1)
    }

    static let panel = Color(uiColor: panelColor)
    static let accent = Color(uiColor: accentColor)
    static let instrumentAccent = Color(uiColor: darkAccent)
    static let onAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.025, green: 0.055, blue: 0.085, alpha: 1) : .white
    })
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
