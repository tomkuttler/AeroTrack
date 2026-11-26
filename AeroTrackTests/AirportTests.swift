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

    @Test func airportSearchRanksExactCodesAndMatchesNamesAndCities() async throws {
        let catalog = try await AirportCatalog.loadBundled()
        let iataMatches = await catalog.search(" fra ")
        let icaoMatches = await catalog.search("eddf")
        let cityMatches = await catalog.search("Frankfurt am Main")
        let nameMatches = await catalog.search("Zurich airport")
        let smallAirportMatches = await catalog.search("4ny0")
        let blankMatches = await catalog.search("  ")

        #expect(iataMatches.first?.icao == "EDDF")
        #expect(icaoMatches.first?.iata == "FRA")
        #expect(cityMatches.contains { $0.iata == "FRA" })
        #expect(nameMatches.contains { $0.iata == "ZRH" })
        #expect(smallAirportMatches.first?.identifier == "4NY0")
        #expect(blankMatches.isEmpty)
    }

    @MainActor @Test func airportSearchMovesTheMapAboveTheInspector() throws {
        let catalog = try AirportCatalog.load()
        let airport = try #require(catalog.airport(icao: nil, iata: "JFK"))
        let store = TrackerStore()
        store.is3D = false
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.applyCameraCommand()

        store.focusAirportSearchResult(airport)
        view.applyCameraCommand()

        let point = view.map.convert(airport.coordinate, toPointTo: view)
        #expect(store.selectedAirport?.id == airport.id)
        #expect(view.bounds.contains(point))
        #expect(point.y < view.bounds.height - BottomSheet.expandedHeight)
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

    @Test func flightRoutesResolveReportedAirportCodesAndRequireAnArrivalAirportForTheLine() throws {
        let catalog = try AirportCatalog.load()
        let route = try #require(try flightRoute(catalog: catalog, payload: #"""
        {
          "departure": {"airport": {"icao": " eddf ", "iata": "HHN"}},
          "arrival": {"airport": {"iata": "JFK"}}
        }
        """#))
        #expect(route.origin?.iata == "FRA")
        #expect(route.destination?.icao == "KJFK")

        let departureOnly = try #require(try flightRoute(catalog: catalog, payload: #"""
        {
          "departure": {"airport": {"icao": "EDDF"}},
          "arrival": {"scheduledTime": {"utc": "2026-12-01 15:00Z"}}
        }
        """#))
        #expect(departureOnly.airports.map(\.iata) == ["FRA"])
        #expect(departureOnly.destination == nil)
        #expect(FlightMapRoute(flightID: "abc001", status: .noMatch, catalog: catalog) == nil)
    }

    @MainActor @Test func destinationLineClipsAnOffscreenAirportToTheViewport() throws {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let plane = CGPoint(x: 100, y: 200)
        let line = try #require(AircraftTrailView.DestinationLine(
            from: plane, to: CGPoint(x: 100_000, y: 200), clippedTo: bounds
        ))
        #expect(line.start == plane)
        #expect(abs(line.end.x - bounds.maxX) < 0.001)
        #expect(line.end.y == plane.y)
    }

    @MainActor @Test func destinationLineSharesTheTrailGroundPointIn3D() throws {
        let now = Date.now
        let flight = Flight(id: "abc001", callsign: "TEST", registration: "TEST", aircraftType: "A320",
                            position: .frankfurt, altitudeMeters: 1_500, geometricAltitude: true,
                            speedKnots: 250, track: 90, trueHeading: 90, roll: nil, trackRate: nil,
                            verticalRate: 0, trueAirspeed: nil, observedAt: now, onGround: false)
        let store = TrackerStore()
        store.tracks = [FlightTrack(flight: flight, correctionFrom: nil, receivedAt: now)]
        store.select(flight.id)
        store.followSelectedAircraft()

        let view = AircraftMapContainer(store: store, mapStyle: .hybrid)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.applyCameraCommand(at: now)
        view.updateTrail(store.selectedTrail, aircraftID: flight.id, fitRevision: store.trailFitRevision)
        let catalog = AirportCatalog(airports: [])
        let route = try #require(try flightRoute(catalog: catalog, payload: #"""
        {"arrival":{"airport":{"name":"Destination","location":{"lat":50.25,"lon":8.90}}}}
        """#))
        view.updateAirportCatalog(catalog, selectedRoute: route)
        view.renderFrame(at: now, timestamp: 100)

        let hud = try #require(view.subviews.compactMap { $0 as? AircraftHUDView }.first)
        let marker = try #require(hud.markers.first(where: { $0.id == flight.id }))
        let trailView = try #require(view.subviews.compactMap { $0 as? AircraftTrailView }.first)
        let line = try #require(trailView.destinationLine)
        let trailHead = try #require(trailView.liveTrail?.head)
        #expect(marker.isModel)
        #expect(hypot(marker.point.x - marker.ground.x, marker.point.y - marker.ground.y) > 1)
        #expect(line.start == trailHead.point)
        #expect(line.start == marker.ground)
    }

    @MainActor @Test func airportTapsOpenDetailsAndOverlappingAircraftWin() async throws {
        let airport = airport(id: 1, latitude: GeoPoint.frankfurt.latitude, longitude: GeoPoint.frankfurt.longitude, iata: "TST")
        let catalog = AirportCatalog(airports: [airport])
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
        view.updateAirportCatalog(catalog)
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

        let route = try #require(try flightRoute(catalog: catalog, payload: #"""
        {
          "departure": {"airport": {"iata": "TST"}},
          "arrival": {"airport": {"name": "Destination", "iata": "DST", "location": {"lat": 50.25, "lon": 8.90}}}
        }
        """#))
        #expect(route.destination?.longitude == 8.90)
        #expect(route.destination?.isFromCatalog == false)
        view.updateAirportCatalog(catalog, selectedRoute: route)
        view.renderFrame(at: now, timestamp: CACurrentMediaTime())
        let trailView = try #require(view.subviews.compactMap { $0 as? AircraftTrailView }.first)
        let line = try #require(trailView.destinationLine)
        #expect(hypot(line.start.x - point.x, line.start.y - point.y) < 1)

        var routeMarkers: [MKAnnotationView] = []
        for _ in 0..<60 {
            routeMarkers = view.map.annotations.compactMap { view.map.view(for: $0) }
            if routeMarkers.count == 2, routeMarkers.allSatisfy({ $0.displayPriority == .required }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(routeMarkers.count == 2)
        #expect(routeMarkers.allSatisfy { $0.displayPriority == .required && $0.clusteringIdentifier == nil })

        store.deselect()
        view.updateAirportCatalog(catalog)
        view.renderFrame(at: now, timestamp: CACurrentMediaTime())
        #expect(trailView.destinationLine == nil)
        #expect(view.map.annotations.count == 1)
    }

    private func airport(id: Int, latitude: Double = 0, longitude: Double, iata: String? = nil) -> Airport {
        Airport(id: id, identifier: "TEST\(id)", name: "Test Airport", latitude: latitude,
                longitude: longitude, size: .medium, iata: iata, icao: nil, municipality: nil,
                country: "DE", elevationFeet: nil, runways: nil)
    }

    private func flightRoute(catalog: AirportCatalog, payload: String) throws -> FlightMapRoute? {
        let status = try JSONDecoder().decode(AeroDataBoxFlight.self, from: Data(payload.utf8))
        return FlightMapRoute(flightID: "abc001", status: .details(status), catalog: catalog)
    }
}
