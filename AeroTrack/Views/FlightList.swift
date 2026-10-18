import SwiftUI

struct FlightList: View {
    let store: TrackerStore
    let search: String
    let collapseSheet: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let flights = store.renderTracks(at: context.date).filter {
                search.isEmpty || $0.flight.callsign.localizedStandardContains(search)
                    || $0.flight.registration.localizedStandardContains(search)
                    || (store.isDemo && store.appearance(for: $0.flight).displayName().localizedStandardContains(search))
            }

            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.isDemo ? "Demo aircraft" : "Nearby flights")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    flightSummary(count: flights.count)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 8)

                if flights.isEmpty {
                    ContentUnavailableView(
                        store.isLoading ? "Scanning airspace" : "No matching aircraft",
                        systemImage: "airplane",
                        description: search.isEmpty
                            ? Text("Move the map to another area for the next scan, or use the demo to test 3D motion.")
                            : Text("Try another search.")
                    )
                }

                ForEach(flights) { track in
                    Button {
                        store.select(track.id)
                        collapseSheet()
                    } label: {
                        flightRow(track)
                    }
                    .buttonStyle(.plain)
                    Divider()
                }

                Button(store.isDemo ? "Switch to live adsb.lol data" : "Try offline orientation demo",
                       systemImage: store.isDemo ? "antenna.radiowaves.left.and.right" : "play.circle") {
                    store.toggleDemo()
                    collapseSheet()
                }
                .padding(.vertical, 12)

                Text("Moving or zooming the map refreshes traffic once the map settles. Selecting a flight loads its recorded path back to departure when available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    private func flightRow(_ track: FlightTrack) -> some View {
        HStack(spacing: 13) {
            Image(systemName: "airplane")
                .foregroundStyle(TrackerTheme.accent)
                .frame(width: 36, height: 36)
                .background(TrackerTheme.accent.opacity(0.1), in: .rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(store.isDemo ? store.appearance(for: track.flight).displayName() : track.flight.callsign)
                    .font(.headline)
                Text("\(store.isDemo ? track.flight.callsign : track.flight.registration) · \(track.flight.aircraftType)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(Int(track.flight.altitudeMeters / 0.3048)) ft")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func flightSummary(count: Int) -> Text {
        guard !store.isDemo, let coverage = store.scanCoverage else { return Text("\(count) aircraft") }
        if coverage.isPartial {
            return Text("\(count) aircraft · \(coverage.radius) NM radius · Partial coverage")
        }
        return Text("\(count) aircraft · \(coverage.radius) NM radius")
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
        .background(TrackerTheme.ink)
        .preferredColorScheme(.dark)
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
