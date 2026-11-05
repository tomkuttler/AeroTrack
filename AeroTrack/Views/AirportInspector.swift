import SwiftUI

struct AirportInspector: View {
    let airport: Airport
    let close: () -> Void

    private var location: String {
        let country = Locale.current.localizedString(forRegionCode: airport.country) ?? airport.country
        return [airport.municipality, country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(spacing: 6) {
                        if let iata = airport.iata { LabeledContent("IATA", value: iata) }
                        if let icao = airport.icao { LabeledContent("ICAO", value: icao) }
                        if airport.iata == nil, airport.icao == nil, !airport.identifier.isEmpty {
                            LabeledContent("Identifier", value: airport.identifier)
                        }
                        if let elevation = airport.elevationFeet {
                            LabeledContent("Elevation") { Text("\(elevation, format: .number) ft") }
                        }
                    }
                    .font(.subheadline)
                    Divider()
                    runways
                    Divider()
                    Link(airport.isFromCatalog ? "Airport data by OurAirports" : "Airport data by AeroDataBox",
                         destination: URL(string: airport.isFromCatalog ? "https://ourairports.com/data/" : "https://aerodatabox.com")!)
                        .font(.caption)
                }
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 44)
            }
            .navigationTitle(airport.name)
            .navigationSubtitle(location)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close airport details", systemImage: "xmark", action: close)
                        .labelStyle(.iconOnly)
                        .tint(.primary)
                }
            }
        }
    }

    private var runways: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Runways").font(.headline)
            if let runways = airport.runways, !runways.isEmpty {
                ForEach(runways) { runway in
                    LabeledContent {
                        Text(runwayDetails(runway)).multilineTextAlignment(.trailing)
                    } label: {
                        Text(runway.ends.isEmpty ? "Runway" : runway.ends)
                    }
                    .font(.subheadline)
                }
            } else {
                Text("Runway data unavailable").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func runwayDetails(_ runway: Airport.Runway) -> String {
        let length = runway.lengthFeet.map { "\($0.formatted(.number)) ft" }
        let details = [length, runway.surface].compactMap { $0 }.joined(separator: " · ")
        return details.isEmpty ? "Unavailable" : details
    }
}
