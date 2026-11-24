import Foundation

struct GeoPoint: Sendable, Equatable {
    var latitude: Double
    var longitude: Double

    func destination(meters: Double, bearing: Double) -> GeoPoint {
        let distance = meters / 6_371_000
        let course = bearing.radians
        let lat = latitude.radians
        let lon = longitude.radians
        let nextLat = asin(sin(lat) * cos(distance) + cos(lat) * sin(distance) * cos(course))
        let nextLon = lon + atan2(sin(course) * sin(distance) * cos(lat), cos(distance) - sin(lat) * sin(nextLat))
        return GeoPoint(latitude: nextLat.degrees, longitude: (nextLon.degrees + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    func distance(to point: GeoPoint) -> Double {
        let halfLatitude = sin((point.latitude - latitude).radians / 2)
        let halfLongitude = sin(longitude.angleDelta(to: point.longitude).radians / 2)
        let a = halfLatitude * halfLatitude
            + cos(latitude.radians) * cos(point.latitude.radians) * halfLongitude * halfLongitude
        return 2 * 6_371_000 * asin(sqrt(min(1, max(0, a))))
    }

    static let frankfurt = GeoPoint(latitude: 50.05, longitude: 8.57)
}

extension Double {
    var radians: Double { self * .pi / 180 }
    var degrees: Double { self * 180 / .pi }
    var wrappedHeading: Double { (self.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
    func angleDelta(to other: Double) -> Double { (other - self + 540).truncatingRemainder(dividingBy: 360) - 180 }
    fileprivate var smoothStep: Double { self * self * (3 - 2 * self) }
}

enum EmergencyStatus: String, Sendable {
    case none, general, lifeguard, minfuel, nordo, unlawful, downed, reserved, unknown
}

struct Flight: Identifiable, Sendable {
    let id: String
    var callsign: String
    var registration: String
    var aircraftType: String
    var position: GeoPoint
    var altitudeMeters: Double
    var geometricAltitude: Bool
    var speedKnots: Double
    var track: Double
    var trueHeading: Double?
    var roll: Double?
    var trackRate: Double?
    var verticalRate: Double // feet/minute
    var trueAirspeed: Double?
    var observedAt: Date
    var onGround: Bool
    var hasTrack = true
    var hasVerticalRate = true
    var squawk: String? = nil
    var emergencyStatus: EmergencyStatus? = nil

    func hasLivePosition(at date: Date) -> Bool {
        date.timeIntervalSince(observedAt) < 120
    }

    var pitchEstimate: Double {
        guard !onGround, speedKnots > 30 else { return 0 }
        let horizontalSpeed = (trueAirspeed ?? speedKnots) * 0.514444
        return atan2(verticalRate * 0.00508, horizontalSpeed).degrees
    }

    var rollEstimate: Double {
        if let roll { return (roll + 540).truncatingRemainder(dividingBy: 360) - 180 }
        guard !onGround, let trackRate else { return 0 }
        return min(35, max(-35, atan(speedKnots * 0.514444 * trackRate.radians / 9.80665).degrees))
    }
}

struct FlightPose: Sendable {
    var position: GeoPoint
    var altitude: Double
    var heading: Double
    var pitch: Double
    var roll: Double
    var track: Double
}

/// Predict motion from a sparse observation, then ease corrections without teleporting.
struct FlightTrack: Sendable, Identifiable {
    var id: String { flight.id }
    let flight: Flight
    let mapIcon: AircraftMapIcon
    let appearance: AircraftAppearance
    var correctionFrom: FlightPose?
    var receivedAt: Date
    var correctionDuration: TimeInterval

    init(flight: Flight, correctionFrom: FlightPose? = nil, receivedAt: Date,
         correctionDuration: TimeInterval = 8, appearance: AircraftAppearance? = nil) {
        self.flight = flight
        mapIcon = AircraftMapIcon(icaoType: flight.aircraftType)
        self.appearance = appearance ?? LiveryCatalog.bundled.liveAppearance(for: flight)
        self.correctionFrom = correctionFrom
        self.receivedAt = receivedAt
        self.correctionDuration = correctionDuration
    }

    func pose(at date: Date) -> FlightPose {
        // Never extrapolate indefinitely after a connection failure.
        let elapsed = min(90, max(0, date.timeIntervalSince(flight.observedAt)))
        let turnTime = min(15, elapsed)
        let rate = min(3, max(-3, flight.trackRate ?? 0))
        let distancePerSecond = flight.speedKnots * 0.514444
        var point = flight.position
        // Integrate the first 15 seconds of a reported turn; don't predict a minute-long circle.
        let steps = max(1, Int(ceil(turnTime)))
        for step in 0..<steps {
            let dt = turnTime / Double(steps)
            point = point.destination(meters: distancePerSecond * dt, bearing: flight.track + rate * (Double(step) + 0.5) * dt)
        }
        let course = (flight.track + rate * turnTime).wrappedHeading
        point = point.destination(meters: distancePerSecond * (elapsed - turnTime), bearing: course)
        var pose = FlightPose(
            position: point,
            altitude: flight.onGround ? 0 : max(0, flight.altitudeMeters + flight.verticalRate * 0.00508 * elapsed),
            heading: ((flight.trueHeading ?? flight.track) + rate * turnTime).wrappedHeading,
            pitch: flight.pitchEstimate,
            roll: flight.rollEstimate,
            track: course
        )
        if let old = correctionFrom {
            let duration = max(0.01, correctionDuration)
            let correctionElapsed = min(duration, max(0, date.timeIntervalSince(receivedAt)))
            let blend = (correctionElapsed / duration).smoothStep
            // Advance the old pose too, so the correction doesn't bring motion to a halt.
            let oldPoint = old.position.destination(meters: distancePerSecond * correctionElapsed, bearing: old.track)
            pose.position.latitude = oldPoint.latitude + (pose.position.latitude - oldPoint.latitude) * blend
            pose.position.longitude = oldPoint.longitude + oldPoint.longitude.angleDelta(to: pose.position.longitude) * blend
            let oldAltitude = max(0, old.altitude + tan(old.pitch.radians) * distancePerSecond * correctionElapsed)
            pose.altitude = oldAltitude + (pose.altitude - oldAltitude) * blend
            pose.heading = (old.heading + old.heading.angleDelta(to: pose.heading) * blend).wrappedHeading
            pose.pitch = old.pitch + (pose.pitch - old.pitch) * blend
            pose.roll = old.roll + (pose.roll - old.roll) * blend
        }
        return pose
    }
}

struct ADSBResponse: Decodable, Sendable {
    let ac: [AircraftRecord]
    let now: Double

    var timestamp: Date { Date(timeIntervalSince1970: now > 10_000_000_000 ? now / 1000 : now) }

    func flights() -> [Flight] { ac.compactMap { $0.flight(timestamp: timestamp) } }
}

struct FlightTrail: Sendable, Equatable {
    struct Vertex: Sendable, Equatable {
        let position: GeoPoint
        let altitudeMeters: Double?

        func interpolated(to end: Vertex, fraction: Double, longitude: Double) -> Vertex {
            let latitude = position.latitude + (end.position.latitude - position.latitude) * fraction
            let altitude: Double?
            if let start = altitudeMeters, let finish = end.altitudeMeters {
                altitude = start + (finish - start) * fraction
            } else {
                altitude = nil
            }
            return Vertex(position: GeoPoint(latitude: latitude, longitude: longitude), altitudeMeters: altitude)
        }
    }

    struct Transition: Sendable, Equatable {
        let startedAt: Date
        let duration: TimeInterval

        func blend(at date: Date) -> Double {
            min(1, max(0, date.timeIntervalSince(startedAt) / max(0.01, duration))).smoothStep
        }
    }

    struct Point: Sendable, Equatable {
        let position: GeoPoint
        let observedAt: Date
        var altitudeMeters: Double?
        var startsSegment = false
        var transition: Transition?

        var vertex: Vertex { Vertex(position: position, altitudeMeters: altitudeMeters) }
    }

    struct Tip {
        let start: Vertex?
        let lastFix: Vertex
    }

    private(set) var points: [Point] = []

    var segments: [[Vertex]] { segments(in: points[...]) }
    var historySegments: [[Vertex]] { segments(in: points.dropLast()) }

    private func segments(in points: ArraySlice<Point>) -> [[Vertex]] {
        var segments: [[Vertex]] = []
        var segment: [Vertex] = []
        for point in points {
            if point.startsSegment {
                if segment.count > 1 { segments.append(segment) }
                segment = []
            }
            if segment.last?.position == point.position {
                segment[segment.count - 1] = point.vertex
            } else {
                segment.append(point.vertex)
            }
        }
        if segment.count > 1 { segments.append(segment) }
        return segments
    }

    mutating func append(_ point: Point) {
        var point = point
        if let last = points.last {
            let gap = point.observedAt.timeIntervalSince(last.observedAt)
            guard gap > 0 else { return }
            point.startsSegment = point.startsSegment || gap > 120
        }
        points.append(point)
    }

    mutating func append(_ flight: Flight, transition: Transition? = nil) {
        append(Point(position: flight.position, observedAt: flight.observedAt,
                     altitudeMeters: flight.altitudeMeters, transition: transition))
    }

    func tip(at date: Date) -> Tip? {
        guard let last = points.last else { return nil }
        let start = last.startsSegment ? nil : points.dropLast().last?.vertex
        let blend = last.transition?.blend(at: date) ?? 1
        guard blend < 1 else { return Tip(start: start, lastFix: last.vertex) }
        // After a coverage gap, wait for the aircraft to reach the new fix.
        guard let start else { return nil }
        if blend == 0 { return Tip(start: start, lastFix: start) }
        let longitude = start.position.longitude + start.position.longitude.angleDelta(to: last.position.longitude) * blend
        let wrappedLongitude = (longitude + 180).wrappedHeading - 180
        return Tip(start: start, lastFix: start.interpolated(to: last.vertex, fraction: blend, longitude: wrappedLongitude))
    }
}

struct ADSBTrace: Decodable, Sendable {
    let icao: String
    let timestamp: Double
    private let trace: [Row]

    var latestObservation: Date? {
        trace.lazy.compactMap(\.sample?.offset).max().map { Date(timeIntervalSince1970: timestamp + $0) }
    }

    private typealias Observation = (date: Date, sample: Row.Sample)

    func trail(through observation: Date, continuingWith recent: ADSBTrace? = nil) -> FlightTrail {
        var rows = observations(through: observation)
        if let recent, recent.icao.caseInsensitiveCompare(icao) == .orderedSame {
            // Trace files use different reference times and round offsets to centiseconds.
            let cutoff = rows.last?.date.addingTimeInterval(0.01) ?? .distantPast
            rows.append(contentsOf: recent.observations(through: observation).filter { $0.date > cutoff })
        }
        let first = rows.lastIndex { $0.sample.flags & 2 != 0 } ?? departureIndex(in: rows) ?? rows.startIndex
        var trail = FlightTrail()
        for row in rows[first...] {
            trail.append(FlightTrail.Point(position: row.sample.position,
                                           observedAt: row.date,
                                           altitudeMeters: row.sample.altitudeMeters,
                                           startsSegment: row.sample.flags & 1 != 0))
        }
        return trail
    }

    private func observations(through observation: Date) -> [Observation] {
        let latestOffset = observation.timeIntervalSince1970 - timestamp
        return trace.lazy.compactMap(\.sample).filter { $0.offset <= latestOffset }
            .sorted { $0.offset < $1.offset }
            .map { (Date(timeIntervalSince1970: timestamp + $0.offset), $0) }
    }

    private func departureIndex(in rows: [Observation]) -> Int? {
        guard let airborne = rows.lastIndex(where: { !$0.sample.onGround && $0.sample.altitudeMeters != nil }),
              var ground = rows[..<airborne].lastIndex(where: { $0.sample.onGround }) else { return nil }
        while ground > 0, rows[ground - 1].sample.onGround,
              rows[ground].date.timeIntervalSince(rows[ground - 1].date) <= 120 {
            ground -= 1
        }
        return ground
    }

    private struct Row: Decodable, Sendable {
        struct Sample: Sendable {
            let offset: Double
            let position: GeoPoint
            let altitudeMeters: Double?
            let onGround: Bool
            let flags: Int
        }

        let sample: Sample?

        init(from decoder: any Decoder) throws {
            guard var values = try? decoder.unkeyedContainer(),
                  let offset = try? values.decode(Double.self), offset.isFinite, offset >= 0,
                  let latitude = try? values.decode(Double.self), (-90...90).contains(latitude),
                  let longitude = try? values.decode(Double.self), (-180...180).contains(longitude) else {
                sample = nil
                return
            }
            let altitude = try? values.superDecoder().singleValueContainer()
            let onGround = (try? altitude?.decode(String.self)) == "ground"
            let reportedFeet = try? altitude?.decode(Double.self)
            for _ in 0..<2 { _ = try? values.superDecoder() } // Speed and track.
            let flags = (try? values.decode(Int.self)) ?? 0
            for _ in 0..<3 { _ = try? values.superDecoder() } // Vertical rate, details and source.
            let geometricFeet = try? values.decode(Double.self)
            let feet = onGround ? 0 : geometricFeet ?? reportedFeet
            sample = Sample(offset: offset, position: GeoPoint(latitude: latitude, longitude: longitude),
                            altitudeMeters: feet.map { max(0, $0) * 0.3048 }, onGround: onGround, flags: flags)
        }
    }
}

/// Optional telemetry is intentionally tolerant: one malformed field mustn't discard a region.
struct AircraftRecord: Decodable, Sendable {
    let hex: String?
    let callsign: String?
    let registration: String?
    let aircraftType: String?
    let latitude: Double?
    let longitude: Double?
    let barometricAltitude: Double?
    let geometricAltitude: Double?
    let speed: Double?
    let track: Double?
    let heading: Double?
    let roll: Double?
    let trackRate: Double?
    let verticalRate: Double?
    let airspeed: Double?
    let seenPosition: Double?
    let onGround: Bool
    let squawk: String?
    let emergencyStatus: EmergencyStatus?

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        func number(_ key: String) -> Double? {
            let k = Key(stringValue: key)
            if let n = try? c.decode(Double.self, forKey: k), n.isFinite { return n }
            if let s = try? c.decode(String.self, forKey: k), let n = Double(s), n.isFinite { return n }
            return nil
        }
        func string(_ key: String) -> String? { try? c.decode(String.self, forKey: Key(stringValue: key)) }
        hex = string("hex")
        callsign = string("flight")?.trimmingCharacters(in: .whitespacesAndNewlines)
        registration = string("r")
        aircraftType = string("t")
        latitude = number("lat")
        longitude = number("lon")
        barometricAltitude = number("alt_baro")
        geometricAltitude = number("alt_geom")
        speed = number("gs")
        track = number("track")
        heading = number("true_heading") // Magnetic heading isn't interchangeable with true north.
        roll = number("roll")
        trackRate = number("track_rate")
        verticalRate = number("geom_rate") ?? number("baro_rate")
        airspeed = number("tas")
        seenPosition = number("seen_pos")
        onGround = string("alt_baro") == "ground"
        squawk = string("squawk").flatMap { code in
            code.wholeMatch(of: /[0-7]{4}/) == nil ? nil : code
        }
        emergencyStatus = string("emergency").flatMap { status in
            status.isEmpty ? nil : (EmergencyStatus(rawValue: status) ?? .unknown)
        }
    }

    func flight(timestamp: Date) -> Flight? {
        guard let hex, let latitude, let longitude,
              (-90...90).contains(latitude), (-180...180).contains(longitude),
              let age = seenPosition, (0...60).contains(age),
              onGround || geometricAltitude != nil || barometricAltitude != nil else { return nil }
        return Flight(id: hex, callsign: callsign.flatMap { $0.isEmpty ? nil : $0 } ?? hex.uppercased(),
                      registration: registration ?? "Unknown", aircraftType: aircraftType ?? "Aircraft",
                      position: GeoPoint(latitude: latitude, longitude: longitude),
                      altitudeMeters: onGround ? 0 : max(0, (geometricAltitude ?? barometricAltitude ?? 0) * 0.3048),
                      geometricAltitude: geometricAltitude != nil, speedKnots: max(0, speed ?? 0),
                      track: track ?? heading ?? 0, trueHeading: heading, roll: roll, trackRate: trackRate,
                      verticalRate: verticalRate ?? 0, trueAirspeed: airspeed,
                      observedAt: timestamp.addingTimeInterval(-age), onGround: onGround,
                      hasTrack: track != nil || heading != nil, hasVerticalRate: verticalRate != nil,
                      squawk: squawk, emergencyStatus: emergencyStatus)
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
}
