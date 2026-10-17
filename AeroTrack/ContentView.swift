import SwiftUI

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
                    .accessibilityLabel("Aircraft map. Use the Flights button to select an aircraft.")
            } sheet: { bottomSheet in
                bottomSheet
                    .sheet(isPresented: $store.showFlights) { FlightList(store: store) }
                    .sheet(isPresented: $store.showSettings) { DisplaySettings(store: store) }
            }
            VStack(spacing: 14) {
                header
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
        .foregroundStyle(.white).preferredColorScheme(.dark).tint(TrackerTheme.accent)
        .task(id: scenePhase) { if scenePhase == .active { await store.run() } }
        .task(id: trailID) { if let trailID { await store.loadSelectedTrail(for: trailID) } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                HStack(spacing: 9) {
                    Image(systemName: "airplane").font(.title2).foregroundStyle(TrackerTheme.accent)
                    Text("AeroTrack").font(.system(size: 25, weight: .bold, design: .rounded))
                }
                Spacer()
                Button { store.showFlights = true } label: {
                    Image(systemName: "list.bullet").font(.system(size: 18, weight: .semibold)).frame(width: 40, height: 40)
                }
                .accessibilityLabel("Browse flights")
                .background(.white.opacity(0.07), in: .rect(cornerRadius: 12))
            }
            HStack(spacing: 7) {
                Circle().fill(store.isDemo ? .orange : TrackerTheme.accent).frame(width: 5, height: 5)
                scanLabel
                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1)
                Spacer()
                if !showsExpandedScanIndicator {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("\(store.renderTracks(at: context.date).count) aircraft")
                            .font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
        }
        .padding(17).background(TrackerTheme.panel, in: .rect(cornerRadius: 23))
        .overlay(RoundedRectangle(cornerRadius: 23).strokeBorder(.white.opacity(0.08)))
    }

    private var scanLabel: Text {
        if store.isDemo { return Text("DEMO AIRSPACE") }
        guard let coverage = store.scanCoverage else { return Text("ADSB.LOL") }
        if showsExpandedScanIndicator {
            return coverage.isPartial ? Text("ADSB.LOL · PARTIAL COVERAGE") : Text("ADSB.LOL")
        }
        if coverage.isPartial { return Text("\(coverage.radius) NM SCAN · PARTIAL COVERAGE") }
        return Text("ADSB.LOL · \(coverage.radius) NM SCAN")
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

enum ScanIndicatorStyle: String {
    case compact, expanded

    static let settingsKey = "scanIndicatorStyle"
    static let defaultStyle: Self = .compact
}

private struct ScanIndicator: View {
    struct Details {
        let aircraftCount: Int
        let coverage: ScanArea.Coverage?

        var radiusLabel: Text {
            if let coverage { return Text("\(coverage.radius) NM radius") }
            return Text("Scan radius unavailable")
        }
    }

    let activity: ScanActivity
    let errorMessage: String?
    let details: Details?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var alertMessage: String?

    private var visibleError: String? { activity.isFetching ? nil : errorMessage }

    private var showsErrorAlert: Binding<Bool> {
        Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })
    }

    var body: some View {
        indicator
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Flight data")
            .accessibilityValue(accessibilityStatus)
            .accessibilityHidden(visibleError != nil)
            .allowsHitTesting(false)
            .frame(minWidth: 44, minHeight: 44, alignment: .topLeading)
            .overlay {
                if let visibleError {
                    Button {
                        alertMessage = visibleError
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show scan error")
                    .accessibilityValue(accessibilityStatus)
                }
            }
            .alert("Unable to refresh flights", isPresented: showsErrorAlert, presenting: alertMessage) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message)
            }
    }

    @ViewBuilder private var indicator: some View {
        if let details {
            HStack(spacing: 8) {
                animatedDot.frame(width: 20, height: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(details.aircraftCount) aircraft")
                        .font(.subheadline.weight(.semibold))
                    details.radiusLabel
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(TrackerTheme.panel, in: .rect(cornerRadius: 12))
        } else {
            animatedDot
                .frame(width: 24, height: 24)
                .background(TrackerTheme.panel, in: Circle())
        }
    }

    private var animatedDot: some View {
        Group {
            if reduceMotion {
                dot(progress: 1)
            } else {
                KeyframeAnimator(initialValue: 1.0, trigger: activity.pulseStartedAt) { progress in
                    dot(progress: progress)
                } keyframes: { progress in
                    let start = progress < 1 ? progress : 0
                    MoveKeyframe(start)
                    LinearKeyframe(1.0, duration: (1 - start) * ScanActivity.pulseDuration)
                }
            }
        }
    }

    private func dot(progress: Double) -> some View {
        let color: Color = if visibleError != nil {
            .red
        } else if activity.isFetching || progress < 1 {
            .green
        } else {
            .white.opacity(0.42)
        }
        let remaining = 1 - progress
        return ZStack {
            Circle()
                .fill(color)
                .scaleEffect(1 + 1.5 * (1 - remaining * remaining))
                .opacity(0.5 * remaining)
            Circle().fill(color)
        }
        .frame(width: 8, height: 8)
    }

    private var accessibilityStatus: Text {
        let status: Text = if visibleError != nil {
            Text("Scan failed")
        } else if activity.isFetching {
            Text("Fetching aircraft")
        } else {
            Text("Waiting for the next scan")
        }
        guard let details else { return status }
        return Text("\(status), \(details.aircraftCount) aircraft, \(details.radiusLabel)")
    }
}

enum TrackerTheme {
    static let ink = Color(red: 0.025, green: 0.055, blue: 0.085)
    static let panel = Color(red: 0.035, green: 0.065, blue: 0.10).opacity(0.96)
    static let accent = Color(red: 0.35, green: 0.89, blue: 0.93)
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
