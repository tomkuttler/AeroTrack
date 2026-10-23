import SwiftUI

struct FlightInspector: View {
    static let summaryDetent = PresentationDetent.custom(SummaryDetent.self)
    static let expandedDetent = PresentationDetent.custom(ExpandedDetent.self)

    let track: FlightTrack
    let store: TrackerStore
    @Binding var detent: PresentationDetent
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var scrollPosition = ScrollPosition(edge: .top)
    private let contentInset: CGFloat = 22

    private struct SummaryDetent: CustomPresentationDetent {
        static func height(in context: Context) -> CGFloat? {
            min(FlightInspector.summaryHeight(for: context.dynamicTypeSize), context.maxDetentValue * 0.4)
        }
    }

    private struct ExpandedDetent: CustomPresentationDetent {
        static func height(in context: Context) -> CGFloat? {
            min(BottomSheet.expandedHeight, context.maxDetentValue / 2)
        }
    }

    nonisolated static func summaryHeight(for size: DynamicTypeSize) -> CGFloat {
        if size.isAccessibilitySize { return 270 }
        return size >= .xxLarge ? 208 : 172
    }

    var body: some View {
        let hasFlightTrail = !store.isDemo && !store.selectedTrail.segments.isEmpty
        let flightStatus = store.isDemo || store.isPreview ? nil : store.flightStatus(for: track.flight)
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let current = store.isDemo ? (store.renderTracks(at: context.date).first { $0.id == track.id } ?? track) : track
                let flight = current.flight
                let pose = current.pose(at: context.date)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        summary(for: flight, pose: pose, flightStatus: flightStatus)
                        Divider()
                        if !store.isDemo, !store.isPreview {
                            FlightScheduleSection(result: flightStatus, hasKey: store.hasFlightStatusKey) {
                                store.showSettings = true
                            }
                            Divider()
                        }
                        details(for: flight, pose: pose, date: context.date, hasFlightTrail: hasFlightTrail)
                    }
                    .padding(.horizontal, contentInset)
                    .padding(.top, 8)
                    .padding(.bottom, 44)
                }
                .scrollPosition($scrollPosition)
            }
            .navigationTitle(track.flight.callsign)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.isFollowing {
                        followButton
                            .buttonStyle(.borderedProminent)
                            .tint(TrackerTheme.accent)
                    } else {
                        followButton.tint(.primary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close aircraft details", systemImage: "xmark", action: store.deselect)
                        .labelStyle(.iconOnly)
                        .tint(.primary)
                }
            }
        }
        .onChange(of: detent) {
            if detent == Self.summaryDetent { scrollPosition.scrollTo(edge: .top) }
        }
    }

    private var followButton: some View {
        Button {
            if store.isFollowing { store.isFollowing = false }
            else { store.followSelectedAircraft() }
        } label: {
            Label(store.isFollowing ? "Stop following aircraft" : "Follow aircraft",
                  image: "custom.airplane.up.right.viewfinder")
        }
        .labelStyle(.iconOnly)
    }

    private func summary(for flight: Flight, pose: FlightPose, flightStatus: FlightStatusResult?) -> some View {
        let metricsLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 24))

        return VStack(alignment: .leading, spacing: 12) {
            Group {
                if store.isDemo {
                    Text("Demo flight · \(flight.aircraftType)")
                } else {
                    Text("\(flight.registration) · \(flight.aircraftType)")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if case .details(let status) = flightStatus {
                FlightRouteSummary(flight: status)
            }
            metricsLayout {
                metric("Altitude", value: (pose.altitude / 0.3048).formatted(.number.precision(.fractionLength(0))), unit: "ft")
                metric("Ground speed", value: flight.speedKnots.formatted(.number.precision(.fractionLength(0))), unit: "kt")
            }
        }
    }

    private func details(for flight: Flight, pose: FlightPose, date: Date, hasFlightTrail: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(store.appearance(for: flight).displayName()).font(.headline)
            HStack(alignment: .top, spacing: 24) {
                metric("Vertical speed",
                       value: flight.hasVerticalRate ? flight.verticalRate.formatted(.number.precision(.fractionLength(0)).sign(strategy: .always())) : "—",
                       unit: "ft/min")
                if !store.isDemo {
                    telemetryStatus("Squawk", value: flight.squawk.map { Text(verbatim: $0) } ?? Text("Unavailable"))
                    telemetryStatus("Emergency", value: Text(flight.emergencyStatus?.label ?? "Unavailable"),
                                    highlighted: flight.emergencyStatus?.requiresAttention == true)
                }
            }
            Divider()
            HStack(spacing: 12) {
                AttitudeIndicator(pitch: pose.pitch, roll: pose.roll).frame(width: 65, height: 65).accessibilityHidden(true)
                HStack(alignment: .top, spacing: 0) {
                    attitude("YAW", value: pose.heading, source: flight.trueHeading == nil ? (flight.hasTrack ? "Track est." : "Unknown · 0°") : "True hdg.")
                    attitude("PITCH", value: pose.pitch, source: flight.hasVerticalRate ? "Path est." : "Unknown · 0°")
                    attitude("ROLL", value: pose.roll, source: flight.roll == nil ? (flight.trackRate == nil ? "Unknown · 0°" : "Turn est.") : "Reported")
                }
            }
            Button { store.showSettings = true } label: {
                Text("\(Int(store.modelScale))× model").font(.system(size: 11, weight: .semibold, design: .monospaced)).padding(12)
            }
            .background(.primary.opacity(0.07), in: .rect(cornerRadius: 11))
            .frame(maxWidth: .infinity, alignment: .trailing)
            if hasFlightTrail { FlightTrailLegend() }
            Text(store.isDemo ? "Demo attitude · scale affects model size only" : "\(max(0, Int(date.timeIntervalSince(flight.observedAt))))s since position · pitch is flight path, not measured attitude")
                .font(.caption)
                .foregroundStyle(.secondary)
            if !store.isDemo {
                if hasFlightTrail {
                    Button("Fit path", systemImage: "map") {
                        detent = Self.summaryDetent
                        store.fitSelectedTrail()
                    }
                    .font(.caption.bold())
                    .accessibilityLabel("Fit flight path on map")
                } else {
                    Text(store.isLoadingTrail ? "Loading flight path…" : "Flight path unavailable")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func telemetryStatus(_ label: LocalizedStringKey, value: Text, highlighted: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .textCase(.uppercase)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.secondary)
            value
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(highlighted ? TrackerTheme.warning : .primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func metric(_ label: LocalizedStringKey, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(.headline, design: .rounded, weight: .semibold)).monospacedDigit()
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func attitude(_ label: String, value: Double, source: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
            Text("\(value.formatted(.number.precision(.fractionLength(1))))°").font(.system(size: 17, weight: .medium, design: .monospaced)).monospacedDigit()
            Text(source).font(.system(size: 8)).foregroundStyle(TrackerTheme.accent)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FlightRouteSummary: View {
    let flight: AeroDataBoxFlight

    var body: some View {
        let origin = flight.departure?.airport?.label
        let destination = flight.arrival?.airport?.label
        if origin != nil || destination != nil {
            ViewThatFits(in: .horizontal) {
                HStack {
                    route(origin: origin, destination: destination)
                    Spacer()
                    attribution
                }
                VStack(alignment: .leading, spacing: 4) {
                    route(origin: origin, destination: destination)
                    attribution
                }
            }
        } else {
            attribution
        }
    }

    private func route(origin: String?, destination: String?) -> some View {
        Text("\(origin ?? "—") → \(destination ?? "—")")
            .font(.subheadline.weight(.semibold))
            .accessibilityLabel("Origin \(origin ?? "unavailable"), destination \(destination ?? "unavailable")")
    }

    private var attribution: some View {
        Link("AeroDataBox", destination: URL(string: "https://aerodatabox.com")!)
            .font(.caption)
    }
}

private struct FlightScheduleSection: View {
    let result: FlightStatusResult?
    let hasKey: Bool
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Flight schedule").font(.headline)
            if !hasKey {
                Button("Set up AeroDataBox", action: openSettings).font(.subheadline)
            } else {
                switch result {
                case .details(let flight):
                    movement("Departure", flight.departure)
                    movement("Arrival", flight.arrival)
                case .none:
                    ProgressView("Loading flight schedule…").font(.subheadline)
                case .noMatch:
                    message("No matching flight schedule")
                case .credentialsRejected:
                    message("AeroDataBox rejected the key or subscription.")
                    Button("Update API key", action: openSettings).font(.subheadline)
                case .quotaExceeded:
                    message("AeroDataBox request limit reached.")
                case .unavailable:
                    message("Flight schedule temporarily unavailable.")
                }
            }
        }
    }

    private func movement(_ title: LocalizedStringKey, _ movement: AeroDataBoxFlight.Movement?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(movement?.airport?.name ?? movement?.airport?.label ?? "Airport unavailable")
                .font(.subheadline)
            LabeledContent("Scheduled", value: time(movement?.scheduledTime, at: movement?.airport))
            LabeledContent("Updated", value: time(movement?.revisedTime, at: movement?.airport))
            LabeledContent("Delay") {
                if let minutes = movement?.delayMinutes {
                    if minutes > 0 {
                        Text("\(minutes) min late").foregroundStyle(TrackerTheme.warning)
                    } else if minutes < 0 {
                        Text("\(-minutes) min early")
                    } else {
                        Text("On schedule")
                    }
                } else {
                    Text("Unavailable")
                }
            }
        }
        .font(.caption)
        .padding(.vertical, 3)
    }

    private func time(_ time: AeroDataBoxFlight.Time?, at airport: AeroDataBoxFlight.Airport?) -> String {
        guard let time, let date = time.date else { return "Unavailable" }
        let localZone = airport?.timeZone.flatMap { TimeZone(identifier: $0) } ?? time.localZone
        let zone = localZone ?? TimeZone(secondsFromGMT: 0)!
        let formatted = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone))
        return localZone == nil ? "\(formatted) UTC" : formatted
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary)
    }
}

