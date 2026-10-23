import Foundation
import Security

struct FlightStatusTarget: Hashable, Sendable {
    let icao24: String?
    let callsign: String?
    let registration: String?

    init(flight: Flight) {
        icao24 = flight.id.wholeMatch(of: /[0-9a-fA-F]{6}/).map { _ in flight.id.uppercased() }
        let callsign = Self.identifier(flight.callsign)
        self.callsign = callsign == icao24 ? nil : callsign
        let registration = Self.identifier(flight.registration)
        self.registration = registration == "UNKNOWN" ? nil : registration
    }

    var canLookUp: Bool { icao24 != nil || callsign != nil }

    static func identifier(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        return normalized.wholeMatch(of: /[A-Z0-9]{1,10}/) == nil ? nil : normalized
    }
}

enum FlightStatusResult: Sendable {
    case details(AeroDataBoxFlight)
    case noMatch
    case credentialsRejected
    case quotaExceeded
    case unavailable
}

struct AeroDataBoxQuota: Codable, Equatable, Sendable {
    let remainingUnits: Int
    let limit: Int?
    let resetsAt: Date?
    let receivedAt: Date

    init?(response: HTTPURLResponse, receivedAt: Date) {
        let unitsHeader = "x-ratelimit-api-units"
        func header(_ suffix: String) -> Int? {
            guard let value = response.value(forHTTPHeaderField: unitsHeader + suffix),
                  let number = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)), number >= 0 else { return nil }
            return number
        }
        guard let remainingUnits = header("-remaining") else { return nil }
        self.remainingUnits = remainingUnits
        self.receivedAt = receivedAt
        limit = header("-limit")
        resetsAt = header("-reset").map { receivedAt.addingTimeInterval(TimeInterval($0)) }
    }
}

actor AeroDataBoxService {
    typealias QuotaUpdate = @MainActor @Sendable (AeroDataBoxQuota) -> Void

    static let shared = AeroDataBoxService()
    private static let host = "aerodatabox.p.rapidapi.com"
    private static let selectionQuietPeriod: Duration = .milliseconds(350)
    private let session: URLSession
    private let clock = ContinuousClock()

    private struct CacheKey: Hashable {
        let credentialID: UUID
        let target: FlightStatusTarget
    }

    private struct CacheEntry {
        let flights: [AeroDataBoxFlight]
        let expires: ContinuousClock.Instant
    }

    private enum RequestFailure: Error {
        case credentialsRejected
        case quotaExceeded(retryAfter: TimeInterval)
        case unavailable
    }

    private var cache: [CacheKey: CacheEntry] = [:]
    private var cooldown: (credentialID: UUID, until: ContinuousClock.Instant)?
    private var nextLookupAt: ContinuousClock.Instant?

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
    }

    func status(for target: FlightStatusTarget, observedAt: Date, onGround: Bool,
                apiKey: String, credentialID: UUID, onQuotaUpdate: QuotaUpdate) async throws -> FlightStatusResult {
        try Task.checkCancellation()
        let now = clock.now
        cache = cache.filter { $0.value.expires > now }
        let key = CacheKey(credentialID: credentialID, target: target)
        if let entry = cache[key] {
            return AeroDataBoxFlight.match(in: entry.flights, target: target, at: observedAt, onGround: onGround)
                .map(FlightStatusResult.details) ?? .noMatch
        }

        // Start immediately after a pause. During rapid selection changes, each uncached
        // selection extends the wait, and SwiftUI cancels the superseded lookups.
        if let nextLookupAt, now < nextLookupAt {
            self.nextLookupAt = now.advanced(by: Self.selectionQuietPeriod)
            while let deadline = self.nextLookupAt, clock.now < deadline {
                try await clock.sleep(until: deadline)
            }
            try Task.checkCancellation()
        }
        let start = clock.now
        if let cooldown, cooldown.credentialID == credentialID, cooldown.until > start { return .quotaExceeded }
        nextLookupAt = start.advanced(by: Self.selectionQuietPeriod)

        do {
            var flights: [AeroDataBoxFlight] = []
            if let icao24 = target.icao24 {
                flights = try await fetchFlights(searchBy: "icao24", identifier: icao24, apiKey: apiKey,
                                                 onQuotaUpdate: onQuotaUpdate)
            }
            var match = AeroDataBoxFlight.match(in: flights, target: target, at: observedAt, onGround: onGround)
            if match == nil, let callsign = target.callsign {
                try Task.checkCancellation()
                flights += try await fetchFlights(searchBy: "callsign", identifier: callsign, apiKey: apiKey,
                                                  onQuotaUpdate: onQuotaUpdate)
                match = AeroDataBoxFlight.match(in: flights, target: target, at: observedAt, onGround: onGround)
            }
            try Task.checkCancellation()
            cache[key] = CacheEntry(flights: flights, expires: clock.now.advanced(by: .seconds(match == nil ? 120 : 300)))
            return match.map(FlightStatusResult.details) ?? .noMatch
        } catch RequestFailure.credentialsRejected {
            return .credentialsRejected
        } catch RequestFailure.quotaExceeded(let retryAfter) {
            cooldown = (credentialID, clock.now.advanced(by: .seconds(retryAfter)))
            return .quotaExceeded
        } catch {
            try Task.checkCancellation()
            return .unavailable
        }
    }

    private func fetchFlights(searchBy: String, identifier: String, apiKey: String,
                              onQuotaUpdate: QuotaUpdate) async throws -> [AeroDataBoxFlight] {
        let url = URL(string: "https://\(Self.host)")!
            .appending(path: "flights").appending(path: searchBy).appending(path: identifier)
            .appending(queryItems: [URLQueryItem(name: "withAircraftImage", value: "true")])
        var request = URLRequest(url: url)
        request.setValue(Self.host, forHTTPHeaderField: "X-RapidAPI-Host")
        request.setValue(apiKey, forHTTPHeaderField: "X-RapidAPI-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw RequestFailure.unavailable }
        if let quota = AeroDataBoxQuota(response: response, receivedAt: .now) {
            await onQuotaUpdate(quota)
        }
        switch response.statusCode {
        case 200:
            return try JSONDecoder().decode([AeroDataBoxFlight].self, from: data)
        case 204, 404:
            return []
        case 401, 403:
            throw RequestFailure.credentialsRejected
        case 429:
            let header = response.value(forHTTPHeaderField: "Retry-After")
            let seconds = header.flatMap(TimeInterval.init).flatMap { $0.isFinite ? $0 : nil } ?? 60
            throw RequestFailure.quotaExceeded(retryAfter: max(1, seconds))
        default:
            throw RequestFailure.unavailable
        }
    }
}

enum AeroDataBoxKeychain {
    private static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.tomkuttler.AeroTrack.AeroDataBox",
            kSecAttrAccount as String: "RapidAPI"
        ]
    }

    static func readKey() -> String? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func saveKey(_ key: String?) throws {
        guard let key else {
            let status = SecItemDelete(item as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }

        let data = Data(key.utf8)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(item as CFDictionary, update as CFDictionary)
        guard status == errSecItemNotFound else {
            try check(status)
            return
        }
        var newItem = item
        newItem[kSecValueData as String] = data
        newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        try check(SecItemAdd(newItem as CFDictionary, nil))
    }

    private static func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw KeychainError(status: status) }
    }

    private struct KeychainError: Error {
        let status: OSStatus
    }
}
