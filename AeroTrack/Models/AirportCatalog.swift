import Foundation
import MapKit

struct Airport: Decodable, Identifiable, Sendable {
    enum Size: Int, Decodable, Sendable {
        case large, medium, small

        static func visible(at cameraDistance: CLLocationDistance) -> Self {
            if cameraDistance <= 80_000 { return .small }
            if cameraDistance <= 450_000 { return .medium }
            return .large
        }
    }

    struct Runway: Decodable, Identifiable, Sendable {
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
}

final class AirportCatalog: Sendable {
    private struct Entry: Sendable {
        let airport: Airport
        let point: MKMapPoint
    }

    private static let cellsPerSide = 128
    private static let cellSize = MKMapRect.world.width / Double(cellsPerSide)
    private let largeAirports: [Entry]
    private let cells: [Int: [Entry]]

    init(airports: [Airport]) {
        let entries = airports.compactMap { airport -> Entry? in
            let point = MKMapPoint(airport.coordinate)
            guard point.x.isFinite, point.y.isFinite else { return nil }
            return Entry(airport: airport, point: point)
        }
        largeAirports = entries.filter { $0.airport.size == .large }
        cells = Dictionary(grouping: entries) { entry in
            Self.index(column: Self.cell(at: entry.point.x), row: Self.cell(at: entry.point.y))
        }
    }

    static func load(bundle: Bundle = .main) throws -> AirportCatalog {
        guard let url = bundle.url(forResource: "Airports", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let airports = try JSONDecoder().decode([Airport].self, from: Data(contentsOf: url))
        return AirportCatalog(airports: airports)
    }

    @concurrent static func loadBundled() async throws -> AirportCatalog { try load() }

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
}
