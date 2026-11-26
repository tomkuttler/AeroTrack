import Foundation
import MapKit

struct Airport: Decodable, Equatable, Identifiable, Sendable {
    enum Size: Int, Decodable, Sendable {
        case large, medium, small

        static func visible(at cameraDistance: CLLocationDistance) -> Self {
            if cameraDistance <= 80_000 { return .small }
            if cameraDistance <= 450_000 { return .medium }
            return .large
        }
    }

    struct Runway: Decodable, Equatable, Identifiable, Sendable {
        let id: Int
        let ends: String
        let lengthFeet: Int?
        let surface: String?
    }

    let id: Int
    let identifier: String
    let name: String
    let latitude: Double
    let longitude: Double
    let size: Size
    let iata: String?
    let icao: String?
    let municipality: String?
    let country: String
    let elevationFeet: Int?
    let runways: [Runway]?

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    var displayCode: String { iata ?? icao ?? identifier }
    var displayLocation: String {
        let countryName = Locale.current.localizedString(forRegionCode: country) ?? country
        return [municipality, countryName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    // The catalog uses positive OurAirports IDs. Route-only airports use negative IDs.
    var isFromCatalog: Bool { id > 0 }
}

final class AirportCatalog: Sendable {
    private struct Entry: Sendable {
        let airport: Airport
        let point: MKMapPoint
    }

    private static let cellsPerSide = 128
    private static let cellSize = MKMapRect.world.width / Double(cellsPerSide)
    private let airports: [Airport]
    private let largeAirports: [Entry]
    private let cells: [Int: [Entry]]
    private let airportsByICAO: [String: Airport]
    private let airportsByIATA: [String: Airport]

    init(airports: [Airport]) {
        self.airports = airports
        let entries = airports.compactMap { airport -> Entry? in
            let point = MKMapPoint(airport.coordinate)
            guard point.x.isFinite, point.y.isFinite else { return nil }
            return Entry(airport: airport, point: point)
        }
        largeAirports = entries.filter { $0.airport.size == .large }
        cells = Dictionary(grouping: entries) { entry in
            Self.index(column: Self.cell(at: entry.point.x), row: Self.cell(at: entry.point.y))
        }
        airportsByICAO = Self.index(airports, by: \.icao)
        airportsByIATA = Self.index(airports, by: \.iata)
    }

    static func load(bundle: Bundle = .main) throws -> AirportCatalog {
        guard let url = bundle.url(forResource: "Airports", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let airports = try JSONDecoder().decode([Airport].self, from: Data(contentsOf: url))
        return AirportCatalog(airports: airports)
    }

    @concurrent static func loadBundled() async throws -> AirportCatalog { try load() }

    @concurrent func search(_ query: String) async -> [Airport] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }
        let code = terms.count == 1 ? terms[0].uppercased() : nil
        var matches: [(airport: Airport, exactCode: Bool)] = []

        for airport in airports {
            guard !Task.isCancelled else { return [] }
            let exactCode = code.map { airport.iata == $0 || airport.icao == $0 || airport.identifier == $0 } ?? false
            if exactCode || terms.allSatisfy({ term in
                airport.name.localizedStandardContains(term)
                    || airport.municipality?.localizedStandardContains(term) == true
                    || airport.identifier.localizedStandardContains(term)
                    || airport.iata?.localizedStandardContains(term) == true
                    || airport.icao?.localizedStandardContains(term) == true
            }) {
                matches.append((airport, exactCode))
            }
        }

        return matches.sorted { left, right in
            if left.exactCode != right.exactCode { return left.exactCode }
            if left.airport.size != right.airport.size { return left.airport.size.rawValue < right.airport.size.rawValue }
            let nameOrder = left.airport.name.localizedStandardCompare(right.airport.name)
            return nameOrder == .orderedSame ? left.airport.id < right.airport.id : nameOrder == .orderedAscending
        }.map(\.airport)
    }

    func airport(icao: String?, iata: String?) -> Airport? {
        let icao = Self.normalizedCode(icao)
        if let icao, let airport = airportsByICAO[icao] { return airport }
        guard let iata = Self.normalizedCode(iata), let airport = airportsByIATA[iata] else { return nil }
        if let icao, let catalogICAO = Self.normalizedCode(airport.icao), icao != catalogICAO { return nil }
        return airport
    }

    func airports(in viewport: MKMapRect, upTo size: Airport.Size) -> [Airport] {
        let world = MKMapRect.world
        guard viewport.minX.isFinite, viewport.minY.isFinite, viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > 0 else { return [] }
        let top = max(0, viewport.minY)
        let bottom = min(world.height, viewport.maxY)
        guard top < bottom else { return [] }

        // A viewport near the antimeridian can include both ends of the projected world.
        let remainder = viewport.minX.truncatingRemainder(dividingBy: world.width)
        let start = viewport.width >= world.width ? 0 : (remainder < 0 ? remainder + world.width : remainder)
        let width = min(viewport.width, world.width)
        let firstWidth = min(width, world.width - start)
        let height = bottom - top
        let first = MKMapRect(x: start, y: top, width: firstWidth, height: height)
        var result = airports(inWorldRect: first, upTo: size)
        if firstWidth < width {
            let second = MKMapRect(x: 0, y: top, width: width - firstWidth, height: height)
            result += airports(inWorldRect: second, upTo: size)
        }
        return result
    }

    private func airports(inWorldRect rect: MKMapRect, upTo size: Airport.Size) -> [Airport] {
        if size == .large {
            return largeAirports.compactMap { rect.contains($0.point) ? $0.airport : nil }
        }
        var result: [Airport] = []
        for row in Self.cell(at: rect.minY)...Self.cell(at: rect.maxY) {
            for column in Self.cell(at: rect.minX)...Self.cell(at: rect.maxX) {
                let entries = cells[Self.index(column: column, row: row)] ?? []
                for entry in entries where entry.airport.size.rawValue <= size.rawValue && rect.contains(entry.point) {
                    result.append(entry.airport)
                }
            }
        }
        return result
    }

    private static func cell(at offset: Double) -> Int {
        Int(min(Double(cellsPerSide - 1), max(0, offset / cellSize)))
    }

    private static func index(column: Int, row: Int) -> Int { row * cellsPerSide + column }

    private static func index(_ airports: [Airport], by code: KeyPath<Airport, String?>) -> [String: Airport] {
        let entries = airports.compactMap { airport in
            normalizedCode(airport[keyPath: code]).map { ($0, airport) }
        }
        return Dictionary(entries, uniquingKeysWith: { first, second in
            if first.size != second.size { return first.size.rawValue < second.size.rawValue ? first : second }
            return first.id < second.id ? first : second
        })
    }

    fileprivate static func normalizedCode(_ code: String?) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !code.isEmpty else { return nil }
        return code
    }
}

