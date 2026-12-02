import Foundation

struct AeroDataBoxFlight: Decodable, Sendable {
    struct Airport: Decodable, Sendable {
        struct Location: Decodable, Sendable {
            let lat: Double?
            let lon: Double?
        }

        let iata: String?
        let icao: String?
        let name: String?
        let timeZone: String?
        let location: Location?
        let municipalityName: String?
        let countryCode: String?

        var code: String? { [iata, icao].compactMap { $0 }.first { !$0.isEmpty } }
        var label: String? { code ?? name }
    }

    struct Time: Decodable, Sendable {
        let date: Date?
        let localZone: TimeZone?

        init(from decoder: any Decoder) throws {
            enum Keys: String, CodingKey { case utc, local }
            let values = try decoder.container(keyedBy: Keys.self)
            let utc = try values.decodeIfPresent(String.self, forKey: .utc)
            let local = try values.decodeIfPresent(String.self, forKey: .local)
            date = utc.flatMap(Self.parse) ?? local.flatMap(Self.parse)
            localZone = local.flatMap(Self.offset)
        }

        private static func parse(_ value: String) -> Date? {
            var iso = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "T")
            // AeroDataBox can send minute-precision times, such as 2026-11-29 09:10Z.
            if let minute = iso.prefixMatch(of: /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/),
               minute.range.upperBound < iso.endIndex, iso[minute.range.upperBound] != ":" {
                iso.insert(contentsOf: ":00", at: minute.range.upperBound)
            }
            return (try? Date(iso, strategy: .iso8601))
                ?? (try? Date(iso, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }

        private static func offset(_ value: String) -> TimeZone? {
            if value.hasSuffix("Z") { return TimeZone(secondsFromGMT: 0) }
            guard let match = value.suffix(6).wholeMatch(of: /([+-])(\d{2}):(\d{2})/),
                  let hours = Int(match.2), let minutes = Int(match.3), minutes < 60 else { return nil }
            let seconds = (hours * 60 + minutes) * 60
            return TimeZone(secondsFromGMT: match.1 == "-" ? -seconds : seconds)
        }
    }

    struct Movement: Decodable, Sendable {
        let airport: Airport?
        let scheduledTime: Time?
        let revisedTime: Time?
        let runwayTime: Time?

        var delayMinutes: Int? {
            guard let scheduled = scheduledTime?.date, let revised = revisedTime?.date else { return nil }
            return Int((revised.timeIntervalSince(scheduled) / 60).rounded())
        }

        var movementTime: Date? { runwayTime?.date ?? revisedTime?.date ?? scheduledTime?.date }
        var legTime: Date? { scheduledTime?.date ?? movementTime }
        var hasDetails: Bool { airport?.label != nil || scheduledTime?.date != nil || revisedTime?.date != nil }
    }

    struct Aircraft: Decodable, Sendable {
        let modeS: String?
        let reg: String?
        let image: Photo?
    }

    struct Photo: Decodable, Sendable {
        private let url: String?
        private let webUrl: String?
        let author: String?

        var imageURL: URL? { Self.webURL(from: url) }
        var sourceURL: URL? { Self.webURL(from: webUrl) }

        private static func webURL(from value: String?) -> URL? {
            guard let value, let url = URL(string: value),
                  url.scheme?.lowercased() == "https", url.host() != nil else { return nil }
            return url
        }
    }

    struct Airline: Decodable, Sendable {
        let name: String?
    }

    let departure: Movement?
    let arrival: Movement?
    let callSign: String?
    let aircraft: Aircraft?
    let airline: Airline?
    let status: String?
    let codeshareStatus: String?

    var routeInterval: DateInterval? {
        guard let start = departure?.movementTime, let end = arrival?.movementTime, end > start else { return nil }
        return DateInterval(start: start, end: end)
    }

    static func match(in flights: [Self], target: FlightStatusTarget, at observation: Date, onGround: Bool) -> Self? {
        let candidates = flights.compactMap { flight in
            flight.matchRank(target: target, at: observation, onGround: onGround).map { (flight: flight, rank: $0) }
        }
        let ranked = candidates.sorted { left, right in
            if left.rank != right.rank { return left.rank > right.rank }
            return left.flight.codeshareStatus == "IsOperator" && right.flight.codeshareStatus != "IsOperator"
        }
        guard let best = ranked.first else { return nil }
        let ambiguous = ranked.dropFirst().contains { other in
            other.rank.identity == best.rank.identity && other.rank.phase == best.rank.phase
                && best.rank.proximity - other.rank.proximity < 600
                && !best.flight.isSameLeg(as: other.flight)
        }
        return ambiguous ? nil : best.flight
    }

    private func matchRank(target: FlightStatusTarget, at observation: Date, onGround: Bool)
        -> (identity: Int, phase: Int, proximity: TimeInterval)? {
        guard departure?.hasDetails == true || arrival?.hasDetails == true,
              status != "Canceled", status != "CanceledUncertain",
              onGround || status != "Arrived" else { return nil }

        let callsign = FlightStatusTarget.identifier(callSign)
        let modeS = FlightStatusTarget.identifier(aircraft?.modeS)
        let registration = FlightStatusTarget.identifier(aircraft?.reg)
        if let expected = target.callsign, let callsign, callsign != expected { return nil }
        if let expected = target.icao24, let modeS, modeS != expected { return nil }
        if let expected = target.registration, let registration, registration != expected { return nil }
        let callsignMatches = callsign != nil && callsign == target.callsign
        let aircraftMatches = (modeS != nil && modeS == target.icao24)
            || (registration != nil && registration == target.registration)

        // The search was scoped to the target even if a partial response omits its identifiers.
        let departureTime = departure?.movementTime
        let arrivalTime = arrival?.movementTime
        guard let start = departureTime ?? arrivalTime?.addingTimeInterval(-20 * 3600),
              let end = arrivalTime ?? departureTime?.addingTimeInterval(20 * 3600), start <= end else { return nil }
        let before = start.timeIntervalSince(observation)
        let after = observation.timeIntervalSince(end)
        guard before <= 45 * 60, after <= 90 * 60 else { return nil }

        let isAirborne = ["Departed", "EnRoute", "Approaching", "Diverted"].contains(status ?? "")
        let identity = (callsignMatches ? 2 : 0) + (aircraftMatches ? 1 : 0)
        return (identity, isAirborne && !onGround ? 1 : 0, -max(0, before, after))
    }

    private func isSameLeg(as other: Self) -> Bool {
        departure?.airport?.label == other.departure?.airport?.label
            && arrival?.airport?.label == other.arrival?.airport?.label
            && departure?.legTime == other.departure?.legTime && arrival?.legTime == other.arrival?.legTime
    }
}
