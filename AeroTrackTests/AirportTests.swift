import Foundation
import MapKit
import Testing
import UIKit
@testable import AeroTrack

struct AirportTests {
    @Test func bundledAirportsIncludeFrankfurtAndItsRunways() throws {
        let catalog = try AirportCatalog.load()
        let northwest = MKMapPoint(CLLocationCoordinate2D(latitude: 50.20, longitude: 8.35))
        let southeast = MKMapPoint(CLLocationCoordinate2D(latitude: 49.85, longitude: 8.85))
        let viewport = MKMapRect(x: northwest.x, y: northwest.y, width: southeast.x - northwest.x,
                                 height: southeast.y - northwest.y)
        let large = catalog.airports(in: viewport, upTo: .large)
        let frankfurt = try #require(large.first { $0.icao == "EDDF" })
        #expect(frankfurt.iata == "FRA")
        #expect(frankfurt.runways?.contains { ($0.lengthFeet ?? 0) > 10_000 } == true)
        #expect(!large.contains { $0.icao == "EDFE" })
        #expect(catalog.airports(in: viewport, upTo: .medium).contains { $0.icao == "EDFE" })
    }

    @Test func airportViewportCrossesTheAntimeridian() {
        let east = airport(id: 1, longitude: 179.5)
        let west = airport(id: 2, longitude: -179.5)
        let catalog = AirportCatalog(airports: [east, west])
        let world = MKMapRect.world
        let viewport = MKMapRect(x: world.maxX - 1_000_000, y: world.midY - 1_000_000,
                                 width: 2_000_000, height: 2_000_000)
        #expect(Set(catalog.airports(in: viewport, upTo: .medium).map(\.id)) == [east.id, west.id])
    }

    @MainActor @Test func airportTapsOpenDetailsAndOverlappingAircraftWin() async throws {
        let airport = airport(id: 1, latitude: GeoPoint.frankfurt.latitude, longitude: GeoPoint.frankfurt.longitude)
        let store = TrackerStore()
        store.is3D = false
        let view = AircraftMapContainer(store: store)
        let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: windowScene)
        let controller = UIViewController()
        controller.view = view
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        view.layoutIfNeeded()
        view.updateAirportCatalog(AirportCatalog(airports: [airport]))
        view.setActive(true)
        defer {
            view.setActive(false)
            window.isHidden = true
        }

        var marker: MKAnnotationView?
        for _ in 0..<60 {
            if let annotation = view.map.annotations.first,
               let annotationView = view.map.view(for: annotation), !annotationView.bounds.isEmpty {
                marker = annotationView
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let markerView = try #require(marker)
        let point = markerView.convert(CGPoint(x: markerView.bounds.midX, y: markerView.bounds.midY), to: view.map)

        view.handleMapTap(at: point)
        #expect(store.selectedAirport?.id == airport.id)

        let now = Date.now
        let position = GeoPoint(view.map.convert(point, toCoordinateFrom: view.map))
        let flight = Flight(id: "abc001", callsign: "TEST", registration: "TEST", aircraftType: "A320",
                            position: position, altitudeMeters: 0, geometricAltitude: false,
                            speedKnots: 0, track: 0, trueHeading: nil, roll: nil, trackRate: nil,
                            verticalRate: 0, trueAirspeed: nil, observedAt: now, onGround: true)
        store.tracks = [FlightTrack(flight: flight, correctionFrom: nil, receivedAt: now)]
        view.renderFrame(at: now, timestamp: CACurrentMediaTime())
        view.handleMapTap(at: point)
        #expect(store.selectedID == flight.id)
        #expect(store.selectedAirport == nil)
    }

    private func airport(id: Int, latitude: Double = 0, longitude: Double) -> Airport {
        Airport(id: id, identifier: "TEST\(id)", name: "Test Airport", latitude: latitude,
                longitude: longitude, size: .medium, iata: nil, icao: nil, municipality: nil,
                country: "DE", elevationFeet: nil, runways: nil)
    }
}
