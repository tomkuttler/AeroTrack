import SwiftUI
import UIKit

struct FlightInspector: View {
    static let summaryDetent = PresentationDetent.custom(SummaryDetent.self)
    static let expandedDetent = PresentationDetent.custom(ExpandedDetent.self)

    let track: FlightTrack
    let store: TrackerStore
    @Binding var detent: PresentationDetent
    var sampleSchedule: AeroDataBoxFlight? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var scrollPosition = ScrollPosition(edge: .top)
    private let contentInset: CGFloat = 22

    private struct SummaryDetent: CustomPresentationDetent {
        static func height(in context: Context) -> CGFloat? {
            FlightInspector.summaryHeight(for: context.dynamicTypeSize, availableHeight: context.maxDetentValue)
        }
    }

    private struct ExpandedDetent: CustomPresentationDetent {
        static func height(in context: Context) -> CGFloat? {
            min(BottomSheet.expandedHeight, context.maxDetentValue / 2)
        }
    }

    nonisolated static func summaryHeight(for size: DynamicTypeSize, availableHeight: CGFloat = .infinity) -> CGFloat {
        let preferredHeight: CGFloat = if size.isAccessibilitySize { 332 } else { size >= .xxLarge ? 284 : 220 }
        return min(preferredHeight, availableHeight * 0.45)
    }