#Preview("Flight details sheet") {
    ContentView(previewAircraft: .init(airframe: .a330300, liveryID: "lufthansa"))
}

private struct FlightTrailLegend: View {
    var body: some View {
        HStack(spacing: 12) {
            Text("Path altitude")
                .font(.caption2.weight(.semibold))
            VStack(spacing: 3) {
                Capsule()
                    .fill(.linearGradient(colors: TrailAltitudePalette.stops.map { Color(uiColor: $0.color) },
                                          startPoint: .leading, endPoint: .trailing))
                    .frame(height: 4)
                HStack(spacing: 0) {
                    Text("0").frame(maxWidth: .infinity, alignment: .leading)
                    Text("20,000").frame(maxWidth: .infinity)
                    Text("40,000+ ft").frame(maxWidth: .infinity, alignment: .trailing)
                }
                .font(.caption2.monospacedDigit())
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Flight path altitude")
        .accessibilityValue("Blue at ground level, turquoise at 20,000 feet, gold at 40,000 feet and higher")
    }
}

private extension EmergencyStatus {
    var label: LocalizedStringKey {
        switch self {
        case .none: "None"
        case .general: "General emergency"
        case .lifeguard: "Medical priority"
        case .minfuel: "Minimum fuel"
        case .nordo: "Radio failure"
        case .unlawful: "Unlawful interference"
        case .downed: "Downed aircraft"
        case .reserved: "Reserved"
        case .unknown: "Unknown"
        }
    }

    var requiresAttention: Bool {
        switch self {
        case .none, .reserved, .unknown: false
        default: true
        }
    }
}

struct AttitudeIndicator: View {
    let pitch: Double
    let roll: Double

    var body: some View {
        ZStack {
            Canvas { context, size in
                context.translateBy(x: size.width / 2, y: size.height / 2)
                context.rotate(by: .degrees(-roll))
                context.translateBy(x: 0, y: pitch * 1.3)
                context.fill(Path(CGRect(x: -100, y: -150, width: 200, height: 150)), with: .color(Color(red: 0.12, green: 0.31, blue: 0.42)))
                context.fill(Path(CGRect(x: -100, y: 0, width: 200, height: 150)), with: .color(Color(red: 0.17, green: 0.21, blue: 0.23)))
                var line = Path(); line.move(to: CGPoint(x: -100, y: 0)); line.addLine(to: CGPoint(x: 100, y: 0))
                context.stroke(line, with: .color(.white.opacity(0.6)), lineWidth: 1)
                for y in [-20.0, -10, 10, 20] {
                    var tick = Path(); tick.move(to: CGPoint(x: -8, y: y)); tick.addLine(to: CGPoint(x: 8, y: y))
                    context.stroke(tick, with: .color(.white.opacity(0.3)), lineWidth: 1)
                }
            }
            HStack(spacing: 3) {
                Rectangle().frame(width: 13, height: 2)
                Circle().frame(width: 4, height: 4)
                Rectangle().frame(width: 13, height: 2)
            }.foregroundStyle(TrackerTheme.instrumentAccent)
        }.clipShape(Circle()).overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 2))
    }
}
