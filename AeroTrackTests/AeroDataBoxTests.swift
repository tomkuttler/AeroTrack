import Foundation
import Testing
@testable import AeroTrack

struct AeroDataBoxTests {
    @Test func matchesCurrentLegAcrossMidnightAndCalculatesDelays() throws {
        let observation = try Date("2026-11-29T01:00:00Z", strategy: .iso8601)
        let current = try flight(callSign: "DLH5AB", modeS: "ABC001", destination: "FRA")
        let wrongAirframe = try flight(callSign: "DLH5AB", modeS: "ABC002", destination: "BER")
        let stale = try flight(callSign: "DLH5AB", modeS: "ABC001", destination: "MUC", day: "27", arrivalDay: "28")

        let match = try #require(AeroDataBoxFlight.match(
            in: [wrongAirframe, stale, current], target: target(at: observation), at: observation, onGround: false
        ))
        #expect(match.airline?.name == "Lufthansa")
        #expect(match.aircraft?.image?.imageURL?.absoluteString == "https://example.com/aircraft.jpg")
        #expect(match.aircraft?.image?.sourceURL?.absoluteString == "https://example.com/photos/aircraft")
        #expect(match.aircraft?.image?.author == "Sample Photographer")
        #expect(match.departure?.airport?.code == "JFK")
        #expect(match.arrival?.airport?.code == "FRA")
        #expect(match.departure?.delayMinutes == 24)
        #expect(match.arrival?.delayMinutes == -10)
        #expect(match.departure?.scheduledTime?.localZone?.secondsFromGMT() == -18_000)
    }

    @Test func rejectsConflictingAndAmbiguousFlightLegs() throws {
        let observation = try Date("2026-11-29T01:00:00Z", strategy: .iso8601)
        let target = target(at: observation)
        let conflicting = try flight(callSign: "DLH9ZZ", modeS: "ABC001", destination: "FRA")
        let first = try flight(callSign: "DLH5AB", modeS: "ABC001", destination: "FRA")
        let second = try flight(callSign: "DLH5AB", modeS: "ABC001", destination: "BER")
        #expect(AeroDataBoxFlight.match(in: [conflicting], target: target, at: observation, onGround: false) == nil)
        #expect(AeroDataBoxFlight.match(in: [first, second], target: target, at: observation, onGround: false) == nil)
    }

    @Test func leavesDelayUnavailableWithoutARevisedTime() throws {
        let payload = #"{"airport":{"icao":"EDDF"},"scheduledTime":{"utc":"2026-11-29T05:00:00Z"},"runwayTime":{"utc":"2026-11-29T05:22:00Z"}}"#
        let movement = try JSONDecoder().decode(AeroDataBoxFlight.Movement.self, from: Data(payload.utf8))
        #expect(movement.airport?.code == "EDDF")
        #expect(movement.scheduledTime?.date != nil)
        #expect(movement.delayMinutes == nil)
    }

    @Test func usesScopedResultWhenProviderOmitsAircraftIdentifiers() throws {
        let observation = try Date("2026-11-29T01:00:00Z", strategy: .iso8601)
        let partial = try flight(callSign: "", modeS: "", destination: "FRA", registration: "")
        let match = AeroDataBoxFlight.match(in: [partial], target: target(at: observation), at: observation, onGround: false)
        #expect(match?.arrival?.airport?.code == "FRA")
    }

    private func target(at observation: Date) -> FlightStatusTarget {
        FlightStatusTarget(flight: Flight(
            id: "abc001", callsign: "DLH5AB", registration: "N-TEST", aircraftType: "A359",
            position: .frankfurt, altitudeMeters: 10_000, geometricAltitude: false, speedKnots: 450,
            track: 90, trueHeading: nil, roll: nil, trackRate: nil, verticalRate: 0,
            trueAirspeed: nil, observedAt: observation, onGround: false
        ))
    }

    private func flight(callSign: String, modeS: String, destination: String,
                        day: String = "28", arrivalDay: String = "29", registration: String = "NTEST") throws -> AeroDataBoxFlight {
        let payload = #"""
        {
          "callSign": "\#(callSign)",
          "status": "EnRoute",
          "aircraft": {
            "modeS": "\#(modeS)",
            "reg": "\#(registration)",
            "image": {
              "url": "https://example.com/aircraft.jpg",
              "webUrl": "https://example.com/photos/aircraft",
              "author": "Sample Photographer",
              "license": "AttributionCC"
            }
          },
          "airline": {"name": "Lufthansa", "iata": "LH", "icao": "DLH"},
          "departure": {
            "airport": {"iata": "JFK", "name": "New York JFK"},
            "scheduledTime": {"utc": "2026-11-\#(day) 22:00Z", "local": "2026-11-\#(day) 17:00-05:00"},
            "revisedTime": {"utc": "2026-11-\#(day) 22:24Z"},
            "runwayTime": {"utc": "2026-11-\#(day) 22:50Z"}
          },
          "arrival": {
            "airport": {"iata": "\#(destination)", "timeZone": "Europe/Berlin"},
            "scheduledTime": {"utc": "2026-11-\#(arrivalDay)T05:00:00Z"},
            "revisedTime": {"utc": "2026-11-\#(arrivalDay)T04:50:00.000Z"}
          }
        }
        """#
        return try JSONDecoder().decode(AeroDataBoxFlight.self, from: Data(payload.utf8))
    }
}