    var body: some View {
        let hasFlightTrail = !store.isDemo && !store.selectedTrail.segments.isEmpty
        let showsLiveSchedule = !store.isDemo && !store.isPreview
        let flightStatus = sampleSchedule.map(FlightStatusResult.details)
            ?? (showsLiveSchedule ? store.flightStatus(for: track.flight) : nil)
        let schedule: AeroDataBoxFlight? = if case .details(let flight) = flightStatus {
            flight
        } else {
            nil
        }
        let airlineName = schedule?.airline?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let current = store.isDemo ? (store.renderTracks(at: context.date).first { $0.id == track.id } ?? track) : track
                let flight = current.flight
                let pose = current.pose(at: context.date)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        summary(for: flight, pose: pose, schedule: schedule, date: context.date)
                        Divider()
                        if showsLiveSchedule || sampleSchedule != nil {
                            FlightScheduleSection(result: flightStatus, hasKey: store.hasFlightStatusKey) {
                                store.showSettings = true
                            }
                            Divider()
                        }
                        details(for: flight, pose: pose, date: context.date, hasFlightTrail: hasFlightTrail)
                        if schedule != nil {
                            Divider()
                            Link("Flight data by AeroDataBox", destination: URL(string: "https://aerodatabox.com")!)
                                .font(.caption)
                        }
                    }
                    .padding(.horizontal, contentInset)
                    .padding(.top, 8)
                    .padding(.bottom, 44)
                }
                .scrollPosition($scrollPosition)
            }
            .navigationTitle(track.flight.callsign)
            .navigationSubtitle(airlineName)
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

    private func summary(for flight: Flight, pose: FlightPose, schedule: AeroDataBoxFlight?, date: Date) -> some View {
        let route = Group {
            if let schedule {
                FlightRouteSummary(flight: schedule, catalog: store.airportCatalog, date: date)
            }
        }
        let photo = aircraftPhoto(for: schedule)
        let telemetry = summaryMetrics(for: flight, pose: pose)

        return VStack(alignment: .leading, spacing: 10) {
            if dynamicTypeSize.isAccessibilitySize {
                route
                telemetry
                photo
            } else {
                if schedule != nil {
                    HStack(alignment: .top, spacing: 18) {
                        route.frame(maxWidth: .infinity, alignment: .leading)
                        photo
                    }
                }
                telemetry
            }
        }
    }

    private func summaryMetrics(for flight: Flight, pose: FlightPose) -> some View {
        let altitude = metric("Altitude", value: (pose.altitude / 0.3048).formatted(.number.precision(.fractionLength(0))), unit: "ft")
        let speed = metric("Ground speed", value: flight.speedKnots.formatted(.number.precision(.fractionLength(0))), unit: "kt")
        let registration = metric("Registration", value: store.isDemo || flight.registration.isEmpty ? "—" : flight.registration)
        let type = metric("Aircraft type", value: flight.aircraftType.isEmpty ? "—" : flight.aircraftType)

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 0) {
                altitude
                Spacer(minLength: 10)
                speed
                Spacer(minLength: 10)
                registration
                Spacer(minLength: 10)
                type
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 16) {
                    altitude.frame(maxWidth: .infinity, alignment: .leading)
                    speed.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(alignment: .top, spacing: 16) {
                    registration.frame(maxWidth: .infinity, alignment: .leading)
                    type.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private func aircraftPhoto(for schedule: AeroDataBoxFlight?) -> some View {
        if let photo = schedule?.aircraft?.image, let url = photo.imageURL {
            AircraftPhotoThumbnail(photo: photo, url: url)
        } else if sampleSchedule != nil {
            AircraftPhotoFrame {
                Image(systemName: "airplane")
                    .font(.title)
                    .foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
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

    private func metric(_ label: LocalizedStringKey, value: String, unit: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(.headline, design: .rounded, weight: .semibold)).monospacedDigit()
                if let unit {
                    Text(unit).font(.caption).foregroundStyle(.secondary)
                }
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
    let catalog: AirportCatalog?
    let date: Date
    @Environment(\.locale) private var locale

    var body: some View {
        let origin = flight.departure?.airport
        let destination = flight.arrival?.airport
        if origin?.label != nil || destination?.label != nil {
            VStack(spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    endpoint("Origin", airport: origin)
                    Image(systemName: "arrow.forward")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    endpoint("Destination", airport: destination)
                }
                if let interval = flight.routeInterval {
                    progress(for: interval)
                }
            }
        }
    }

    private func endpoint(_ role: LocalizedStringKey, airport: AeroDataBoxFlight.Airport?) -> some View {
        let label = airport?.label
        let country = countryName(for: airport)
        return VStack(spacing: 1) {
            Text(label ?? "—")
                .font(.title2.bold())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            if let country {
                Text(country)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(role)
        .accessibilityValue(country.map { "\(label ?? "Unavailable"), \($0)" } ?? label ?? "Unavailable")
    }

    private func progress(for interval: DateInterval) -> some View {
        let elapsed = date.timeIntervalSince(interval.start)
        let remaining = interval.end.timeIntervalSince(date)
        let arrived = flight.status == "Arrived"
        let fraction = arrived ? 1 : min(1, max(0, elapsed / interval.duration))

        return VStack(spacing: 4) {
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .tint(TrackerTheme.accent)
                .accessibilityLabel("Estimated flight progress")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                let departure = elapsed < 0 ? Text("Departs in \(duration(-elapsed))") : Text("Departed \(duration(elapsed)) ago")
                departure.frame(maxWidth: .infinity, alignment: .leading)
                arrivalLabel(remaining: remaining, arrived: arrived)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
    }

    private func arrivalLabel(remaining: TimeInterval, arrived: Bool) -> Text {
        if arrived { return remaining <= 0 ? Text("Arrived \(duration(-remaining)) ago") : Text("Arrived") }
        if remaining <= 0 { return Text("Arrival estimate passed") }
        return Text("Arriving in \(duration(remaining))")
    }

    private func duration(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .hourMinute(padHourToLength: 2)).locale(locale))
    }

    private func countryName(for airport: AeroDataBoxFlight.Airport?) -> String? {
        guard let airport else { return nil }
        let reported = airport.countryCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        let country = reported.flatMap { $0.isEmpty ? nil : $0 }
            ?? catalog?.airport(icao: airport.icao, iata: airport.iata)?.country
        guard let country, !country.isEmpty else { return nil }
        return locale.localizedString(forRegionCode: country.uppercased()) ?? country
    }
}

private struct AircraftPhotoThumbnail: View {
    let photo: AeroDataBoxFlight.Photo
    let url: URL
    @State private var showsPhoto = false

    private var credit: String? {
        guard let author = photo.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty else { return nil }
        return "© \(author)"
    }

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                Button {
                    showsPhoto = true
                } label: {
                    AircraftPhotoFrame {
                        image.resizable().scaledToFit()
                            .overlay(alignment: .bottomTrailing) {
                                if let credit {
                                    Text(credit)
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(.black.opacity(0.7), in: .capsule)
                                        .padding(4)
                                }
                            }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View aircraft photo")
                .accessibilityValue(credit ?? "")
                .fullScreenCover(isPresented: $showsPhoto) {
                    AircraftPhotoViewer(image: image, credit: credit, sourceURL: photo.sourceURL ?? url)
                }
            case .empty:
                AircraftPhotoFrame {
                    ProgressView().controlSize(.small)
                }
            default:
                EmptyView()
            }
        }
    }
}

private struct AircraftPhotoViewer: View {
    let image: Image
    let credit: String?
    let sourceURL: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZoomableAircraftPhoto(image: image)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Link(destination: sourceURL) {
                    Label(credit ?? "Photo source", systemImage: "arrow.up.right")
                        .multilineTextAlignment(.center)
                }
                .buttonStyle(.bordered)
                .padding()
            }
            .background(.black)
            .navigationTitle("Aircraft photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct ZoomableAircraftPhoto: UIViewControllerRepresentable {
    let image: Image

    func makeUIViewController(context: Context) -> Controller { Controller(image: image) }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.updateImage(image)
    }

    private struct Photo: View {
        let image: Image

        var body: some View {
            image.resizable().scaledToFit().accessibilityLabel("Aircraft photo")
        }
    }

    final class Controller: UIViewController, UIScrollViewDelegate {
        private let scrollView = UIScrollView()
        private let photo: UIHostingController<Photo>
        private var fittedViewport: CGSize?

        init(image: Image) {
            photo = UIHostingController(rootView: Photo(image: image))
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() { view = scrollView }

        override func viewDidLoad() {
            super.viewDidLoad()
            scrollView.backgroundColor = .black
            scrollView.contentInsetAdjustmentBehavior = .never
            scrollView.minimumZoomScale = 1
            scrollView.maximumZoomScale = 5
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.showsVerticalScrollIndicator = false
            scrollView.delegate = self

            addChild(photo)
            photo.safeAreaRegions = []
            photo.view.backgroundColor = .clear
            scrollView.addSubview(photo.view)
            photo.didMove(toParent: self)

            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
            doubleTap.numberOfTapsRequired = 2
            scrollView.addGestureRecognizer(doubleTap)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let viewport = scrollView.bounds.size
            guard viewport.width > 0, viewport.height > 0, fittedViewport != viewport else { return }
            fittedViewport = viewport

            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: false)
            let size = photo.sizeThatFits(in: viewport)
            photo.view.frame = CGRect(origin: .zero, size: size)
            scrollView.contentSize = size
            centerPhoto()
            scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
        }

        func updateImage(_ image: Image) {
            guard photo.rootView.image != image else { return }
            photo.rootView = Photo(image: image)
            fittedViewport = nil
            viewIfLoaded?.setNeedsLayout()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo.view }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPhoto() }

        private func centerPhoto() {
            let horizontal = max(0, (scrollView.bounds.width - photo.view.frame.width) / 2)
            let vertical = max(0, (scrollView.bounds.height - photo.view.frame.height) / 2)
            let insets = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
            if scrollView.contentInset != insets { scrollView.contentInset = insets }
        }

        @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
            if scrollView.zoomScale > scrollView.minimumZoomScale {
                scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
                return
            }
            let targetScale: CGFloat = 2.5
            let center = gesture.location(in: photo.view)
            let width = scrollView.bounds.width / targetScale
            let height = scrollView.bounds.height / targetScale
            let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
            scrollView.zoom(to: rect, animated: true)
        }
    }
}

