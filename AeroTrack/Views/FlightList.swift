import SwiftUI

struct FlightList: View {
    let store: TrackerStore
    let search: String
    let collapseSheet: () -> Void
    var searchWorldwide: (() -> Void)?

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let flights = store.renderTracks(at: context.date).filter {
                query.isEmpty || $0.flight.callsign.localizedStandardContains(query)
                    || $0.flight.registration.localizedStandardContains(query)
                    || (!store.isDemo && $0.flight.id.localizedStandardContains(query))
                    || (store.isDemo && store.appearance(for: $0.flight).displayName().localizedStandardContains(query))
            }

            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.isDemo ? "Demo aircraft" : "Nearby flights")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Group {
                        if flights.isEmpty, !query.isEmpty {
                            Text(store.isLoading ? "Scanning airspace…" : "No matches")
                        } else {
                            flightSummary(count: flights.count)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.bottom, 8)

                if flights.isEmpty && query.isEmpty {
                    ContentUnavailableView(
                        store.isLoading ? "Scanning airspace" : "No matching aircraft",
                        systemImage: "airplane",
                        description: Text("Move the map to another area for the next scan.")
                    )
                }

                if let searchWorldwide, !store.isDemo, !store.isPreview, !query.isEmpty {
                    Button("Search flights worldwide", systemImage: "globe", action: searchWorldwide)
                        .font(.subheadline)
                        .padding(.vertical, 8)
                }

                ForEach(flights) { track in
                    Button {
                        store.select(track.id)
                        if !store.isDemo, !query.isEmpty { store.followSelectedAircraft() }
                        collapseSheet()
                    } label: {
                        FlightListRow(flight: track.flight, demoName: store.isDemo ? store.appearance(for: track.flight).displayName() : nil)
                    }
                    .buttonStyle(.plain)
                    Divider()
                }

                if store.isDemo {
                    Button("Switch to live adsb.lol data", systemImage: "antenna.radiowaves.left.and.right") {
                        store.toggleDemo()
                        collapseSheet()
                    }
                    .padding(.top, 12)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    private func flightSummary(count: Int) -> Text {
        guard !store.isDemo, let coverage = store.scanCoverage else { return Text("\(count) aircraft") }
        if coverage.isPartial {
            return Text("\(count) aircraft · \(coverage.radius) NM radius · Partial coverage")
        }
        return Text("\(count) aircraft · \(coverage.radius) NM radius")
    }
}

struct WorldwideFlightResults: View {
    enum State {
        case invalidQuery, loading, results([Flight]), expired, rateLimited, failure
    }

    let state: State
    let retry: () -> Void
    let select: (Flight) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Text("Worldwide flights")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 8)

            switch state {
            case .invalidQuery:
                ContentUnavailableView("Enter a flight identifier", systemImage: "magnifyingglass",
                                       description: Text("Use a full callsign, registration, or ICAO hex code."))
            case .loading:
                ProgressView("Searching worldwide…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            case .results(let flights) where flights.isEmpty:
                ContentUnavailableView("No matching live aircraft", systemImage: "airplane",
                                       description: Text("Try a full callsign, registration, or ICAO hex code."))
            case .results(let flights):
                ForEach(flights) { flight in
                    Button { select(flight) } label: {
                        FlightListRow(flight: flight)
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
            case .expired:
                retryView("Position expired", message: "Search again for the aircraft’s latest position.")
            case .rateLimited:
                ContentUnavailableView("Live feed limit reached", systemImage: "clock",
                                       description: Text("adsb.lol is limiting requests. Try again later."))
            case .failure:
                retryView("Search unavailable", message: "The live feed couldn’t complete the search.")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 24)
    }

    private func retryView(_ title: LocalizedStringKey, message: LocalizedStringKey) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "airplane")
        } description: {
            Text(message)
        } actions: {
            Button("Search again", action: retry)
        }
    }
}

private struct FlightListRow: View {
    let flight: Flight
    var demoName: String?

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: "airplane")
                .foregroundStyle(TrackerTheme.accent)
                .frame(width: 36, height: 36)
                .background(TrackerTheme.accent.opacity(0.1), in: .rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(demoName ?? flight.callsign)
                    .font(.headline)
                Text("\(demoName == nil ? flight.registration : flight.callsign) · \(flight.aircraftType)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(Int(flight.altitudeMeters / 0.3048)) ft")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

#Preview("Nearby flights") {
    FlightListPreview(store: FlightListPreview.nearbyStore())
}

#Preview("Demo aircraft") {
    FlightListPreview(store: TrackerStore(previewDemo: true))
}

#Preview("Filtered flights") {
    FlightListPreview(store: FlightListPreview.nearbyStore(), search: "DLH")
}

#Preview("No matching aircraft") {
    FlightListPreview(store: FlightListPreview.nearbyStore(), search: "ZZZ")
}

private struct FlightListPreview: View {
    let store: TrackerStore
    var search = ""

    var body: some View {
        ScrollView {
            FlightList(store: store, search: search, collapseSheet: {})
        }
        .background(TrackerTheme.surface)
        .tint(TrackerTheme.accent)
    }

    static func nearbyStore() -> TrackerStore {
        let store = TrackerStore()
        store.isDemo = false

        let now = Date.now
        let center = GeoPoint.frankfurt
        let samples: [(callsign: String, registration: String, type: String, altitude: Double)] = [
            ("DLH123", "D-AIQR", "A320", 10_668),
            ("KLM456", "PH-BXA", "B738", 9_144),
            ("SWR789", "HB-JCA", "BCS3", 11_582)
        ]
        store.tracks = samples.map { sample in
            let flight = Flight(
                id: sample.registration, callsign: sample.callsign, registration: sample.registration,
                aircraftType: sample.type, position: center, altitudeMeters: sample.altitude,
                geometricAltitude: true, speedKnots: 420, track: 90, trueHeading: 90,
                roll: nil, trackRate: nil, verticalRate: 0, trueAirspeed: nil,
                observedAt: now, onGround: false
            )
            return FlightTrack(flight: flight, correctionFrom: nil, receivedAt: now)
        }
        store.updateScanArea(ScanArea(center: center, corners: [center.destination(meters: 90_000, bearing: 0)]))
        return store
    }
}