struct FlightMapRoute: Equatable, Sendable {
    let flightID: String
    let origin: Airport?
    let destination: Airport?

    init?(flightID: String, status: FlightStatusResult?, catalog: AirportCatalog?) {
        guard case .details(let flight) = status else { return nil }
        self.flightID = flightID
        origin = Self.airport(from: flight.departure?.airport, catalog: catalog, fallbackID: -1)
        destination = Self.airport(from: flight.arrival?.airport, catalog: catalog, fallbackID: -2)
        guard origin != nil || destination != nil else { return nil }
    }

    var airports: [Airport] { [origin, destination].compactMap { $0 } }

    private static func airport(from reported: AeroDataBoxFlight.Airport?, catalog: AirportCatalog?,
                                fallbackID: Airport.ID) -> Airport? {
        guard let reported else { return nil }
        if let airport = catalog?.airport(icao: reported.icao, iata: reported.iata) { return airport }
        guard let latitude = reported.location?.lat, let longitude = reported.location?.lon,
              CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: latitude, longitude: longitude)) else { return nil }
        let iata = AirportCatalog.normalizedCode(reported.iata)
        let icao = AirportCatalog.normalizedCode(reported.icao)
        let code = iata ?? icao
        return Airport(id: fallbackID, identifier: code ?? "", name: reported.name ?? code ?? "Airport",
                       latitude: latitude, longitude: longitude, size: .small, iata: iata, icao: icao,
                       municipality: reported.municipalityName, country: reported.countryCode ?? "",
                       elevationFeet: nil, runways: nil)
    }
}