private struct AircraftPhotoFrame<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(width: 120, height: 80)
            .background(.secondary.opacity(0.09))
            .clipShape(.rect(cornerRadius: 10))
    }
}

private struct FlightScheduleSection: View {
    let result: FlightStatusResult?
    let hasKey: Bool
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Flight schedule").font(.headline)
            switch result {
            case .details(let flight):
                movement("Departure", flight.departure)
                movement("Arrival", flight.arrival)
            case _ where !hasKey:
                Button("Set up AeroDataBox", action: openSettings).font(.subheadline)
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

#if DEBUG
#Preview("Flight details sheet · AeroDataBox sample") {
    FlightScheduleSheetPreview()
}

private struct FlightScheduleSheetPreview: View {
    private static let aircraft = AircraftAppearance(airframe: .a330300, liveryID: "lufthansa")
    @State private var store = TrackerStore(previewAircraft: Self.aircraft)
    @State private var detent = FlightInspector.summaryDetent

    private static let schedule: AeroDataBoxFlight? = {
        let departure = Date.now.addingTimeInterval(-2 * 3600)
        let arrival = departure.addingTimeInterval(9 * 3600)
        return try? JSONDecoder().decode(AeroDataBoxFlight.self, from: Data("""
        {
          "status": "EnRoute",
          "airline": {"name": "Lufthansa", "iata": "LH", "icao": "DLH"},
          "departure": {
            "airport": {"iata": "FRA", "icao": "EDDF", "name": "Frankfurt Airport", "timeZone": "Europe/Berlin", "countryCode": "DE"},
            "scheduledTime": {"utc": "\(departure.ISO8601Format())"},
            "revisedTime": {"utc": "\(departure.addingTimeInterval(18 * 60).ISO8601Format())"}
          },
          "arrival": {
            "airport": {"iata": "JFK", "icao": "KJFK", "name": "New York JFK", "timeZone": "America/New_York", "countryCode": "US"},
            "scheduledTime": {"utc": "\(arrival.ISO8601Format())"},
            "revisedTime": {"utc": "\(arrival.addingTimeInterval(12 * 60).ISO8601Format())"}
          }
        }
        """.utf8))
    }()

    var body: some View {
        Button("Show flight details") {
            detent = FlightInspector.summaryDetent
            store.select(DemoFlights.id(for: Self.aircraft))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TrackerTheme.surface)
        .tint(TrackerTheme.accent)
        .sheet(isPresented: Binding(
            get: { store.selectedID != nil },
            set: { if !$0 { store.deselect() } }
        )) {
            if let track = store.selected, let schedule = Self.schedule {
                FlightInspector(track: track, store: store, detent: $detent, sampleSchedule: schedule)
                    .presentationDetents([FlightInspector.summaryDetent, FlightInspector.expandedDetent], selection: $detent)
                    .presentationDragIndicator(.visible)
                    .presentationContentInteraction(.resizes)
                    .tint(TrackerTheme.accent)
            } else {
                ContentUnavailableView("Sample flight unavailable", systemImage: "airplane")
            }
        }
    }
}
#endif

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
                context.fill(Path(CGRect(x: -100, y: -150, width: 200, height: 150)), with: .color(TrackerTheme.instrumentSky))
                context.fill(Path(CGRect(x: -100, y: 0, width: 200, height: 150)), with: .color(TrackerTheme.instrumentGround))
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
