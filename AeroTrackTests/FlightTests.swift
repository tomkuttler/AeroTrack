import Testing
import Foundation
import simd
import MapKit
import SceneKit
import Metal
import ImageIO
@testable import AeroTrack

struct FlightTests {
    @Test func worldwideSearchChoosesTheLiveLookupRoutes() {
        #expect(LiveFlightQuery(" dlh 123 ")?.lookupPaths == ["callsign/DLH123", "registration/DLH123"])
        #expect(LiveFlightQuery("d-aiqr")?.lookupPaths == ["registration/D-AIQR"])
        #expect(LiveFlightQuery("4CA87C")?.lookupPaths.first == "hex/4ca87c")
        #expect(LiveFlightQuery("DLH/123") == nil)
    }

    @Test func decodingSparseAndGroundTelemetry() throws {
        let json = #"""
        {"now": 1794250000000, "ac": [
          {"hex":"abc001","flight":" DLH123 ","lat":50,"lon":8,"alt_baro":12000,"alt_geom":12500,"gs":250,"true_heading":359,"roll":-12.5,"seen_pos":3,"squawk":"0123","emergency":"minfuel"},
          {"hex":"abc002","lat":50,"lon":8,"alt_baro":"ground","gs":0,"seen_pos":0,"emergency":"none"},
          {"hex":"abc003","lat":50,"lon":8,"alt_baro":12000,"seen_pos":70},
          {"hex":"abc004","lat":95,"lon":8,"alt_baro":12000,"seen_pos":0},
          {"hex":"abc005","lat":50,"lon":8,"alt_baro":"10000","gs":"bad","roll":"invalid","seen_pos":0,"squawk":"8888"}
        ]}
        """#
        let response = try JSONDecoder().decode(ADSBResponse.self, from: Data(json.utf8))
        let flights = response.flights()
        #expect(flights.count == 3)
        #expect(flights[0].callsign == "DLH123")
        #expect(abs(flights[0].altitudeMeters - 3810) < 0.001)
        #expect(flights[0].geometricAltitude)
        #expect(flights[0].roll == -12.5)
        #expect(flights[0].squawk == "0123")
        #expect(flights[0].emergencyStatus == .minfuel)
        #expect(flights[0].observedAt == response.timestamp.addingTimeInterval(-3))
        #expect(flights[1].onGround && flights[1].altitudeMeters == 0)
        #expect(flights[1].squawk == nil)
        #expect(flights[1].emergencyStatus == EmergencyStatus.none)
        #expect(flights[2].speedKnots == 0 && flights[2].roll == nil)
        #expect(flights[2].squawk == nil)
        #expect(flights[2].emergencyStatus == nil)
        #expect(!flights[2].hasTrack && !flights[2].hasVerticalRate)
        #expect(response.timestamp.timeIntervalSince1970 == 1794250000)
    }

    @Test func recentTraceCombinesWithLivePositionsWithoutBridgingGaps() throws {
        let json = #"""
        {"icao":"abc001", "timestamp":1000, "trace":[
          [0,49,8,10000,250,30,0],
          [10,49.1,8,1000,100,30,0],
          [20,49.2,8,"ground",null,null,2],
          [30,49.3,8,1000,100,30,0],
          [35,95,8,null,null,null,0],
          [40,49.4,8,null,150,30,1],
          [50,49.5,8,3000,180,30,0,null,null,"adsb_icao",3500],
          [200,49.6,8,12000,250,30,0],
          [240,49.7,8,"ground",null,null,2]
        ]}
        """#
        let trace = try JSONDecoder().decode(ADSBTrace.self, from: Data(json.utf8))
        let observedAt = Date(timeIntervalSince1970: 1210)
        var trail = trace.trail(through: observedAt)
        trail.append(FlightTrail.Point(position: GeoPoint(latitude: 49.65, longitude: 8),
                                       observedAt: observedAt))
        trail.append(FlightTrail.Point(position: GeoPoint(latitude: 49.68, longitude: 8),
                                       observedAt: observedAt))

        #expect(trace.icao == "abc001")
        #expect(trail.points.first?.observedAt == Date(timeIntervalSince1970: 1020))
        #expect(trail.points[0].altitudeMeters == 0)
        #expect(trail.points[1].altitudeMeters == 1_000 * 0.3048)
        #expect(trail.points[2].altitudeMeters == nil)
        #expect(trail.points[3].altitudeMeters == 3_500 * 0.3048)
        #expect(trail.segments.map { $0.map(\.position.latitude) } == [[49.2, 49.3], [49.4, 49.5], [49.6, 49.65]])
        #expect(trace.trail(through: Date(timeIntervalSince1970: 999)).points.isEmpty)
    }

    @Test func fullTraceRetainsRecordedDepartureAcrossUTCDateBoundaryAndAddsRecentTail() throws {
        let fullJSON = #"""
        {"icao":"abc001","timestamp":86370,"trace":[
          [0,48,8,10000,200,30,0],
          [10,50,8,"ground",10,30,2],
          [20,50.01,8,"ground",20,30,0],
          [40,50.1,8,4000,200,30,0],
          [60,50.2,8,8000,250,30,0]
        ]}
        """#
        let recentJSON = #"""
        {"icao":"abc001","timestamp":86420,"trace":[
          [10.004,50.2,8,8000,250,30,0],
          [20,50.3,8,10000,250,30,0],
          [40,50.4,8,12000,250,30,2]
        ]}
        """#
        let decoder = JSONDecoder()
        let full = try decoder.decode(ADSBTrace.self, from: Data(fullJSON.utf8))
        let recent = try decoder.decode(ADSBTrace.self, from: Data(recentJSON.utf8))
        let trail = full.trail(through: Date(timeIntervalSince1970: 86450), continuingWith: recent)

        #expect(full.latestObservation == Date(timeIntervalSince1970: 86430))
        #expect(trail.points.map(\.position.latitude) == [50, 50.01, 50.1, 50.2, 50.3])
        #expect(trail.points.first?.observedAt == Date(timeIntervalSince1970: 86380))
        #expect(trail.points.first?.altitudeMeters == 0)
        #expect(trail.segments.count == 1)
    }

    @Test func fullTraceUsesMostRecentDepartureWhenLegMarkerIsMissing() throws {
        let json = #"""
        {"icao":"abc001","timestamp":1000,"trace":[
          [0,48,8,10000,200,30,0],
          [10,50,8,"ground",10,30,0],
          [240,50.01,8,"ground",20,30,0],
          [250,50.02,8,"ground",30,30,0],
          [260,50.1,8,4000,200,30,0],
          [270,50.2,8,8000,250,30,0]
        ]}
        """#
        let trace = try JSONDecoder().decode(ADSBTrace.self, from: Data(json.utf8))
        let trail = trace.trail(through: Date(timeIntervalSince1970: 1270))
        #expect(trail.points.map(\.position.latitude) == [50.01, 50.02, 50.1, 50.2])
    }

    @Test func trailEasesNewFixAndKeepsCoverageGapsOpen() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let start = GeoPoint(latitude: 50, longitude: 179.75)
        let finish = GeoPoint(latitude: 52, longitude: -179.75)
        var trail = FlightTrail()
        trail.append(.init(position: start, observedAt: now.addingTimeInterval(-5), altitudeMeters: 1_000))
        trail.append(.init(position: finish, observedAt: now, altitudeMeters: 3_000,
                           transition: .init(startedAt: now, duration: 4)))

        #expect(trail.tip(at: now)?.lastFix.position == start)
        let midpoint = try #require(trail.tip(at: now.addingTimeInterval(2))?.lastFix)
        #expect(midpoint.position == GeoPoint(latitude: 51, longitude: -180))
        #expect(midpoint.altitudeMeters == 2_000)
        #expect(trail.tip(at: now.addingTimeInterval(4))?.lastFix.position == finish)

        let later = now.addingTimeInterval(121)
        trail.append(.init(position: start, observedAt: later, altitudeMeters: 1_000,
                           transition: .init(startedAt: later, duration: 4)))
        #expect(trail.tip(at: later.addingTimeInterval(2)) == nil)
        let tip = try #require(trail.tip(at: later.addingTimeInterval(4)))
        #expect(tip.start == nil)
        #expect(tip.lastFix.position == start)
    }

    @MainActor @Test func flightTrailDrawsAContinuousThinnerStrokeAtWideZoom() throws {
        let view = AircraftTrailView(frame: CGRect(x: 0, y: 0, width: 96, height: 24))
        let colors = TrailAltitudePalette.stops.map(\.color)
        let join = AircraftTrailView.Vertex(point: CGPoint(x: 32, y: 12), color: colors[2])
        view.history = [[.init(point: CGPoint(x: 8, y: 12), color: colors[0]), join]]
        view.liveTrail = .init(start: join,
                               lastFix: .init(point: CGPoint(x: 56, y: 12), color: colors[4]),
                               head: .init(point: CGPoint(x: 88, y: 12), color: colors[4]))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: view.bounds.size, format: format)
        func renderStroke(cameraDistance: Double) throws -> (center: [UInt8], width: Int) {
            view.lineWidth = AircraftTrailView.lineWidth(cameraDistance: cameraDistance)
            let image = try #require(renderer.image { _ in view.draw(view.bounds) }.cgImage)
            let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
                                                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                                space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            func alpha(x: Int, y: Int) -> UInt8 { pixels[y * context.bytesPerRow + x * 4 + 3] }
            let center = (18..<174).map { alpha(x: $0, y: image.height / 2) }
            let width = (0..<image.height).count { alpha(x: 96, y: $0) > 127 }
            return (center, width)
        }

        let near = try renderStroke(cameraDistance: 15_000)
        let wide = try renderStroke(cameraDistance: 300_000)
        #expect(near.center.allSatisfy { $0 > 127 })
        #expect(wide.center.allSatisfy { $0 > 127 })
        #expect(wide.width < near.width)
        #expect(wide.width >= 2)
    }

    @Test func budgetCountsScanAttemptsAndRestoresTheLastScan() {
        let start = ContinuousClock.now
        var budget = RequestBudget()
        #expect(budget.remaining(at: start) == .zero)
        budget.recordRequest(at: start, isScan: true)
        #expect(budget.remaining(at: start + .milliseconds(59_999)) == .milliseconds(1))

        let restored = RequestBudget(lastScan: budget.lastScan)
        #expect(restored.remaining(at: start + .seconds(30)) == .seconds(30))
        #expect(restored.remaining(at: start + .seconds(60)) == .zero)
    }

    @Test func settledMapScansRespectTheSharedMinimumAndRestartPolling() {
        let start = ContinuousClock.now
        let settledAt = start + .seconds(3)
        var budget = RequestBudget(lastScan: start)

        #expect(budget.remaining(at: start + .seconds(2), interval: 5, scan: .mapSettled) == .seconds(1))
        #expect(budget.remaining(at: settledAt, interval: 5) == .seconds(2))
        #expect(budget.remaining(at: settledAt, interval: 5, scan: .mapSettled) == .zero)
        budget.recordRequest(at: settledAt, isScan: true)
        #expect(budget.remaining(at: settledAt, scan: nil) == .seconds(3))
        #expect(budget.remaining(at: start + .seconds(5), interval: 5) == .seconds(3))
        #expect(budget.remaining(at: settledAt + .seconds(5), interval: 5) == .zero)
    }

    @Test func searchesAndTracesShareTheSpacingAndServerCooldown() {
        let start = ContinuousClock.now
        let lookup = start + .seconds(3)
        var budget = RequestBudget(lastScan: start, retryAfter: start + .seconds(120))
        #expect(budget.remaining(at: lookup, scan: nil) == .seconds(117))
        #expect(budget.remaining(at: lookup, scan: .mapSettled) == .seconds(117))
        #expect(budget.remaining(at: lookup) == .seconds(117))

        budget.retryAfter = nil
        budget.recordRequest(at: lookup, isScan: false)
        #expect(budget.remaining(at: lookup, scan: nil) == .seconds(3))
        #expect(budget.remaining(at: lookup, interval: 5, scan: .mapSettled) == .seconds(3))
        #expect(budget.remaining(at: start + .seconds(5), interval: 5) == .seconds(1))
        #expect(budget.remaining(at: start + .seconds(6), interval: 5) == .zero)
    }

    @Test func adsbRetryAfterAcceptsSecondsAndHTTPDates() {
        let receivedAt = Date(timeIntervalSince1970: 0)
        #expect(ADSBService.retryDelay(for: " 3600 ", receivedAt: receivedAt) == 3600)
        #expect(ADSBService.retryDelay(for: "Thu, 01 Jan 1970 01:00:00 GMT", receivedAt: receivedAt) == 3600)
        #expect(ADSBService.retryDelay(for: nil, receivedAt: receivedAt) == 60)
        #expect(ADSBService.retryDelay(for: "invalid", receivedAt: receivedAt) == 60)
        #expect(ADSBService.retryDelay(for: "0", receivedAt: receivedAt) == 3)
    }

    @Test func scanPulseSurvivesFastCompletionAndNearbyScans() {
        let start = ContinuousClock.now
        let first = UUID()
        let second = UUID()
        var activity = ScanActivity()
        #expect(activity.pulseStartedAt == nil)

        activity.start(first, at: start)
        activity.finish(second)
        #expect(activity.isFetching)
        activity.finish(first)
        #expect(!activity.isFetching)
        #expect(activity.pulseStartedAt == start)

        activity.start(second, at: start + .milliseconds(300))
        #expect(activity.isFetching)
        #expect(activity.pulseStartedAt == start)
        activity.finish(second)

        let nextPulse = start + .seconds(ScanActivity.pulseDuration)
        activity.start(UUID(), at: nextPulse)
        #expect(activity.pulseStartedAt == nextPulse)
    }

    @Test func mapRefreshCoalescesMovementAndDiscardsSupersededAttempts() {
        var refresh = MapScanRefresh()
        refresh.moved()
        let firstRevision = refresh.revision
        refresh.moved()
        #expect(refresh.revision == firstRevision)
        #expect(refresh.trigger(regularScanIsDue: true) == nil)

        refresh.settled()
        #expect(refresh.trigger(regularScanIsDue: false) == .mapSettled)
        refresh.moved()
        refresh.settled()
        refresh.attempted(revision: firstRevision)
        #expect(refresh.trigger(regularScanIsDue: true) == .mapSettled)

        refresh.attempted(revision: refresh.revision)
        refresh.settled()
        #expect(refresh.trigger(regularScanIsDue: false) == nil)
        #expect(refresh.trigger(regularScanIsDue: true) == .scheduled)
    }

    @Test func scanRadiusBuffersTheFarthestCornerAndReportsPartialCoverage() {
        let center = GeoPoint.frankfurt
        func corner(_ nauticalMiles: Double) -> GeoPoint {
            center.destination(meters: nauticalMiles * 1_852, bearing: 45)
        }
        #expect(ScanArea(center: center, corners: [corner(2)]).coverage.radius == 10)
        #expect(ScanArea(center: center, corners: [corner(40), corner(70)]).coverage.radius == 81)

        let bufferedAtLimit = ScanArea(center: center, corners: [corner(240)])
        #expect(bufferedAtLimit.coverage.radius == 250)
        #expect(!bufferedAtLimit.coverage.isPartial)
        let widerThanLimit = ScanArea(center: center, corners: [corner(260)])
        #expect(widerThanLimit.coverage.radius == 250)
        #expect(widerThanLimit.coverage.isPartial)
        #expect(ScanArea(center: center, corners: [center], spansWorld: true).coverage.isPartial)
    }

    @Test func scanCanPrioritizeAnAircraftOutsideTheCameraTarget() {
        let center = GeoPoint.frankfurt
        let aircraft = center.destination(meters: 300 * 1_852, bearing: 90)
        let earlierFix = aircraft.destination(meters: 6 * 1_852, bearing: 270)
        let scan = ScanArea(center: center, corners: [center], keeping: [aircraft, earlierFix])
        #expect(scan.center == aircraft)
        #expect(scan.contains(aircraft) && scan.contains(earlierFix))
        #expect(scan.coverage.isPartial)
    }

    @Test func scanRadiusUsesShortDistancesAcrossTheAntimeridian() {
        let center = GeoPoint(latitude: 0, longitude: 179.9)
        let corner = GeoPoint(latitude: 0, longitude: -179.6)
        let scan = ScanArea(center: center, corners: [corner])
        #expect(scan.coverage.radius == 35)
        #expect(!scan.coverage.isPartial)
    }

    @Test func changingPollingIntervalReusesTheLastRequestTimestamp() {
        let start = ContinuousClock.now
        let nextScan = start + .seconds(5)
        var budget = RequestBudget(lastScan: start)
        #expect(budget.remaining(at: start + .seconds(3), interval: 5) == .seconds(2))
        #expect(budget.remaining(at: start + .seconds(3), interval: 60) == .seconds(57))
        #expect(budget.remaining(at: nextScan, interval: 5) == .zero)
        budget.recordRequest(at: nextScan, isScan: true)
        #expect(budget.remaining(at: nextScan, interval: 2) == .seconds(3))
        #expect(budget.remaining(at: nextScan + .milliseconds(59_999), interval: 60) == .milliseconds(1))
        #expect(budget.remaining(at: nextScan + .seconds(60), interval: 60) == .zero)
    }

    @Test func pollingIntervalRejectsInvalidSavedValues() {
        #expect(PollingInterval.clamped(0) == 3)
        #expect(PollingInterval.clamped(2) == 3)
        #expect(PollingInterval.clamped(600) == 60)
        #expect(PollingInterval.clamped(.nan) == 5)
        #expect(PollingInterval.clamped(.infinity) == 5)
    }

    @Test func correctionsFinishBeforeTheNextScheduledObservation() {
        let epoch = Date(timeIntervalSince1970: 1000)
        let flight = example(at: epoch)
        let old = FlightPose(position: GeoPoint(latitude: 50.01, longitude: 8.01), altitude: 900,
                             heading: 50, pitch: 0, roll: 0, track: 90)
        for interval in [3.0, 5, 10, 60] {
            let duration = PollingInterval.correctionDuration(for: interval)
            let corrected = FlightTrack(flight: flight, correctionFrom: old, receivedAt: epoch, correctionDuration: duration)
            let raw = FlightTrack(flight: flight, receivedAt: epoch)
            #expect(duration < interval)
            #expect(abs(corrected.pose(at: epoch).position.latitude - old.position.latitude) < 1e-9)
            #expect(abs(corrected.pose(at: epoch).position.longitude - old.position.longitude) < 1e-9)
            let date = epoch.addingTimeInterval(duration)
            let actual = corrected.pose(at: date)
            let target = raw.pose(at: date)
            #expect(abs(actual.position.latitude - target.position.latitude) < 1e-9)
            #expect(abs(actual.position.longitude - target.position.longitude) < 1e-9)
            #expect(abs(actual.altitude - target.altitude) < 1e-9)
            #expect(abs(actual.heading - target.heading) < 1e-9)
        }
    }

    @Test func predictionMovesContinuouslyAndFreezesWhenStale() {
        let epoch = Date(timeIntervalSince1970: 1000)
        let flight = example(at: epoch)
        let track = FlightTrack(flight: flight, receivedAt: epoch)
        let a = track.pose(at: epoch.addingTimeInterval(30))
        let b = track.pose(at: epoch.addingTimeInterval(30.016))
        #expect(a.position.longitude > flight.position.longitude)
        #expect(b.position.longitude > a.position.longitude)
        #expect(abs(a.altitude - (flight.altitudeMeters + 152.4)) < 0.001)
        #expect(track.pose(at: epoch.addingTimeInterval(90)).position == track.pose(at: epoch.addingTimeInterval(300)).position)
    }

    @Test func correctionStartsAtPreviousPoseAndWrapsHeading() {
        let epoch = Date(timeIntervalSince1970: 1000)
        var flight = example(at: epoch)
        flight.trueHeading = 1
        let old = FlightPose(position: GeoPoint(latitude: 50, longitude: 8), altitude: 900, heading: 359, pitch: 0, roll: 0, track: 90)
        let track = FlightTrack(flight: flight, correctionFrom: old, receivedAt: epoch)
        let start = track.pose(at: epoch)
        let middle = track.pose(at: epoch.addingTimeInterval(4))
        #expect(start.position == old.position)
        #expect(start.altitude == old.altitude)
        #expect(start.heading == 359)
        #expect(middle.heading < 2 || middle.heading > 358)
        #expect(track.pose(at: epoch.addingTimeInterval(8)).heading == 1)
    }

    @Test func positiveBankAndClimbUseConsistentAxes() {
        let yaw = simd_quatf(angle: -.pi / 2, axis: SIMD3(0, 1, 0))
        let pitch = simd_quatf(angle: .pi / 12, axis: SIMD3(1, 0, 0))
        let roll = simd_quatf(angle: -.pi / 6, axis: SIMD3(0, 0, 1))
        #expect(yaw.act(SIMD3(0, 0, -1)).x > 0.99) // heading east
        #expect(pitch.act(SIMD3(0, 0, -1)).y > 0) // nose up
        #expect(roll.act(SIMD3(1, 0, 0)).y < 0) // right wing down
    }

    @Test func reportedBankIsNotArtificiallyFlattened() {
        var flight = example(at: .now)
        flight.roll = 95
        #expect(flight.rollEstimate == 95)
        flight.roll = -95
        #expect(flight.rollEstimate == -95)
    }

    @Test func turnPredictionIsBounded() {
        let epoch = Date(timeIntervalSince1970: 1000)
        var flight = example(at: epoch)
        flight.trackRate = 1
        let track = FlightTrack(flight: flight, receivedAt: epoch)
        #expect(track.pose(at: epoch.addingTimeInterval(10)).track == 100)
        #expect(track.pose(at: epoch.addingTimeInterval(60)).track == 105)
    }

    private func example(at date: Date) -> Flight {
        Flight(id: "test", callsign: "TEST", registration: "TEST", aircraftType: "A320",
               position: GeoPoint(latitude: 50, longitude: 8), altitudeMeters: 1000,
               geometricAltitude: true, speedKnots: 250, track: 90, verticalRate: 1000,
               observedAt: date, onGround: false)
    }
}

struct ProjectionTests {
    @Test func groundAndAltitudeMatchPerspectiveAtEveryHeading() throws {
        for heading in [0.0, 45, 90, 180, 270] {
            for pitch in [0.0, 20, 58, 75] {
                let size = SIMD2<Double>(390, 844)
                let focal = 920.0
                let distance = 12_000.0
                let sample = 1000.0
                func expected(_ x: Double, _ north: Double, _ altitude: Double) -> SIMD2<Double> {
                    let h = heading.radians
                    let p = pitch.radians
                    let right = x * cos(h) - north * sin(h)
                    let along = x * sin(h) + north * cos(h)
                    let depth = distance + along * sin(p) - altitude * cos(p)
                    return SIMD2(size.x / 2 + focal * right / depth,
                                 size.y / 2 - focal * (along * cos(p) + altitude * sin(p)) / depth)
                }
                let corners = [expected(-sample, -sample, 0), expected(sample, -sample, 0), expected(sample, sample, 0), expected(-sample, sample, 0)]
                let projection = try #require(MapProjection(screenPoints: corners, sampleMeters: sample,
                                                            width: size.x, height: size.y, heading: heading, pitch: pitch, cameraDistance: distance))
                for altitude in [0.0, 1500, 5000] {
                    let actual = projection.project(east: 450, north: -300, altitude: altitude)
                    let target = expected(450, -300, altitude)
                    #expect(abs(actual.x - target.x) < 0.001)
                    #expect(abs(actual.y - target.y) < 0.001)
                    let position = try #require(projection.horizontalPosition(at: target, altitude: altitude))
                    #expect(abs(position.x - 450) < 0.001)
                    #expect(abs(position.y + 300) < 0.001)
                    let clip = projection.matrix * SIMD4<Float>(450, Float(altitude), 300, 1)
                    #expect(abs(Double((clip.x / clip.w + 1) / 2) * size.x - target.x) < 0.01)
                    #expect(abs(Double((1 - clip.y / clip.w) / 2) * size.y - target.y) < 0.01)
                }
            }
        }
    }
}

struct MapLifecycleTests {
    @MainActor @Test(arguments: AircraftMapStyle.allCases)
    func userHeadingIndicatorRotatesWithTheMap(mapStyle: AircraftMapStyle) {
        let view = AircraftMapContainer(store: TrackerStore(previewDemo: true), mapStyle: mapStyle)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        let indicator = UserHeadingIndicator()
        let location = GeoPoint.frankfurt

        for pitch in [CGFloat(0), 30] {
            for cameraHeading in [0.0, 90, 180, 270] {
                view.map.setCamera(MKMapCamera(lookingAtCenter: location.coordinate, fromDistance: 8_000,
                                              pitch: pitch, heading: cameraHeading), animated: false)
                indicator.show(at: location, heading: 90, on: view.map)
                let expected = (90 - cameraHeading).radians
                #expect(!indicator.isHidden)
                #expect(indicator.center == view.map.convert(location.coordinate, toPointTo: view.map))
                #expect(abs(Double(indicator.transform.a) - cos(expected)) < 0.01)
                #expect(abs(Double(indicator.transform.b) - sin(expected)) < 0.01)
            }
        }
    }

    @Test func savedSatellitePreferenceOpensInHybrid() {
        let mapStyle = AircraftMapStyle(rawValue: "satellite")
        #expect(mapStyle == .hybrid)
        #expect(mapStyle?.rawValue == "hybrid")
    }

    @MainActor @Test func fitPathUsesTheMapAboveTheInspector() async throws {
        let store = TrackerStore()
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        view.layoutIfNeeded()
        view.applyCameraCommand()

        let now = Date.now
        let rome = GeoPoint(latitude: 41.8, longitude: 12.24)
        let munich = GeoPoint(latitude: 48.35, longitude: 11.79)
        var trail = FlightTrail()
        trail.append(.init(position: rome, observedAt: now.addingTimeInterval(-60)))
        trail.append(.init(position: munich, observedAt: now))
        store.fitSelectedTrail()
        view.updateTrail(trail, aircraftID: "abc001", fitRevision: store.trailFitRevision)
        view.applyCameraCommand()
        try await Task.sleep(for: .milliseconds(800))

        let departure = view.map.convert(rome.coordinate, toPointTo: view.map)
        let arrival = view.map.convert(munich.coordinate, toPointTo: view.map)
        let inspectorTop = view.bounds.maxY - FlightInspector.summaryHeight(for: .large)
        #expect(view.map.camera.pitch == 0)
        #expect(arrival.y > 50)
        #expect(departure.y < inspectorTop)
        #expect(departure.y - arrival.y > inspectorTop * 0.7)
    }

    @MainActor @Test func aircraftIconsShrinkAtRegionalAndContinentalZoom() {
        let close = AircraftHUDView.planeIconSize(cameraDistance: TrackerStore.modelThreshold)
        let local = AircraftHUDView.planeIconSize(cameraDistance: 180_000)
        let regional = AircraftHUDView.planeIconSize(cameraDistance: 700_000)
        let continental = AircraftHUDView.planeIconSize(cameraDistance: 3_000_000)
        #expect(close == 26)
        #expect(close > local && local > regional && regional > continental)
        #expect((14...16).contains(regional))
        #expect(continental == 11)
    }

    @MainActor @Test(arguments: [false, true])
    func aircraftIconsDrawTheirFillAndOutlineAtMinimumSize(isDark: Bool) throws {
        let hud = AircraftHUDView(frame: CGRect(x: 0, y: 0, width: 48, height: 24))
        let window = UIWindow(frame: hud.bounds)
        defer { withExtendedLifetime(window) {} }
        let appearance: UIUserInterfaceStyle = isDark ? .dark : .light
        hud.overrideUserInterfaceStyle = appearance
        window.addSubview(hud)
        hud.updateTraitsIfNeeded()
        try #require(hud.traitCollection.userInterfaceStyle == appearance)
        hud.cameraDistance = 3_000_000
        let icons: [AircraftMapIcon] = [.widebody, .generic]
        hud.markers = icons.enumerated().map { index, icon in
            let point = CGPoint(x: 12 + index * 24, y: 12)
            return .init(id: "\(index)", point: point, ground: point, heading: 25, label: "",
                         selected: false, isModel: false, icon: icon, showLabel: false, labelOffset: 0)
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 4
        let renderer = UIGraphicsImageRenderer(size: hud.bounds.size, format: format)
        let image = try #require(renderer.image { _ in hud.draw(hud.bounds) }.cgImage)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
                                             bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                             space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let fill = isDark ? [184, 198, 255] : [39, 55, 120]
        let outline = isDark ? [20, 29, 54] : [245, 247, 255]
        for half in 0..<2 {
            let halfWidth = image.width / 2
            let offsets = (0..<image.height).flatMap { row in
                (half * halfWidth..<(half + 1) * halfWidth).map { row * context.bytesPerRow + $0 * 4 }
            }
            for color in [fill, outline] {
                #expect(offsets.contains { offset in
                    let alpha = Int(bytes[offset + 3])
                    return alpha > 127 && color.indices.allSatisfy {
                        abs(Int(bytes[offset + $0]) * 255 / alpha - color[$0]) < 10
                    }
                })
            }
        }
    }

    @MainActor @Test(arguments: AircraftMapStyle.allCases)
    func overviewMarkersUseAircraftTypeOnBothMapStyles(mapStyle: AircraftMapStyle) throws {
        let store = TrackerStore()
        store.is3D = false
        let view = AircraftMapContainer(store: store, mapStyle: mapStyle)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.applyCameraCommand()
        let hud = try #require(view.subviews.compactMap { $0 as? AircraftHUDView }.first)
        let fixtures: [(String, AircraftMapIcon)] = [
            (" b77l\n", .widebody), ("B788", .widebody), ("CRJ9", .narrowbody), ("B738", .narrowbody),
            ("B39M", .narrowbody),
            ("C172", .lightPropeller), ("PC12", .lightPropeller), ("GLF6", .businessJet),
            ("AT76", .turboprop), ("EC35", .helicopter), ("", .generic), ("ZZZZ", .generic),
            ("MD90", .narrowbody), ("EXPL", .helicopter)
        ]
        let now = Date.now
        store.tracks = fixtures.enumerated().map { index, fixture in
            let flight = Flight(id: "\(index)", callsign: "TEST", registration: "TEST", aircraftType: fixture.0,
                                position: .frankfurt, altitudeMeters: 3_000, geometricAltitude: true,
                                speedKnots: 120, track: 0, trueHeading: 0, roll: nil, trackRate: nil,
                                verticalRate: 0, trueAirspeed: nil, observedAt: now, onGround: false)
            return FlightTrack(flight: flight, correctionFrom: nil, receivedAt: now)
        }
        view.map.setCamera(MKMapCamera(lookingAtCenter: GeoPoint.frankfurt.coordinate, fromDistance: 700_000,
                                      pitch: 0, heading: 25), animated: false)
        view.renderFrame(at: now, timestamp: 100)

        #expect(hud.markers.count == fixtures.count)
        for marker in hud.markers {
            let index = try #require(Int(marker.id))
            #expect(!marker.isModel)
            #expect(marker.icon == fixtures[index].1)
            #expect((marker.icon.silhouette == nil) == (marker.icon == .generic))
            #expect(abs(marker.heading + view.map.camera.heading) < 0.001)
        }
    }

    @MainActor @Test func unselectedAircraftOnTheMapUseLiveLiveries() throws {
        let now = Date.now
        let store = TrackerStore()
        store.is3D = false
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.applyCameraCommand(at: now)
        view.map.setCamera(MKMapCamera(lookingAtCenter: GeoPoint.frankfurt.coordinate, fromDistance: 12_000,
                                      pitch: 0, heading: 0), animated: false)
        let sceneView = try #require(view.subviews.compactMap { $0 as? SCNView }.first)
        let scene = try #require(sceneView.scene)
        var flight = Flight(id: "3c65d8", callsign: "DLH3EF", registration: "Unknown", aircraftType: "A20N",
                            position: .frankfurt, altitudeMeters: 1_500, geometricAltitude: true,
                            speedKnots: 120, track: 0, trueHeading: 0, roll: nil, trackRate: nil,
                            verticalRate: 0, trueAirspeed: nil, observedAt: now, onGround: false)

        store.tracks = [FlightTrack(flight: flight, receivedAt: now)]
        view.renderFrame(at: now, timestamp: 100)
        #expect(scene.rootNode.childNode(withName: "a320neo-lufthansa", recursively: false) != nil)

        flight.registration = "D-AIJP"
        store.tracks = [FlightTrack(flight: flight, receivedAt: now)]
        view.renderFrame(at: now, timestamp: 100.1)
        #expect(scene.rootNode.childNode(withName: "a320neo-lufthansa-city", recursively: false) != nil)
        #expect(scene.rootNode.childNode(withName: "a320neo-lufthansa", recursively: false) == nil)
        #expect(store.selectedID == nil)
    }

    @MainActor @Test func changingMapStyleKeepsCameraFramingAndPitch() {
        let view = AircraftMapContainer(store: TrackerStore(previewDemo: true))
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.applyCameraCommand()
        let mainz = GeoPoint(latitude: 49.99, longitude: 8.27)
        view.map.setCamera(MKMapCamera(lookingAtCenter: mainz.coordinate,
                                      fromDistance: 12_000, pitch: 30, heading: 70), animated: false)
        let original = view.map.camera
        let modes: [(AircraftMapStyle, MKMapConfiguration.Type)] = [
            (.hybrid, MKHybridMapConfiguration.self),
            (.standard, MKStandardMapConfiguration.self)
        ]

        for (mode, configurationType) in modes {
            view.mapStyle = mode
            let configuration = view.map.preferredConfiguration
            let camera = view.map.camera
            #expect(type(of: configuration) == configurationType)
            #expect(configuration.elevationStyle == (mode == .standard ? .flat : .realistic))
            #expect(view.map.isPitchEnabled)
            #expect(GeoPoint(camera.centerCoordinate).distance(to: GeoPoint(original.centerCoordinate)) < 1)
            #expect(abs(camera.centerCoordinateDistance - original.centerCoordinateDistance) < 1)
            #expect(camera.pitch > 0.5)
            #expect(abs(camera.pitch - original.pitch) < 0.1)
            #expect(abs(camera.heading - original.heading) < 0.1)
        }
    }

    @MainActor @Test(arguments: AircraftMapStyle.allCases)
    func leavingDemoRestoresTheLiveCameraAndScanArea(mapStyle: AircraftMapStyle) throws {
        let store = TrackerStore()
        let view = AircraftMapContainer(store: store, mapStyle: mapStyle)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.applyCameraCommand()

        let liveCenter = GeoPoint(latitude: 40.64, longitude: -73.78)
        view.map.setCamera(MKMapCamera(lookingAtCenter: liveCenter.coordinate, fromDistance: 18_000,
                                      pitch: 32, heading: 42), animated: false)
        let liveCamera = view.map.camera
        try #require(liveCamera.pitch > 0.5)

        store.showDemo()
        view.applyCameraCommand()
        #expect(GeoPoint(view.map.centerCoordinate).distance(to: .frankfurt) < 2_000)
        store.toggle3D()
        view.applyCameraCommand()
        #expect(view.map.camera.pitch == 0)
        store.showDemo()
        view.applyCameraCommand()

        store.toggleDemo()
        view.applyCameraCommand()
        view.renderFrame(at: .now, timestamp: 100)
        let restored = view.map.camera
        #expect(!store.isDemo)
        #expect(store.is3D)
        #expect(GeoPoint(restored.centerCoordinate).distance(to: liveCenter) < 1)
        #expect(abs(restored.centerCoordinateDistance - liveCamera.centerCoordinateDistance) < 1)
        #expect(abs(restored.heading - liveCamera.heading) < 0.01)
        #expect(abs(restored.pitch - liveCamera.pitch) < 0.01)
        #expect(store.scanArea?.contains(liveCenter) == true)
    }

    @MainActor @Test(arguments: [false, true], AircraftMapStyle.allCases)
    func togglingPerspectivePreservesMapFraming(isFollowing: Bool, mapStyle: AircraftMapStyle) throws {
        let store = TrackerStore(previewDemo: true)
        let view = AircraftMapContainer(store: store, mapStyle: mapStyle)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        if isFollowing {
            let aircraft = try #require(store.renderTracks(at: .now).first)
            store.select(aircraft.id)
            store.followSelectedAircraft()
        }
        view.applyCameraCommand()

        let tiltedPitch: CGFloat = isFollowing ? 58 : 30
        let center = GeoPoint.frankfurt.destination(meters: 3_000, bearing: 130)
        view.map.setCamera(MKMapCamera(lookingAtCenter: center.coordinate, fromDistance: 18_000,
                                      pitch: tiltedPitch, heading: 42), animated: false)
        let initialCamera = view.map.camera
        // MapKit can limit the applied pitch at the current camera distance.
        try #require(initialCamera.pitch > 0.5)

        for expectedPitch in [0, initialCamera.pitch] {
            store.toggle3D()
            view.applyCameraCommand()
            let camera = view.map.camera
            #expect(abs(camera.pitch - expectedPitch) < 0.01)
            #expect(abs(camera.centerCoordinateDistance - initialCamera.centerCoordinateDistance) < 1)
            #expect(abs(camera.centerCoordinate.latitude - initialCamera.centerCoordinate.latitude) < 0.00001)
            #expect(abs(camera.centerCoordinate.longitude - initialCamera.centerCoordinate.longitude) < 0.00001)
            #expect(abs(camera.heading - initialCamera.heading) < 0.01)
            #expect(store.isFollowing == isFollowing)
        }
    }

    @MainActor @Test func cameraPitchChangesUpdatePerspectiveWithoutIssuingACameraCommand() {
        let store = TrackerStore(previewDemo: true)
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.applyCameraCommand()
        let revision = store.cameraRevision

        let camera = view.map.camera
        camera.pitch = 0
        view.map.setCamera(camera, animated: false)
        view.mapViewDidChangeVisibleRegion(view.map)
        #expect(!store.is3D)
        #expect(store.cameraRevision == revision)

        camera.pitch = 30
        view.map.setCamera(camera, animated: false)
        view.mapView(view.map, regionDidChangeAnimated: false)
        #expect(store.is3D)
        #expect(store.cameraRevision == revision)

        store.toggle3D()
        view.mapViewDidChangeVisibleRegion(view.map)
        #expect(!store.is3D)
        view.applyCameraCommand()
        #expect(view.map.camera.pitch == 0)
    }

    @MainActor @Test(arguments: [false, true]) func selectingAnAircraftPreservesTheMapCameraUntilFollowIsRequested(is3D: Bool) throws {
        let store = TrackerStore(previewDemo: true)
        if !is3D { store.toggle3D() }
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.applyCameraCommand()
        let overviewCamera = view.map.camera
        let aircraft = store.renderTracks(at: .now)
        let first = try #require(aircraft.first)
        let second = try #require(aircraft.dropFirst().first)

        store.select(first.id)
        view.applyCameraCommand()
        #expect(store.selected?.id == first.id)
        #expect(!store.isFollowing)
        #expect(view.map.camera.centerCoordinateDistance == overviewCamera.centerCoordinateDistance)
        #expect(view.map.camera.centerCoordinate.latitude == overviewCamera.centerCoordinate.latitude)
        #expect(view.map.camera.centerCoordinate.longitude == overviewCamera.centerCoordinate.longitude)

        store.followSelectedAircraft()
        view.applyCameraCommand()
        #expect(store.isFollowing)
        let followCamera = view.map.camera
        let followDistance = followCamera.centerCoordinateDistance
        #expect(followDistance < overviewCamera.centerCoordinateDistance)
        let pose = try #require(store.selected).pose(at: .now)
        let aircraftPoint = MKMapPoint(pose.position.coordinate)
        let center = MKMapPoint(followCamera.centerCoordinate)
        let metersPerPoint = MKMetersPerMapPointAtLatitude(followCamera.centerCoordinate.latitude)
        let projection = try #require(view.mapProjection(for: followCamera))
        let screen = projection.project(east: (aircraftPoint.x - center.x) * metersPerPoint,
                                        north: (center.y - aircraftPoint.y) * metersPerPoint, altitude: pose.altitude)
        #expect(abs(screen.x - view.bounds.midX) < 8)
        #expect(abs(screen.y - view.bounds.height * 0.375) < 8)

        store.select(first.id)
        #expect(store.isFollowing)
        store.select(second.id)
        view.applyCameraCommand()
        #expect(store.selected?.id == second.id)
        #expect(!store.isFollowing)
        #expect(view.map.camera.centerCoordinateDistance == followDistance)
    }

    @MainActor @Test func deselectingAnAircraftPreservesTheCurrentMapCamera() throws {
        let store = TrackerStore(previewDemo: true)
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        let aircraft = try #require(store.renderTracks(at: .now).first)
        store.select(aircraft.id)
        store.followSelectedAircraft()
        view.applyCameraCommand()
        let camera = view.map.camera

        store.deselect()
        view.applyCameraCommand()

        #expect(store.selectedID == nil)
        #expect(!store.isFollowing)
        #expect(view.map.camera.centerCoordinate.latitude == camera.centerCoordinate.latitude)
        #expect(view.map.camera.centerCoordinate.longitude == camera.centerCoordinate.longitude)
        #expect(view.map.camera.centerCoordinateDistance == camera.centerCoordinateDistance)
        #expect(view.map.camera.heading == camera.heading)
        #expect(view.map.camera.pitch == camera.pitch)

        store.overview()
        view.applyCameraCommand()
        #expect(view.map.camera.centerCoordinateDistance > camera.centerCoordinateDistance)
    }

    @MainActor @Test(arguments: AircraftMapStyle.allCases)
    func followKeepsTheAircraftAnchoredAcrossConsecutiveDisplayFrames(mapStyle: AircraftMapStyle) throws {
        let date = Date.now
        let flight = Flight(id: "test", callsign: "TEST", registration: "TEST", aircraftType: "A320",
                            position: .frankfurt, altitudeMeters: 1_500, geometricAltitude: true,
                            speedKnots: 480, track: 90, trueHeading: 90, roll: nil, trackRate: 1.5,
                            verticalRate: 1_200, trueAirspeed: nil, observedAt: date, onGround: false)
        let track = FlightTrack(flight: flight, correctionFrom: nil, receivedAt: date)
        let store = TrackerStore()
        store.tracks = [track]
        store.select(track.id)
        store.followSelectedAircraft()
        let view = AircraftMapContainer(store: store, mapStyle: mapStyle)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.renderFrame(at: date, timestamp: 100)
        var previousCenter = GeoPoint(view.map.camera.centerCoordinate)

        for frame in 1...12 {
            let elapsed = Double(frame) / 60
            let frameDate = date.addingTimeInterval(elapsed)
            view.renderFrame(at: frameDate, timestamp: 100 + elapsed)

            let camera = view.map.camera
            let currentCenter = GeoPoint(camera.centerCoordinate)
            #expect(currentCenter.distance(to: previousCenter) > 2)
            previousCenter = currentCenter

            let pose = track.pose(at: frameDate)
            let aircraft = MKMapPoint(pose.position.coordinate)
            let center = MKMapPoint(camera.centerCoordinate)
            let metersPerPoint = MKMetersPerMapPointAtLatitude(camera.centerCoordinate.latitude)
            let projection = try #require(view.mapProjection(for: camera))
            let screen = projection.project(east: (aircraft.x - center.x) * metersPerPoint,
                                            north: (center.y - aircraft.y) * metersPerPoint, altitude: pose.altitude)
            #expect(abs(screen.x - view.bounds.midX) < 1)
            #expect(abs(screen.y - view.bounds.height * 0.375) < 1)
        }
    }

    @MainActor @Test func worldwideSearchSelectionMovesTheMapToAnAircraftOutsideTheScan() throws {
        let store = TrackerStore()
        store.is3D = false
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        let now = Date.now
        view.renderFrame(at: now, timestamp: 100)
        view.renderFrame(at: now, timestamp: 100.5)
        let initialArea = try #require(store.scanArea)

        let position = GeoPoint(latitude: 40.64, longitude: -73.78)
        var flight = Flight(id: "abc001", callsign: "TEST1", registration: "N123AA", aircraftType: "A320",
                            position: position, altitudeMeters: 3_000, geometricAltitude: true,
                            speedKnots: 0, track: 0, trueHeading: 0, roll: nil, trackRate: nil,
                            verticalRate: 0, trueAirspeed: nil, observedAt: now.addingTimeInterval(-121), onGround: false)
        #expect(!initialArea.contains(position))
        #expect(!store.focusSearchResult(flight))
        #expect(store.selected == nil)

        flight.observedAt = now
        #expect(store.focusSearchResult(flight))
        view.renderFrame(at: now, timestamp: 101)
        view.renderFrame(at: now, timestamp: 101.5)

        #expect(store.selectedID == flight.id)
        #expect(store.isFollowing)
        #expect(store.selectedTrail.points.last?.position == position)
        #expect(GeoPoint(view.map.camera.centerCoordinate).distance(to: position) < 20_000)
        #expect(store.scanArea?.contains(position) == true)
    }

    @MainActor @Test func initialLayoutKeepsTheScanAndCameraAtFrankfurt() async throws {
        let store = TrackerStore()
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.setActive(true)
        defer { view.setActive(false) }
        try await Task.sleep(for: .seconds(1))
        let scanArea = try #require(store.scanArea)
        #expect(abs(scanArea.center.latitude - GeoPoint.frankfurt.latitude) < 0.001)
        #expect(abs(scanArea.center.longitude - GeoPoint.frankfurt.longitude) < 0.001)
        #expect(abs(view.map.camera.centerCoordinate.latitude - GeoPoint.frankfurt.latitude) < 0.001)
        #expect(abs(view.map.camera.centerCoordinate.longitude - GeoPoint.frankfurt.longitude) < 0.001)
    }

    @MainActor @Test func scanAreaWaitsForTheCameraAndThenTracksZoom() throws {
        let store = TrackerStore()
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.mapView(view.map, regionDidChangeAnimated: false)
        #expect(store.scanArea == nil)
        #expect(store.scanCoverage == nil)
        view.applyCameraCommand()
        let center = GeoPoint(latitude: 51, longitude: 7)

        view.map.camera = MKMapCamera(lookingAtCenter: center.coordinate, fromDistance: 6_000, pitch: 0, heading: 0)
        view.mapView(view.map, regionDidChangeAnimated: false)
        let firstArea = try #require(store.scanArea)
        #expect(firstArea.coverage.radius == 10)
        #expect(!firstArea.coverage.isPartial)
        #expect(firstArea.center.distance(to: center) < 10)

        view.map.camera = MKMapCamera(lookingAtCenter: center.coordinate, fromDistance: 3_000_000, pitch: 0, heading: 0)
        view.mapView(view.map, regionDidChangeAnimated: false)
        #expect(store.scanCoverage?.radius == 250)
        #expect(store.scanCoverage?.isPartial == true)
    }

    @MainActor @Test func viewportMotionQueuesOneScanAfterTheFinalCameraChange() async throws {
        let store = TrackerStore()
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.setActive(true)
        defer { view.setActive(false) }
        view.applyCameraCommand()

        view.mapViewDidChangeVisibleRegion(view.map)
        #expect(store.mapScanRefresh.isMoving)
        #expect(store.mapScanRefresh.trigger(regularScanIsDue: true) == nil)
        try await Task.sleep(for: .milliseconds(75))
        let finalCenter = GeoPoint(latitude: 51, longitude: 7)
        view.map.camera = MKMapCamera(lookingAtCenter: finalCenter.coordinate, fromDistance: 6_000, pitch: 0, heading: 0)
        view.mapViewDidChangeVisibleRegion(view.map)
        #expect(store.mapScanRefresh.trigger(regularScanIsDue: true) == nil)

        try await Task.sleep(for: .milliseconds(450))
        #expect(store.mapScanRefresh.trigger(regularScanIsDue: false) == .mapSettled)
        #expect(store.mapScanRefresh.revision == 1)
        let scanArea = try #require(store.scanArea)
        #expect(scanArea.center.distance(to: finalCenter) < 10)
        #expect(scanArea.coverage.radius == 10)

        store.cancelMapRefresh()
        store.isFollowing = true
        view.mapViewDidChangeVisibleRegion(view.map)
        #expect(!store.mapScanRefresh.isMoving)
        #expect(store.mapScanRefresh.trigger(regularScanIsDue: false) == nil)
    }
}

struct AircraftAssetTests {
    @MainActor @Test func condorPaintUsesVerifiedRegistrationsAndKeepsTheAirframeDefault() {
        let cases: [(registration: String, type: String, expected: CondorStripeColor?, callsign: String)] = [
            ("D-AICA", "A320", .sea, "CFG12"),
            ("D-AICT", "A320", .sea, "CFG12"),
            ("D-ANCK", "A20N", .island, "CFG12"),
            ("D-AIAA", "A321", .passion, "CFG12"),
            ("D-ANLA", "A21N", .sunshine, "CFG12"),
            (" d-anrb ", "A339", .sea, ""),
            ("D-ANRA", "A339", .island, "CFG12"),
            ("D-ANRH", "A339", nil, "CFG12"),
            ("Unknown", "A339", nil, "CFG12"),
            ("D-ANRB", "A20N", nil, "CFG12"),
            ("D-AICS", "A320", nil, "CFG12")
        ]
        for fixture in cases {
            let flight = Flight(id: "test", callsign: fixture.callsign, registration: fixture.registration,
                                aircraftType: fixture.type, position: .frankfurt, altitudeMeters: 1_500,
                                geometricAltitude: true, speedKnots: 120, track: 0, trueHeading: 0,
                                roll: nil, trackRate: nil, verticalRate: 0, trueAirspeed: nil,
                                observedAt: .now, onGround: false)
            let appearance = LiveryCatalog.bundled.liveAppearance(for: flight)
            #expect(appearance.liveryID == "condor", "\(fixture.registration)")
            #expect(appearance.condorStripeColor == fixture.expected, "\(fixture.registration)")
        }
    }

    @MainActor @Test func condorRuntimePaintRecolorsAtlasesAndDecalsAtBothTextureScales() throws {
        func paintedMeshes(in node: SCNNode) -> [SCNGeometry] {
            var result: [SCNGeometry] = []
            node.enumerateChildNodes { child, _ in
                if let geometry = child.geometry,
                   geometry.materials.contains(where: { $0.diffuse.contents is UIImage }) {
                    result.append(geometry)
                }
            }
            return result
        }

        let map = AircraftModelLibrary(textureResolution: .map)
        let original = AircraftModelLibrary()
        let widebody = AircraftAppearance(airframe: .a330900neo, liveryID: "condor", condorStripeColor: .sea)
        let mapNode = map.makeNode(for: widebody)
        let mapBody = try #require(paintedMeshes(in: mapNode).first)
        let mapPaint = try #require((mapBody.firstMaterial?.diffuse.contents as? UIImage)?.cgImage)
        let fullBody = try #require(paintedMeshes(in: original.makeNode(for: widebody)).first)
        let fullPaint = try #require((fullBody.firstMaterial?.diffuse.contents as? UIImage)?.cgImage)
        #expect(mapPaint.width == 1024)
        #expect(fullPaint.width == 2048)
        #expect(paintedMeshes(in: map.makeNode(for: widebody)).first === mapBody)
        #expect(widebody.displayName() == "A330-900neo · Condor Sea")

        let data = try #require(mapPaint.dataProvider?.data)
        let pixels = try #require(CFDataGetBytePtr(data))
        var seaPixels = 0
        var whitePixels = 0
        for offset in stride(from: 0, to: CFDataGetLength(data), by: 4) {
            let red = Int(pixels[offset])
            let green = Int(pixels[offset + 1])
            let blue = Int(pixels[offset + 2])
            if red < 85 && green > 100 && blue > 150 { seaPixels += 1 }
            if red > 200 && abs(red - green) < 10 && abs(red - blue) < 10 { whitePixels += 1 }
        }
        #expect(seaPixels > 1_000)
        #expect(whitePixels > 1_000)

        let narrowbodies: [(AircraftModelKind, CondorStripeColor, Int)] = [
            (.a320200, .sea, 0), (.a320neo, .island, 1),
            (.a321, .passion, 3), (.a321neo, .sunshine, 1)
        ]
        for (airframe, color, stripeDecals) in narrowbodies {
            let appearance = AircraftAppearance(airframe: airframe, liveryID: "condor", condorStripeColor: color)
            let node = map.makeNode(for: appearance)
            #expect(!paintedMeshes(in: node).isEmpty)
            let decals = try #require(node.childNodes.last)
            #expect(paintedMeshes(in: decals).count >= stripeDecals)
        }

        let scene = SCNScene()
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.position = SCNVector3(70, 32, -48)
        camera.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(camera)
        scene.rootNode.addChildNode(mapNode)
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.autoenablesDefaultLighting = true
        renderer.scene = scene
        renderer.pointOfView = camera
        #expect(renderer.snapshot(atTime: 0, with: CGSize(width: 360, height: 240), antialiasingMode: .none).cgImage != nil)
    }

    @MainActor @Test func mapAircraftUseReducedAirframeAndLiveryTextures() throws {
        let map = AircraftModelLibrary(textureResolution: .map)
        let original = AircraftModelLibrary()
        let white = AircraftAppearance(airframe: .a3501000)
        let painted = AircraftAppearance(airframe: .a3501000, liveryID: "lufthansa")

        func textureURL(for appearance: AircraftAppearance, in library: AircraftModelLibrary) throws -> URL {
            let node = library.makeNode(for: appearance)
            let geometry = try #require(AircraftModelLibrary.airframeGeometry(in: node))
            return try #require(geometry.firstMaterial?.diffuse.contents as? URL)
        }

        let mapAirframe = try textureURL(for: white, in: map)
        let originalAirframe = try textureURL(for: white, in: original)
        #expect(mapAirframe.deletingLastPathComponent().lastPathComponent == "MapAircraft")
        #expect(mapAirframe.lastPathComponent == originalAirframe.lastPathComponent)
        #expect(mapAirframe != originalAirframe)

        func textureEdge(at url: URL) throws -> Int {
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            let width = try #require(properties[kCGImagePropertyPixelWidth] as? Int)
            let height = try #require(properties[kCGImagePropertyPixelHeight] as? Int)
            return max(width, height)
        }

        #expect(try textureEdge(at: textureURL(for: painted, in: map)) == 1024)
        #expect(try textureEdge(at: textureURL(for: painted, in: original)) == 4096)
    }

    @MainActor @Test func importedA380VariantsRetainMaterialsScaleAndSharedGeometry() throws {
        let library = AircraftModelLibrary()
        let lufthansaAtlas = try #require(Bundle.main.url(forResource: "texture-0", withExtension: "jpg",
                                                          subdirectory: "Liveries/A380/lufthansa"))
        let whiteAppearance = AircraftAppearance(airframe: .a380)
        let lufthansaAppearance = AircraftAppearance(airframe: .a380, liveryID: "lufthansa")
        var variants: [AircraftAppearance: SCNGeometry] = [:]
        func geometryNodes(_ node: SCNNode) -> [SCNNode] {
            (node.geometry == nil ? [] : [node]) + node.childNodes.flatMap(geometryNodes)
        }
        for appearance in [whiteAppearance, lufthansaAppearance] {
            let first = library.makeNode(for: appearance)
            let second = library.makeNode(for: appearance)
            let nodes = geometryNodes(first)
            let shared = geometryNodes(second)
            #expect(nodes.count == 8)
            #expect(nodes.compactMap(\.geometry).flatMap(\.elements).reduce(0) { $0 + $1.primitiveCount } == 6_658)
            #expect(first.name == appearance.id)
            #expect(abs(first.boundingBox.max.z - first.boundingBox.min.z - 72.7) < 0.02)
            #expect(abs(first.boundingBox.max.x - first.boundingBox.min.x - 79.027) < 0.02)
            var highest = SCNVector3(0, -Float.infinity, 0)
            for (node, clone) in zip(nodes, shared) {
                let geometry = try #require(node.geometry)
                #expect(geometry === clone.geometry)
                #expect(!geometry.sources(for: .texcoord).isEmpty)
                #expect(geometry.materials.allSatisfy { $0.diffuse.contents != nil && $0.name != "NeutralPaint" })
                let position = try #require(geometry.sources(for: .vertex).first)
                #expect(position.bytesPerComponent == 4 && position.usesFloatComponents)
                position.data.withUnsafeBytes { bytes in
                    for index in 0..<position.vectorCount {
                        let offset = position.dataOffset + index * position.dataStride
                        let p = SCNVector3(bytes.loadUnaligned(fromByteOffset: offset, as: Float.self),
                                          bytes.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                                          bytes.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
                        let world = node.convertPosition(p, to: first)
                        if world.y > highest.y { highest = world }
                    }
                }
            }
            // The fin belongs behind the pivot, with the nose pointing -Z.
            #expect(highest.y > 15 && highest.z > 25)
            variants[appearance] = try #require(nodes.first?.geometry)
        }
        let white = try #require(variants[whiteAppearance])
        let lufthansa = try #require(variants[lufthansaAppearance])
        #expect(white.firstMaterial !== lufthansa.firstMaterial)
        #expect(white.sources(for: .vertex).first?.data == lufthansa.sources(for: .vertex).first?.data)
        #expect((white.firstMaterial?.diffuse.contents as? URL)?.lastPathComponent == "A380.usdz")
        #expect((lufthansa.firstMaterial?.diffuse.contents as? URL) == lufthansaAtlas)
    }

    @MainActor @Test func previewFocusesTheRequestedA380Livery() async throws {
        for appearance in [AircraftAppearance(airframe: .a380), .init(airframe: .a380, liveryID: "lufthansa")] {
            let store = TrackerStore(previewAircraft: appearance)
            #expect(store.isPreview && store.isDemo && store.isFollowing)
            let flight = try #require(store.selected?.flight)
            #expect(flight.aircraftType == "A388")
            #expect(store.appearance(for: flight) == appearance)
            #expect(store.modelScale == 10)
            // A preview's run method returns without entering live API polling.
            await store.run()
            #expect(store.lastUpdate == nil && !store.isLoading)
            store.overview()
            #expect(store.selected == nil && !store.isFollowing)
            #expect(store.renderTracks(at: .now).count == DemoFlights.appearancesByID.count)
        }
    }

    @MainActor @Test func liveFlightsWithoutAnAirlineMatchUseWhiteModelsForSupportedAircraft() {
        let live = TrackerStore()
        let expected: [String: AircraftModelKind] = [
            "BCS1": .a220100, "BCS3": .a220300, "A319": .a319100, "A320": .a320200, "A20N": .a320neo,
            "A321": .a321, "A21N": .a321neo, "A332": .a330200, "A333": .a330300,
            "A338": .a330800neo, "A339": .a330900neo,
            "A343": .a340300, "A359": .a350900,
            "A35K": .a3501000, "A388": .a380, "B738": .b737800, "B739": .b737900, "B38M": .b737Max8,
            "B39M": .b737Max9, "B744": .b747400,
            "B748": .b7478, "B763": .b767300, "B772": .b777200er, "B77W": .b777300er,
            "B77L": .b777f, "B789": .b7879,
            "E190": .e190, "E195": .e195, "E295": .e195e2, "": .genericJet
        ]
        let now = Date.now
        let flights = DemoFlights.tracks(at: now, epoch: now).map(\.flight)
        #expect(!live.isDemo)
        #expect(Set(flights.map(\.aircraftType)) == Set(expected.keys))
        for flight in flights {
            let appearance = live.appearance(for: flight)
            #expect(appearance.airframe == expected[flight.aircraftType])
            #expect(appearance.liveryID == nil)
        }
    }

    @MainActor @Test func livePaintPrefersVerifiedAircraftAndRequiresAnExactAirframe() {
        let fixtures: [(callsign: String, registration: String, type: String, livery: String?)] = [
            (" dlh3ef ", "D-AINX", " a20n ", "lufthansa"),
            ("GEC82", "Unknown", "B77L", "lufthansa-cargo"),
            ("AUA5B", "Unknown", "B772", "austrian"),
            ("BEL7B", "Unknown", "A320", "brussels-airlines"),
            ("CFG7B", "Unknown", "A320", "condor"),
            ("CFG7B", "Unknown", "A20N", "condor"),
            ("CFG7B", "Unknown", "A321", "condor"),
            ("CFG7B", "Unknown", "A21N", "condor"),
            ("CFG7B", "Unknown", "A339", "condor"),
            ("CFG7B", "Unknown", "A333", nil),
            ("DLA5ST", "Unknown", "E195", "air-dolomiti"),
            ("EDW7", "Unknown", "A343", "edelweiss"),
            ("EWG7", "Unknown", "A320", "eurowings"),
            ("EWG7", "Unknown", "B38M", "eurowings"),
            ("EWL7", "Unknown", "A320", "eurowings"),
            ("ITY5B", "Unknown", "A339", "ita-airways"),
            ("LHX5B", "Unknown", "A319", "lufthansa-city"),
            ("OCN5B", "Unknown", "A333", "discover"),
            ("RYR5B", "Unknown", "B738", "ryanair"),
            ("RYR5B", "Unknown", "B38M", "ryanair"),
            ("RYR5B", "Unknown", "B39M", nil),
            ("SXS7B", "Unknown", "B738", "sunexpress"),
            ("SXS7B", "Unknown", "B38M", "sunexpress"),
            (" tUi7b ", "Unknown", "B738", "tuifly"),
            ("TUI7B", "Unknown", "B38M", "tuifly"),
            ("TOM7B", "Unknown", "B38M", nil),
            ("SXS7B", "Unknown", "A320", nil),
            ("SWR5B", "Unknown", "B77W", "swiss"),
            ("WZZ4A", "Unknown", "A320", "wizz-air"),
            ("WZZ4A", "Unknown", "A20N", "wizz-air"),
            ("WZZ4A", "Unknown", "A321", "wizz-air"),
            ("WZZ4A", "Unknown", "A21N", "wizz-air"),
            ("WZZ4A", "Unknown", "A319", nil),
            ("EZY4A", "Unknown", "A319", "easyjet"),
            ("EJU4A", "Unknown", "A320", "easyjet"),
            ("EZS4A", "Unknown", "A20N", "easyjet"),
            ("EZY4A", "Unknown", "A21N", "easyjet"),
            ("EJU4A", "Unknown", "A321", nil),
            ("PGT4A", "Unknown", "A320", "pegasus-airlines"),
            ("PGT4A", "Unknown", "A20N", "pegasus-airlines"),
            ("PGT4A", "Unknown", "A21N", "pegasus-airlines"),
            ("PGT4A", "Unknown", "B738", "pegasus-airlines"),
            ("PGT4A", "Unknown", "B739", nil),
            ("PGT4A", "Unknown", "B38M", nil),
            ("THY7A", "Unknown", "A332", "turkish-airlines"),
            ("THY9", "Unknown", "B38M", "turkish-airlines"),
            ("THY9", "Unknown", "B39M", "turkish-airlines"),
            ("THY6001", " tc-jdo ", "A332", "turkish-cargo"),
            ("THY6002", "Unknown", "B77L", "turkish-cargo"),
            ("TKC6001", "TC-JDO", "A332", "turkish-cargo"),
            ("TKC6002", "Unknown", "B77L", "turkish-cargo"),
            ("TKC6001", "Unknown", "A332", nil),
            ("DLH3EF", " d-aijp ", "A20N", "lufthansa-city"),
            ("DLH400", " d-aimh ", "A388", "lufthansa-100"),
            ("", "DABYN", "B748", "lufthansa-100"),
            ("DLH400", "D-ABPU", "B789", "lufthansa-100"),
            ("DLH123", "D-AING", "A20N", "lufthansa-100"),
            ("", "DAIND", "A20N", "lufthansa-100"),
            ("DLH400", "D-AIXL", "A359", "lufthansa-100"),
            ("DLH400", "D-AIFA", "A35K", "lufthansa-100"),
            ("DLH123", "D-AING", "A320", "lufthansa"),
            ("DLH400", "D-AIFA", "A359", "lufthansa"),
            ("DLH400", "D-ABYN", "A388", "lufthansa"),
            ("DLH400", "Unknown", "B748", "lufthansa"),
            ("3C65D8", "DAIUR", "A320", "discover"),
            ("EDW5B", "HB-IFB", "A359", "swiss"),
            ("SWR5B", "HB-IHD", "A359", "edelweiss"),
            ("", "HB-IHF", "A359", "edelweiss"),
            ("DLH3EF", "D-AIJP", "A319", "lufthansa"),
            ("DLH3EF", "Unknown", "B772", nil),
            ("DLH3EF", "Unknown", "B738", nil),
            ("DLH123", "D-LH123", "A20N", nil),
            ("D-LH123", "Unknown", "A20N", nil),
            ("DLHABC", "Unknown", "A20N", nil),
            ("LH400", "Unknown", "A20N", nil),
            ("CLH5B", "Unknown", "A20N", nil)
        ]
        let now = Date.now
        let store = TrackerStore()
        for fixture in fixtures {
            let flight = Flight(id: "3c65d8", callsign: fixture.callsign, registration: fixture.registration,
                                aircraftType: fixture.type, position: .frankfurt, altitudeMeters: 1_500,
                                geometricAltitude: true, speedKnots: 120, track: 0, trueHeading: 0,
                                roll: nil, trackRate: nil, verticalRate: 0, trueAirspeed: nil,
                                observedAt: now, onGround: false)
            let track = FlightTrack(flight: flight, receivedAt: now)
            #expect(track.appearance.liveryID == fixture.livery, "\(fixture.callsign) \(fixture.registration) \(fixture.type)")
            if fixture.type == "B38M" {
                let expectedAirframe: AircraftModelKind = fixture.livery == "ryanair" ? .b7378200 : .b737Max8
                #expect(track.appearance.airframe == expectedAirframe)
            }
            #expect(track.appearance == store.appearance(for: flight))
        }
    }

    @MainActor @Test func knownA330FreighterRegistrationsDisambiguateA332Flights() throws {
        let store = TrackerStore()
        let now = Date.now
        let flights = DemoFlights.tracks(at: now, epoch: now).map(\.flight)
        var flight = try #require(flights.first { $0.aircraftType == "A332" })
        flight.callsign = "TST6001"
        flight.registration = " tc-jdo "
        #expect(store.appearance(for: flight) == .init(airframe: .a330200f))
        flight.registration = "Unknown"
        #expect(store.appearance(for: flight) == .init(airframe: .a330200))
        flight.registration = "TC-JDO"
        flight.aircraftType = "A333"
        #expect(store.appearance(for: flight) == .init(airframe: .a330300))
    }

    @MainActor @Test func demoStartsWithOneAircraftPerModelAndLivery() throws {
        let store = TrackerStore()
        store.toggleDemo()
        #expect(store.isDemo && !store.isFollowing && store.selectedID == nil)

        let tracks = store.renderTracks(at: .now)
        let appearances = tracks.map { store.appearance(for: $0.flight) }
        #expect(tracks.map(\.appearance) == appearances)
        let white = AircraftModelKind.allCases.map { AircraftAppearance(airframe: $0) }
        let expected = Set(white + LiveryCatalog.bundled.entries.map(\.appearance))
        #expect(appearances.count == expected.count)
        #expect(Set(appearances) == expected)
        #expect(zip(tracks, appearances).allSatisfy { $0.flight.aircraftType == $1.airframe.icaoType })

        let a319100White = AircraftAppearance(airframe: .a319100)
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a319-100-white"]) == a319100White)
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a319-generic"]) == a319100White)

        let a330300 = AircraftAppearance(airframe: .a330300, liveryID: "lufthansa")
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a330-300-lufthansa"]) == a330300)
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a330-lufthansa"]) == a330300)
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a330-200-white"])
                == AircraftAppearance(airframe: .a330200))
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a330-800neo-white"])
                == AircraftAppearance(airframe: .a330800neo))
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a330-900neo-white"])
                == AircraftAppearance(airframe: .a330900neo))
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--e190-white"])
                == AircraftAppearance(airframe: .e190))
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--b737-800-ryanair"])
                == AircraftAppearance(airframe: .b737800, liveryID: "ryanair"))
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--b737-900-white"])
                == AircraftAppearance(airframe: .b737900))
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--b737-max-9-white"])
                == AircraftAppearance(airframe: .b737Max9))
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a330-200f-white"])
                == AircraftAppearance(airframe: .a330200f))
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--b737-8200-ryanair"])
                == AircraftAppearance(airframe: .b7378200, liveryID: "ryanair"))
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--b737-800-sunexpress"])
                == AircraftAppearance(airframe: .b737800, liveryID: "sunexpress"))
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--b737-max-8-sunexpress"])
                == AircraftAppearance(airframe: .b737Max8, liveryID: "sunexpress"))
        for airframe: AircraftModelKind in [.b737800, .b737Max8] {
            let appearance = AircraftAppearance(airframe: airframe, liveryID: "tuifly")
            #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--\(appearance.id)"]) == appearance)
        }
        for airframe: AircraftModelKind in [.a320200, .a320neo, .a321, .a321neo] {
            #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--\(airframe.rawValue.lowercased())-wizz-air"])
                    == AircraftAppearance(airframe: airframe, liveryID: "wizz-air"))
        }
        for airframe: AircraftModelKind in [.a319100, .a320200, .a320neo, .a321neo] {
            #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--\(airframe.rawValue.lowercased())-easyjet"])
                    == AircraftAppearance(airframe: airframe, liveryID: "easyjet"))
        }
        for airframe: AircraftModelKind in [.a320200, .a320neo, .a321neo, .b737800] {
            #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--\(airframe.rawValue.lowercased())-pegasus-airlines"])
                    == AircraftAppearance(airframe: airframe, liveryID: "pegasus-airlines"))
        }
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a330-900neo-condor"])
                == AircraftAppearance(airframe: .a330900neo, liveryID: "condor"))
        let austrianE195 = AircraftAppearance(airframe: .e195, liveryID: "austrian")
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--e195-austrian"]) == austrianE195)
        #expect(LiveryCatalog.bundled.entry(for: .init(airframe: .e195e2, liveryID: "austrian")) == nil)

        let a320200White = AircraftAppearance(airframe: .a320200)
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a320-200-white"]) == a320200White)
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a320-white"]) == a320200White)

        let whiteA320200 = try #require(tracks.first { store.appearance(for: $0.flight) == a320200White })
        store.select(whiteA320200.id)
        #expect(!store.isFollowing && store.selected?.id == whiteA320200.id)
        #expect(store.renderTracks(at: .now).map(\.id) == tracks.map(\.id))
        store.overview()
        #expect(store.selected == nil && store.isDemo)
        store.toggleDemo()
        #expect(!store.isDemo && store.renderTracks(at: .now).isEmpty)
    }

    @MainActor @Test func catalogSupportsMultipleLiveriesOnOneAirframe() throws {
        let json = """
        [
          {"airframe":"A320-200","id":"lufthansa","displayName":"Lufthansa","materials":"A320-200/lufthansa/materials.json"},
          {"airframe":"A320-200","id":"test-paint","displayName":"Test Paint","materials":"A330-300/lufthansa/materials.json"},
          {"airframe":"A320-200","id":"broken","displayName":"Broken","materials":"A320-200/broken/materials.json"}
        ]
        """
        let catalog = try LiveryCatalog(data: Data(json.utf8))
        let white = AircraftAppearance(airframe: .a320200)
        let lufthansa = AircraftAppearance(airframe: .a320200, liveryID: "lufthansa")
        let testPaint = AircraftAppearance(airframe: .a320200, liveryID: "test-paint")
        let lineup = DemoFlights.appearances(in: catalog).filter { $0.airframe == .a320200 }
        #expect(lineup.prefix(3).elementsEqual([white, lufthansa, testPaint]))
        #expect(testPaint.displayName(in: catalog) == "A320-200 · Test Paint")
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a320-200-test-paint"], catalog: catalog) == testPaint)
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a321-generic"], catalog: catalog) == .init(airframe: .a321))

        let library = AircraftModelLibrary(catalog: catalog)
        func geometry(for appearance: AircraftAppearance) throws -> SCNGeometry {
            try #require(AircraftModelLibrary.airframeGeometry(in: library.makeNode(for: appearance)))
        }
        let base = try geometry(for: white)
        let first = try geometry(for: lufthansa)
        let second = try geometry(for: testPaint)
        #expect(first.sources(for: .vertex).first?.data == base.sources(for: .vertex).first?.data)
        #expect(second.sources(for: .vertex).first?.data == base.sources(for: .vertex).first?.data)
        let firstTexture = try #require(Bundle.main.url(forResource: "basecolor", withExtension: "png",
                                                         subdirectory: "Liveries/A320-200/lufthansa"))
        let secondTexture = try #require(Bundle.main.url(forResource: "basecolor", withExtension: "png",
                                                          subdirectory: "Liveries/A330-300/lufthansa"))
        #expect((first.firstMaterial?.diffuse.contents as? URL) == firstTexture)
        #expect((second.firstMaterial?.diffuse.contents as? URL) == secondTexture)
        #expect(try geometry(for: testPaint) === second)
        #expect(try geometry(for: .init(airframe: .a320200, liveryID: "unavailable")) === base)
        #expect(try geometry(for: .init(airframe: .a320200, liveryID: "broken")) === base)
    }

    @Test func aircraftTypesSelectOnlyTheMatchingAirframe() {
        #expect(AircraftModelKind(icaoType: " a320\n") == .a320200)
        #expect(AircraftModelKind(icaoType: " a20n\n") == .a320neo)
        #expect(AircraftModelKind(icaoType: " a319\n") == .a319100)
        #expect(AircraftModelKind(icaoType: " a321\n") == .a321)
        #expect(AircraftModelKind(icaoType: " a21n\n") == .a321neo)
        #expect(AircraftModelKind(icaoType: " a332\n") == .a330200)
        #expect(AircraftModelKind(icaoType: " a333\n") == .a330300)
        #expect(AircraftModelKind(icaoType: " a338\n") == .a330800neo)
        #expect(AircraftModelKind(icaoType: " a339\n") == .a330900neo)
        #expect(AircraftModelKind(icaoType: " a343\n") == .a340300)
        #expect(AircraftModelKind(icaoType: " a35k\n") == .a3501000)
        #expect(AircraftModelKind(icaoType: " a359\n") == .a350900)
        #expect(AircraftModelKind(icaoType: " a388\n") == .a380)
        #expect(AircraftModelKind(icaoType: " bcs1\n") == .a220100)
        #expect(AircraftModelKind(icaoType: " bcs3\n") == .a220300)
        #expect(AircraftModelKind(icaoType: " b738\n") == .b737800)
        #expect(AircraftModelKind(icaoType: " b739\n") == .b737900)
        #expect(AircraftModelKind(icaoType: " b38m\n") == .b737Max8)
        #expect(AircraftModelKind(icaoType: " b39m\n") == .b737Max9)
        #expect(AircraftModelKind(icaoType: " b744\n") == .b747400)
        #expect(AircraftModelKind(icaoType: " b748\n") == .b7478)
        #expect(AircraftModelKind(icaoType: " b763\n") == .b767300)
        #expect(AircraftModelKind(icaoType: " b772\n") == .b777200er)
        #expect(AircraftModelKind(icaoType: " b77w\n") == .b777300er)
        #expect(AircraftModelKind(icaoType: " b77l\n") == .b777f)
        #expect(AircraftModelKind(icaoType: " b789\n") == .b7879)
        #expect(AircraftModelKind(icaoType: " e190\n") == .e190)
        #expect(AircraftModelKind(icaoType: " e195\n") == .e195)
        #expect(AircraftModelKind(icaoType: " e295\n") == .e195e2)
        for type in ["A19N", "A342", "A345", "A346",
                     "B788", "B78X", "Aircraft", ""] {
            #expect(AircraftModelKind(icaoType: type) == .genericJet)
        }
    }

    @MainActor @Test func importedAircraftPreviewsRenderBundledMeterScaleMeshes() async throws {
        let library = AircraftModelLibrary()
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.autoenablesDefaultLighting = true
        let variants: [(AircraftAppearance, String, Float, Int)] = [
            (.init(airframe: .a220100), "BCS1", 35.00, 27_526),
            (.init(airframe: .a220100, liveryID: "swiss"), "BCS1", 35.00, 27_526),
            (.init(airframe: .a220300), "BCS3", 38.70, 27_526),
            (.init(airframe: .a220300, liveryID: "lufthansa-city"), "BCS3", 38.70, 27_526),
            (.init(airframe: .a220300, liveryID: "swiss"), "BCS3", 38.70, 27_526),
            (.init(airframe: .a319100), "A319", 33.84, 55_554),
            (.init(airframe: .a319100, liveryID: "lufthansa"), "A319", 33.84, 55_554),
            (.init(airframe: .a319100, liveryID: "lufthansa-city"), "A319", 33.84, 55_554),
            (.init(airframe: .a319100, liveryID: "eurowings"), "A319", 33.84, 55_554),
            (.init(airframe: .a320200), "A320", 37.57, 37_078),
            (.init(airframe: .a320200, liveryID: "lufthansa"), "A320", 37.57, 37_078),
            (.init(airframe: .a320200, liveryID: "eurowings"), "A320", 37.57, 37_078),
            (.init(airframe: .a320200, liveryID: "swiss"), "A320", 37.57, 37_078),
            (.init(airframe: .a320200, liveryID: "austrian"), "A320", 37.57, 37_134),
            (.init(airframe: .a320neo, liveryID: "lufthansa"), "A20N", 37.57, 160_724),
            (.init(airframe: .a320neo), "A20N", 37.57, 160_724),
            (.init(airframe: .a320neo, liveryID: "lufthansa-city"), "A20N", 37.57, 160_724),
            (.init(airframe: .a320neo, liveryID: "eurowings"), "A20N", 37.57, 160_726),
            (.init(airframe: .a320neo, liveryID: "swiss"), "A20N", 37.57, 160_724),
            (.init(airframe: .a320neo, liveryID: "austrian"), "A20N", 37.57, 160_724),
            (.init(airframe: .a321), "A321", 44.51, 49_982),
            (.init(airframe: .a321, liveryID: "lufthansa"), "A321", 44.51, 49_982),
            (.init(airframe: .a321, liveryID: "eurowings"), "A321", 44.51, 49_982),
            (.init(airframe: .a321, liveryID: "swiss"), "A321", 44.51, 49_982),
            (.init(airframe: .a321, liveryID: "austrian"), "A321", 44.51, 55_839),
            (.init(airframe: .a321neo), "A21N", 44.51, 75_158),
            (.init(airframe: .a321neo, liveryID: "lufthansa"), "A21N", 44.51, 75_158),
            (.init(airframe: .a321neo, liveryID: "eurowings"), "A21N", 44.51, 75_158),
            (.init(airframe: .a321neo, liveryID: "swiss"), "A21N", 44.51, 75_158),
            (.init(airframe: .a330200), "A332", 58.82, 2_386),
            (.init(airframe: .a330200f), "A332", 58.82, 6_922),
            (.init(airframe: .a330300, liveryID: "lufthansa"), "A333", 63.66, 2_040),
            (.init(airframe: .a330300), "A333", 63.66, 2_040),
            (.init(airframe: .a330300, liveryID: "swiss"), "A333", 63.66, 2_040),
            (.init(airframe: .a330800neo), "A338", 58.36, 2_182),
            (.init(airframe: .a330900neo), "A339", 63.69, 1_910),
            (.init(airframe: .a340300, liveryID: "lufthansa"), "A343", 63.69, 26_369),
            (.init(airframe: .a340300), "A343", 63.69, 26_369),
            (.init(airframe: .a340300, liveryID: "swiss"), "A343", 63.69, 26_369),
            (.init(airframe: .a3501000), "A35K", 73.78, 60_343),
            (.init(airframe: .a3501000, liveryID: "lufthansa"), "A35K", 73.78, 60_343),
            (.init(airframe: .a350900, liveryID: "lufthansa"), "A359", 66.80, 60_882),
            (.init(airframe: .a350900), "A359", 66.80, 58_982),
            (.init(airframe: .a350900, liveryID: "swiss"), "A359", 66.80, 61_982),
            (.init(airframe: .a380, liveryID: "lufthansa-100"), "A388", 72.70, 6_658),
            (.init(airframe: .b737800), "B738", 39.50, 27_870),
            (.init(airframe: .b737800, liveryID: "ryanair"), "B738", 39.50, 27_870),
            (.init(airframe: .b737900), "B739", 42.11, 5_462),
            (.init(airframe: .b737Max8), "B38M", 39.50, 55_199),
            (.init(airframe: .b737Max8, liveryID: "eurowings"), "B38M", 39.50, 55_199),
            (.init(airframe: .b7378200), "B38M", 39.50, 144_405),
            (.init(airframe: .b7378200, liveryID: "ryanair"), "B38M", 39.50, 144_405),
            (.init(airframe: .b737Max9), "B39M", 42.11, 149_053),
            (.init(airframe: .b747400), "B744", 70.66, 129_774),
            (.init(airframe: .b747400, liveryID: "lufthansa"), "B744", 70.66, 129_774),
            (.init(airframe: .b7478, liveryID: "lufthansa"), "B748", 76.30, 9_527),
            (.init(airframe: .b7478, liveryID: "lufthansa-100"), "B748", 76.30, 9_527),
            (.init(airframe: .b7478), "B748", 76.30, 9_527),
            (.init(airframe: .b767300), "B763", 54.94, 73_478),
            (.init(airframe: .b767300, liveryID: "austrian"), "B763", 54.94, 81_534),
            (.init(airframe: .b777200er), "B772", 63.73, 35_748),
            (.init(airframe: .b777200er, liveryID: "austrian"), "B772", 63.73, 35_748),
            (.init(airframe: .b777300er), "B77W", 73.90, 35_451),
            (.init(airframe: .b777300er, liveryID: "swiss"), "B77W", 73.90, 35_451),
            (.init(airframe: .b777f), "B77L", 63.73, 35_748),
            (.init(airframe: .b7879, liveryID: "lufthansa"), "B789", 62.80, 164_170),
            (.init(airframe: .b7879), "B789", 62.80, 164_153),
            (.init(airframe: .b7879, liveryID: "austrian"), "B789", 62.80, 182_795),
            (.init(airframe: .e190), "E190", 36.24, 10_837),
            (.init(airframe: .e195), "E195", 38.66, 10_837),
            (.init(airframe: .e195, liveryID: "austrian"), "E195", 38.66, 10_837),
            (.init(airframe: .e195e2), "E295", 41.60, 10_190)
        ]
        for (appearance, icao, length, triangleCount) in variants {
            let store = TrackerStore(previewAircraft: appearance)
            let flight = try #require(store.selected?.flight)
            #expect(store.isPreview && store.isDemo && store.isFollowing)
            #expect(flight.aircraftType == icao)
            #expect(store.appearance(for: flight) == appearance)
            await store.run()
            #expect(store.lastUpdate == nil)

            let node = library.makeNode(for: store.appearance(for: flight))
            let bounds = node.boundingBox
            #expect(abs(bounds.max.z - bounds.min.z - length) < 0.05)
            #expect(abs(bounds.max.z + bounds.min.z) < 0.05)
            #expect(bounds.min.y < 0 && bounds.max.y > 0)
            if appearance.airframe == .a220100 {
                #expect(abs(bounds.max.x - bounds.min.x - 35.10) < 0.05)
            }
            if appearance.airframe == .a330200 || appearance.airframe == .a330200f {
                #expect(abs(bounds.max.x - bounds.min.x - 60.30) < 0.05)
            }
            if appearance.airframe == .a330800neo {
                #expect(abs(bounds.max.x - bounds.min.x - 64.00) < 0.05)
                #expect(abs(bounds.max.y - bounds.min.y - 17.39) < 0.05)
            }
            if appearance.airframe == .b737800 {
                #expect(abs(bounds.max.x - bounds.min.x - 35.80) < 0.05)
            }
            if appearance.airframe == .b737900 {
                #expect(abs(bounds.max.x - bounds.min.x - 35.80) < 0.05)
            }
            if appearance.airframe == .b7378200 {
                #expect(abs(bounds.max.x - bounds.min.x - 35.90) < 0.05)
            }
            if appearance.airframe == .b737Max9 {
                #expect(abs(bounds.max.x - bounds.min.x - 35.92) < 0.05)
            }
            if appearance.airframe == .b777200er {
                #expect(abs(bounds.max.x - bounds.min.x - 60.93) < 0.05)
            }
            if appearance.airframe == .b777f {
                #expect(abs(bounds.max.x - bounds.min.x - 64.80) < 0.05)
            }
            if appearance.airframe == .e190 || appearance.airframe == .e195 {
                #expect(abs(bounds.max.x - bounds.min.x - 28.72) < 0.05)
            }
            let expectsStaticGeometry = appearance.airframe == .b767300 || appearance.airframe == .e195e2
            if expectsStaticGeometry { #expect(node.animationKeys.isEmpty) }
            var meshes: [SCNGeometry] = []
            node.enumerateChildNodes { part, _ in
                if expectsStaticGeometry {
                    #expect(part.animationKeys.isEmpty)
                    #expect(part.skinner == nil)
                    #expect(part.morpher == nil)
                }
                if let geometry = part.geometry { meshes.append(geometry) }
            }
            let triangles = meshes.flatMap(\.elements).reduce(0) { $0 + $1.primitiveCount }
            #expect(triangles == triangleCount)
            #expect(meshes.contains { !$0.sources(for: .texcoord).isEmpty })
            #expect(meshes.flatMap(\.materials).allSatisfy { $0.diffuse.contents != nil })
            #expect(store.renderTracks(at: .now).contains { $0.flight.aircraftType == "B738" })

            // Exercise Metal texture creation as well as the USDZ importer.
            let scene = SCNScene()
            let camera = SCNNode()
            camera.camera = SCNCamera()
            camera.position = SCNVector3(34, 20, -38)
            camera.look(at: SCNVector3Zero)
            scene.rootNode.addChildNode(camera)
            scene.rootNode.addChildNode(node)
            renderer.scene = scene
            renderer.pointOfView = camera
            let image = renderer.snapshot(atTime: 0, with: CGSize(width: 240, height: 240), antialiasingMode: .none)
            #expect(image.cgImage != nil)
        }
    }

    @MainActor @Test func a320200LiveryDoesNotChangeTheWhiteAirframe() throws {
        let library = AircraftModelLibrary()
        let white = library.makeNode(for: .init(airframe: .a320200))
        let whiteGeometry = try #require(AircraftModelLibrary.airframeGeometry(in: white))
        let whitePaint = try #require(whiteGeometry.firstMaterial)
        let whiteTexture = try #require(whitePaint.diffuse.contents as? URL)

        let lufthansa = library.makeNode(for: .init(airframe: .a320200, liveryID: "lufthansa"))
        let lufthansaTexture = try #require(Bundle.main.url(forResource: "basecolor", withExtension: "png",
                                                            subdirectory: "Liveries/A320-200/lufthansa"))
        var paintedParts = 0
        lufthansa.enumerateChildNodes { part, _ in
            guard let geometry = part.geometry else { return }
            paintedParts += 1
            #expect(geometry.materials.allSatisfy { ($0.diffuse.contents as? URL) == lufthansaTexture })
        }
        #expect(paintedParts == 31)
        #expect((whiteGeometry.firstMaterial?.diffuse.contents as? URL) == whiteTexture)
        #expect(whiteTexture != lufthansaTexture)

        let repeatLufthansa = library.makeNode(for: .init(airframe: .a320200, liveryID: "lufthansa"))
        #expect(AircraftModelLibrary.airframeGeometry(in: lufthansa) === AircraftModelLibrary.airframeGeometry(in: repeatLufthansa))
    }

    @MainActor @Test func a321LufthansaPaintPreservesTheWhiteMaterials() throws {
        let library = AircraftModelLibrary()
        let white = library.makeNode(for: .init(airframe: .a321))
        let whitePaint = try #require(AircraftModelLibrary.airframeGeometry(in: white)?.firstMaterial)
        let whiteTexture = try #require(whitePaint.diffuse.contents as? URL)
        let whiteRoughness = try #require(whitePaint.roughness.contents as? NSNumber)

        let lufthansa = library.makeNode(for: .init(airframe: .a321, liveryID: "lufthansa"))
        let lufthansaPaint = try #require(AircraftModelLibrary.airframeGeometry(in: lufthansa)?.firstMaterial)
        let lufthansaTexture = try #require(Bundle.main.url(forResource: "texture-0", withExtension: "png",
                                                            subdirectory: "Liveries/A321/lufthansa"))
        let lufthansaRoughness = try #require(lufthansaPaint.roughness.contents as? NSNumber)
        #expect(lufthansaPaint !== whitePaint)
        #expect((lufthansaPaint.diffuse.contents as? URL) == lufthansaTexture)
        #expect((lufthansaPaint.emission.contents as? URL) == lufthansaTexture)
        #expect(abs(lufthansaRoughness.doubleValue - 0.11374088) < 0.000001)
        #expect((lufthansaPaint.normal.contents as? URL) == (whitePaint.normal.contents as? URL))

        let retained = try #require(AircraftModelLibrary.airframeGeometry(in: white)?.firstMaterial)
        #expect((retained.diffuse.contents as? URL) == whiteTexture)
        #expect((retained.roughness.contents as? NSNumber) == whiteRoughness)
        #expect((retained.emission.contents as? URL) == nil)
    }

    @MainActor @Test func a319LufthansaUsesSeparateRearDoorPaint() throws {
        let library = AircraftModelLibrary()
        func paintTextures(in airframe: SCNNode) -> [String: URL] {
            var textures: [String: URL] = [:]
            airframe.enumerateChildNodes { part, _ in
                for material in part.geometry?.materials ?? [] {
                    guard let name = material.name, let url = material.diffuse.contents as? URL else { continue }
                    textures[name] = url
                }
            }
            return textures
        }

        let white = library.makeNode(for: .init(airframe: .a319100))
        let whiteTextures = paintTextures(in: white)
        #expect(Set(whiteTextures.keys) == Set(["M0", "M1"]))
        #expect(Set(whiteTextures.values).count == 1)

        let folder = "Liveries/A319-100/lufthansa"
        let body = try #require(Bundle.main.url(forResource: "basecolor", withExtension: "png", subdirectory: folder))
        let doors = try #require(Bundle.main.url(forResource: "rear-doors-basecolor", withExtension: "png", subdirectory: folder))
        let lufthansa = library.makeNode(for: .init(airframe: .a319100, liveryID: "lufthansa"))
        #expect(paintTextures(in: lufthansa) == ["M0": body, "M1": doors])
        #expect(paintTextures(in: white) == whiteTextures)
    }

    @MainActor @Test func paintAtlasOverridesLeaveTheWhiteMaterialsIntact() throws {
        let library = AircraftModelLibrary()
        func check(airframe: AircraftModelKind, folder: String,
                   fileName: String = "basecolor", fileExtension: String = "png",
                   materialName: String? = nil, liveryID: String = "lufthansa") throws {
            func paint(on node: SCNNode) -> SCNMaterial? {
                guard let materialName else {
                    return AircraftModelLibrary.airframeGeometry(in: node)?.firstMaterial
                }
                var result: SCNMaterial?
                node.enumerateChildNodes { part, stop in
                    result = part.geometry?.materials.first { $0.name == materialName }
                    if result != nil { stop.pointee = true }
                }
                return result
            }
            let white = library.makeNode(for: .init(airframe: airframe))
            let whitePaint = try #require(paint(on: white))
            let whiteDiffuse = try #require(whitePaint.diffuse.contents as? NSObject)

            let painted = library.makeNode(for: .init(airframe: airframe, liveryID: liveryID))
            let liveryPaint = try #require(paint(on: painted))
            let liveryTexture = try #require(Bundle.main.url(forResource: fileName, withExtension: fileExtension,
                                                             subdirectory: folder))
            #expect(liveryPaint !== whitePaint)
            #expect((liveryPaint.diffuse.contents as? URL) == liveryTexture)
            #expect((paint(on: white)?.diffuse.contents as? NSObject) == whiteDiffuse)
        }

        try check(airframe: .a321neo, folder: "Liveries/A321neo/lufthansa", fileName: "texture-0")
        try check(airframe: .a330300, folder: "Liveries/A330-300/lufthansa")
        try check(airframe: .a3501000, folder: "Liveries/A350-1000/lufthansa")
        try check(airframe: .b747400, folder: "Liveries/B747-400/lufthansa", fileName: "texture-8",
                  fileExtension: "jpg", materialName: "M9")
        try check(airframe: .b7478, folder: "Liveries/B747-8/lufthansa", fileExtension: "jpg")
        try check(airframe: .b7478, folder: "Liveries/B747-8/lufthansa-100", fileExtension: "jpg",
                  materialName: "M0", liveryID: "lufthansa-100")
        for (slot, atlas) in [("M0", "texture-0"), ("M1", "texture-1"), ("M2", "texture-0"), ("M3", "texture-3")] {
            try check(airframe: .a380, folder: "Liveries/A380/lufthansa-100", fileName: atlas,
                      fileExtension: "jpg", materialName: slot, liveryID: "lufthansa-100")
        }
        try check(airframe: .a319100, folder: "Liveries/A319-100/lufthansa-city", materialName: "M0", liveryID: "lufthansa-city")
        try check(airframe: .a319100, folder: "Liveries/A319-100/lufthansa-city", fileName: "rear-doors-basecolor", materialName: "M1", liveryID: "lufthansa-city")
        try check(airframe: .a220300, folder: "Liveries/A220-300/lufthansa-city", materialName: "M1", liveryID: "lufthansa-city")
        try check(airframe: .a220300, folder: "Liveries/A220-300/lufthansa-city", materialName: "M6", liveryID: "lufthansa-city")
        try check(airframe: .a320neo, folder: "Liveries/A320neo/lufthansa-city", materialName: "M68", liveryID: "lufthansa-city")
        for airframe: AircraftModelKind in [.a319100, .a320200, .a321, .a321neo] {
            try check(airframe: airframe, folder: "Liveries/\(airframe.rawValue)/eurowings",
                      fileName: "paint-0", materialName: "M0", liveryID: "eurowings")
        }
        try check(airframe: .a319100, folder: "Liveries/A319-100/eurowings", fileName: "paint-1",
                  materialName: "M1", liveryID: "eurowings")
        try check(airframe: .a320neo, folder: "Liveries/A320neo/eurowings",
                  materialName: "M68", liveryID: "eurowings")
        for slot in ["M12", "M19"] {
            try check(airframe: .b737Max8, folder: "Liveries/B737-MAX-8/eurowings",
                      materialName: slot, liveryID: "eurowings")
        }
        try check(airframe: .b737800, folder: "Liveries/B737-800/ryanair",
                  fileExtension: "jpg", materialName: "M0", liveryID: "ryanair")
        try check(airframe: .b737800, folder: "Liveries/B737-800/sunexpress",
                  fileExtension: "jpg", materialName: "M0", liveryID: "sunexpress")
        for slot in ["M12", "M19"] {
            try check(airframe: .b737Max8, folder: "Liveries/B737-MAX-8/sunexpress",
                      materialName: slot, liveryID: "sunexpress")
            try check(airframe: .b737Max8, folder: "Liveries/B737-MAX-8/tuifly",
                      materialName: slot, liveryID: "tuifly")
        }
        try check(airframe: .b737800, folder: "Liveries/B737-800/tuifly",
                  fileExtension: "jpg", materialName: "M0", liveryID: "tuifly")
        for (slot, atlas) in [("M1", "fuselage"), ("M2", "airframe-details"), ("M9", "winglets"), ("M11", "nacelles")] {
            try check(airframe: .b7378200, folder: "Liveries/B737-8200/ryanair", fileName: atlas,
                      fileExtension: "jpg", materialName: slot, liveryID: "ryanair")
        }
        let condorAtlases: [(AircraftModelKind, String, String)] = [
            (.a320200, "M0", "paint-0"), (.a320neo, "M68", "stripes"), (.a321, "M0", "paint-0"),
            (.a321neo, "M14", "paint-14"), (.a330900neo, "M2", "paint-2")
        ]
        for (airframe, slot, atlas) in condorAtlases {
            try check(airframe: airframe, folder: "Liveries/\(airframe.rawValue)/condor", fileName: atlas,
                      materialName: slot, liveryID: "condor")
        }
        let wizzAirAtlases: [(AircraftModelKind, String, String)] = [
            (.a320200, "M0", "paint-0"), (.a320neo, "M68", "basecolor"),
            (.a321, "M0", "paint-0"), (.a321neo, "M14", "paint-14")
        ]
        for (airframe, slot, atlas) in wizzAirAtlases {
            try check(airframe: airframe, folder: "Liveries/\(airframe.rawValue)/wizz-air", fileName: atlas,
                      materialName: slot, liveryID: "wizz-air")
        }
        let easyJetAtlases: [(AircraftModelKind, String, String)] = [
            (.a319100, "M0", "paint-0"), (.a320200, "M0", "paint-0"),
            (.a320neo, "M68", "basecolor"), (.a321neo, "M14", "paint-14")
        ]
        for (airframe, slot, atlas) in easyJetAtlases {
            try check(airframe: airframe, folder: "Liveries/\(airframe.rawValue)/easyjet", fileName: atlas,
                      materialName: slot, liveryID: "easyjet")
        }
        let pegasusAtlases: [(AircraftModelKind, String, String, String)] = [
            (.a320200, "M0", "paint-0", "png"), (.a320neo, "M68", "basecolor", "png"),
            (.a321neo, "M18", "paint-18", "png"), (.b737800, "M0", "basecolor", "jpg")
        ]
        for (airframe, slot, atlas, ext) in pegasusAtlases {
            try check(airframe: airframe, folder: "Liveries/\(airframe.rawValue)/pegasus-airlines",
                      fileName: atlas, fileExtension: ext, materialName: slot, liveryID: "pegasus-airlines")
        }
        let swissAtlases: [(AircraftModelKind, String, String, String)] = [
            (.a220100, "M1", "basecolor", "png"),
            (.a220300, "M1", "basecolor", "png"),
            (.a320200, "M0", "paint-0", "png"),
            (.a320neo, "M68", "basecolor", "png"),
            (.a321, "M12", "paint-12", "png"),
            (.a321neo, "M14", "paint-14", "png"),
            (.a330300, "M0", "paint-0", "png"),
            (.a340300, "M1", "paint-1", "jpg"),
            (.b777300er, "M2", "paint-2", "jpg")
        ]
        for (airframe, slot, filename, ext) in swissAtlases {
            try check(airframe: airframe, folder: "Liveries/\(airframe.rawValue)/swiss",
                      fileName: filename, fileExtension: ext, materialName: slot, liveryID: "swiss")
        }
        let austrianAtlases: [(AircraftModelKind, String, String, String)] = [
            (.a320200, "M0", "paint-0", "png"),
            (.a320neo, "M68", "basecolor", "png"),
            (.a321, "M15", "paint-15", "png"),
            (.b777200er, "M2", "paint-2", "jpg"),
            (.e195, "M0", "paint-0", "jpg")
        ]
        for (airframe, slot, filename, ext) in austrianAtlases {
            try check(airframe: airframe, folder: "Liveries/\(airframe.rawValue)/austrian",
                      fileName: filename, fileExtension: ext, materialName: slot, liveryID: "austrian")
        }
        let brusselsAtlases: [(AircraftModelKind, String, String)] = [
            (.a319100, "M0", "paint-0"),
            (.a319100, "M1", "paint-1"),
            (.a320200, "M0", "paint-0"),
            (.a320neo, "M68", "basecolor"),
            (.a330300, "M0", "paint-0")
        ]
        for (airframe, slot, filename) in brusselsAtlases {
            try check(airframe: airframe, folder: "Liveries/\(airframe.rawValue)/brussels-airlines",
                      fileName: filename, materialName: slot, liveryID: "brussels-airlines")
        }
    }

    @MainActor @Test func a340300LufthansaReplacesTheFuselageAtlasAndKeepsTheWingAtlas() throws {
        let library = AircraftModelLibrary()
        func materials(in airframe: SCNNode) -> [String: SCNMaterial] {
            var result: [String: SCNMaterial] = [:]
            airframe.enumerateChildNodes { part, _ in
                for material in part.geometry?.materials ?? [] {
                    if let name = material.name { result[name] = material }
                }
            }
            return result
        }

        let whiteAppearance = AircraftAppearance(airframe: .a340300)
        let lufthansaAppearance = AircraftAppearance(airframe: .a340300, liveryID: "lufthansa")
        #expect(whiteAppearance.displayName() == "A340-300 · White")
        #expect(lufthansaAppearance.displayName() == "A340-300 · Lufthansa")
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a340-300-white"]) == whiteAppearance)
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a340-white"]) == whiteAppearance)
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a340-300-lufthansa"]) == lufthansaAppearance)
        #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--a340-lufthansa"]) == lufthansaAppearance)
        let white = library.makeNode(for: whiteAppearance)
        let whiteMaterials = materials(in: white)
        let wing = try #require(whiteMaterials["M0"])
        let whiteAtlas = try #require(wing.diffuse.contents as? URL)
        let lufthansaAtlas = try #require(Bundle.main.url(forResource: "basecolor", withExtension: "jpg",
                                                          subdirectory: "Liveries/A340-300/lufthansa"))
        let lufthansa = materials(in: library.makeNode(for: lufthansaAppearance))
        #expect(lufthansa["M0"] === wing)
        #expect((lufthansa["M1"]?.diffuse.contents as? URL) == lufthansaAtlas)
        #expect((materials(in: white)["M1"]?.diffuse.contents as? URL) == whiteAtlas)
    }

    @MainActor @Test func a350900LufthansaAddsDecalsAndRestoresTheNavyPanelFinish() throws {
        let library = AircraftModelLibrary()
        func materials(in airframe: SCNNode) -> [String: SCNMaterial] {
            var result: [String: SCNMaterial] = [:]
            airframe.enumerateChildNodes { part, _ in
                for material in part.geometry?.materials ?? [] {
                    if let name = material.name { result[name] = material }
                }
            }
            return result
        }

        let whiteNode = library.makeNode(for: .init(airframe: .a350900))
        let lufthansa = materials(in: library.makeNode(for: .init(airframe: .a350900, liveryID: "lufthansa")))
        let white = materials(in: whiteNode)
        for decal in ["M5", "M6", "M26"] {
            #expect(lufthansa[decal] != nil)
            #expect(white[decal] == nil)
        }

        let metallicFuselage = try #require(lufthansa["M4"]?.metalness.contents as? NSNumber)
        let paintedTail = try #require(lufthansa["M23"]?.metalness.contents as? NSNumber)
        let whiteFuselage = try #require(white["M4"]?.metalness.contents as? NSNumber)
        let roughness = try #require(lufthansa["M4"]?.roughness.contents as? NSNumber)
        #expect(abs(metallicFuselage.doubleValue - 0.2) < 0.000001)
        #expect(paintedTail.doubleValue == 0)
        #expect(whiteFuselage.doubleValue == 0)
        #expect(abs(roughness.doubleValue - 0.2) < 0.000001)
    }

    @MainActor @Test func lufthansaCentenaryPaintLoadsInPreviewsAndOnTheMap() throws {
        #expect(LiveryCatalog.bundled.entry(for: .init(airframe: .a320200, liveryID: "lufthansa-100")) == nil)
        let airframes: [AircraftModelKind] = [.a320neo, .a350900, .a3501000, .b7879]
        for resolution in [AircraftModelLibrary.TextureResolution.original, .map] {
            let library = AircraftModelLibrary(textureResolution: resolution)
            for airframe in airframes {
                let appearance = AircraftAppearance(airframe: airframe, liveryID: "lufthansa-100")
                #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--\(appearance.id)"]) == appearance)
                let white = library.makeNode(for: .init(airframe: airframe))
                let painted = library.makeNode(for: appearance)
                // A missing texture or material causes a fallback to the white airframe without decals.
                #expect(painted.childNodes.count == white.childNodes.count + 1, "\(appearance.id)")
                let decals = try #require(painted.childNodes.last)
                #expect(AircraftModelLibrary.airframeGeometry(in: decals) != nil)
                let base = try #require(AircraftModelLibrary.airframeGeometry(in: white))
                let variant = try #require(AircraftModelLibrary.airframeGeometry(in: painted))
                #expect(base.sources(for: .vertex).first?.data == variant.sources(for: .vertex).first?.data)
            }
        }
    }

    @MainActor @Test func turkishLiveriesLoadDecalsOverTheSharedAirframes() throws {
        let passengerAirframes: [AircraftModelKind] = [
            .a319100, .a320200, .a321, .a321neo, .a330200, .a330300, .a350900,
            .b737800, .b737900, .b737Max8, .b737Max9, .b777300er, .b7879
        ]
        let expected = passengerAirframes.map { AircraftAppearance(airframe: $0, liveryID: "turkish-airlines") }
            + [AircraftModelKind.a330200f, .b777f].map { AircraftAppearance(airframe: $0, liveryID: "turkish-cargo") }
        let entries = LiveryCatalog.bundled.entries.filter { $0.id == "turkish-airlines" || $0.id == "turkish-cargo" }
        #expect(Set(entries.map(\.appearance)) == Set(expected))
        for appearance in expected {
            #expect(DemoFlights.appearance(forLaunchArguments: ["--demo", "--\(appearance.id)"]) == appearance)
            let library = AircraftModelLibrary()
            let white = library.makeNode(for: .init(airframe: appearance.airframe))
            let painted = library.makeNode(for: appearance)
            let whiteGeometry = try #require(AircraftModelLibrary.airframeGeometry(in: white))
            #expect(AircraftModelLibrary.airframeGeometry(in: painted) === whiteGeometry)
            #expect(painted.childNodes.count == white.childNodes.count + 1, "\(appearance.id)")
            let decals = try #require(painted.childNodes.last)
            #expect(AircraftModelLibrary.airframeGeometry(in: decals) != nil)
        }
    }

    @Test func appBundlesOneAirframeForModelsWithSeparateLiveries() {
        let assets = Bundle.main.urls(forResourcesWithExtension: "usdz", subdirectory: nil) ?? []
        let airframes = ["A319-100", "A320-200", "A320neo", "A321", "A321neo", "A330-300", "A340-300",
                         "A350-900", "A350-1000", "A380", "B747-400", "B747-8", "B777-300ER", "B787-9"]
        for airframe in airframes {
            let models = assets.map(\.lastPathComponent).filter {
                $0 == "\(airframe).usdz" || $0.hasPrefix("\(airframe)-")
            }
            #expect(models == ["\(airframe).usdz"])
        }
        #expect(!assets.contains { $0.lastPathComponent == "A330.usdz" })
    }

    @MainActor @Test func lufthansaRestoresTheNavyPaintOnSharedMeshes() throws {
        let library = AircraftModelLibrary()
        func navyPanel(in airframe: SCNNode, named slot: String) -> SCNMaterial? {
            var panel: SCNMaterial?
            airframe.enumerateChildNodes { part, _ in
                if let material = part.geometry?.materials.first(where: { $0.name == slot }) { panel = material }
            }
            return panel
        }

        func colorComponents(of paint: Any?) throws -> [CGFloat] {
            let paint = try #require(paint)
            let color: CGColor
            if let uiColor = paint as? UIColor {
                color = uiColor.cgColor
            } else {
                try #require(CFGetTypeID(paint as AnyObject) == CGColor.typeID)
                color = paint as! CGColor
            }
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let srgb = try #require(color.converted(to: space, intent: .defaultIntent, options: nil))
            let components = try #require(srgb.components)
            try #require(components.count == 4)
            return Array(components.prefix(3))
        }

        let neoWhite = library.makeNode(for: .init(airframe: .a320neo))
        let neoWhiteTexture = try #require(navyPanel(in: neoWhite, named: "M70")?.diffuse.contents as? URL)
        let neoLufthansa = library.makeNode(for: .init(airframe: .a320neo, liveryID: "lufthansa"))
        let neoColor = try colorComponents(of: navyPanel(in: neoLufthansa, named: "M70")?.diffuse.contents)
        let deepBlue: [CGFloat] = [5 / 255, 22 / 255, 77 / 255]
        #expect(zip(neoColor, deepBlue).allSatisfy { abs($0 - $1) < 0.0001 })
        #expect((navyPanel(in: neoWhite, named: "M70")?.diffuse.contents as? URL) == neoWhiteTexture)

        let dreamlinerWhite = library.makeNode(for: .init(airframe: .b7879))
        let dreamlinerLufthansa = library.makeNode(for: .init(airframe: .b7879, liveryID: "lufthansa"))
        let dreamlinerColor = try colorComponents(of: navyPanel(in: dreamlinerLufthansa, named: "M90")?.diffuse.contents)
        let whiteColor = try colorComponents(of: navyPanel(in: dreamlinerWhite, named: "M90")?.diffuse.contents)
        #expect(zip(dreamlinerColor, deepBlue).allSatisfy { abs($0 - $1) < 0.0001 })
        #expect(whiteColor.allSatisfy { abs($0 - 1) < 0.0001 })

        let a350Lufthansa = library.makeNode(for: .init(airframe: .a350900, liveryID: "lufthansa"))
        for slot in ["M4", "M23"] {
            let color = try colorComponents(of: navyPanel(in: a350Lufthansa, named: slot)?.diffuse.contents)
            #expect(zip(color, deepBlue).allSatisfy { abs($0 - $1) < 0.0001 })
        }
    }
}
