import Foundation

struct ScanArea: Sendable {
    struct Coverage: Equatable, Sendable {
        let radius: Int // Nautical miles.
        let isPartial: Bool
    }

    static let minimumRadius = 10
    static let maximumRadius = 250
    private static let metersPerNauticalMile = 1_852.0
    let center: GeoPoint
    let coverage: Coverage

    init(center: GeoPoint, corners: [GeoPoint], keeping aircraft: [GeoPoint] = [], spansWorld: Bool = false) {
        let limit = Double(Self.maximumRadius) * Self.metersPerNauticalMile
        // On very wide, tilted maps the aircraft can lie beyond the camera's ground target.
        let queryCenter = aircraft.first { center.distance(to: $0) > limit } ?? center
        let visibleDistance = corners.map { queryCenter.distance(to: $0) }.max() ?? 0
        let aircraftDistance = aircraft.map { queryCenter.distance(to: $0) }.max() ?? 0
        let bufferedDistance = max(visibleDistance, aircraftDistance) * 1.15
        let radius = Int(min(Double(Self.maximumRadius),
                             max(Double(Self.minimumRadius), ceil(bufferedDistance / Self.metersPerNauticalMile))))
        self.center = queryCenter
        self.coverage = Coverage(radius: spansWorld ? Self.maximumRadius : radius,
                                 isPartial: spansWorld || visibleDistance > limit)
    }

    func contains(_ position: GeoPoint) -> Bool {
        center.distance(to: position) <= Double(coverage.radius) * Self.metersPerNauticalMile
    }
}

enum PollingInterval {
    static let minimum: TimeInterval = 3
    static let range: ClosedRange<Double> = minimum...60
    static let recommended: TimeInterval = 5
    static let settingsKey = "adsb.pollingInterval"

    static func clamped(_ seconds: TimeInterval) -> TimeInterval {
        guard seconds.isFinite else { return recommended }
        return min(range.upperBound, max(range.lowerBound, seconds))
    }

    static func correctionDuration(for interval: TimeInterval) -> TimeInterval {
        min(8, clamped(interval) * 0.6)
    }
}

enum ScanTrigger: Equatable, Sendable {
    case scheduled, mapSettled
}

struct RequestBudget: Sendable {
    private(set) var lastScan: ContinuousClock.Instant?
    private(set) var lastRequest: ContinuousClock.Instant?
    var retryAfter: ContinuousClock.Instant?

    func remaining(at now: ContinuousClock.Instant, interval: TimeInterval = 60,
                   scan: ScanTrigger? = .scheduled) -> Duration {
        let spacing = (lastRequest ?? lastScan).map {
            now.duration(to: $0 + .seconds(PollingInterval.minimum))
        } ?? .zero
        let scheduled: Duration = if scan == .scheduled, let lastScan {
            now.duration(to: lastScan + .seconds(PollingInterval.clamped(interval)))
        } else {
            .zero
        }
        let cooldown = retryAfter.map { now.duration(to: $0) } ?? .zero
        return max(.zero, spacing, scheduled, cooldown)
    }

    mutating func recordRequest(at now: ContinuousClock.Instant, isScan: Bool) {
        lastRequest = now
        if isScan { lastScan = now }
    }
}

struct LiveFlightQuery: Equatable, Sendable {
    let identifier: String

    init?(_ text: String) {
        let identifier = text.uppercased().filter { !$0.isWhitespace }
        guard identifier.count <= 16,
              identifier.wholeMatch(of: /[A-Z0-9]+(?:-[A-Z0-9]+)*/) != nil else { return nil }
        self.identifier = identifier
    }

    var lookupPaths: [String] {
        let registration = "registration/\(identifier)"
        if identifier.contains("-") { return [registration] }
        let names = ["callsign/\(identifier)", registration]
        if identifier.wholeMatch(of: /[0-9A-F]{6}/) != nil {
            return ["hex/\(identifier.lowercased())"] + names
        }
        return names
    }
}

/// Scans, searches, and trace downloads share a persisted request budget and never overlap.
actor ADSBService {
    private enum TraceScope: String {
        case full, recent
    }

    private struct TraceKey: Hashable {
        let hex: String
        let scope: TraceScope
    }

    static let shared = ADSBService()
    private static let scanAttemptKey = "adsb.lastRequestAttempt"
    private static let requestKey = "adsb.lastHTTPAttempt"
    private static let retryAfterKey = "adsb.retryAfter"
    private var budget: RequestBudget
    private var inFlight = false
    private let session: URLSession
    private var traceCache: [TraceKey: (trace: ADSBTrace?, expires: ContinuousClock.Instant)] = [:]

    init() {
        let now = ContinuousClock.now
        let unixTime = Date.now.timeIntervalSince1970
        func restoredInstant(forKey key: String) -> ContinuousClock.Instant? {
            let timestamp = UserDefaults.standard.double(forKey: key)
            guard timestamp > 0, timestamp.isFinite else { return nil }
            return now + .seconds(timestamp - unixTime)
        }
        budget = RequestBudget(lastScan: restoredInstant(forKey: Self.scanAttemptKey),
                               lastRequest: restoredInstant(forKey: Self.requestKey),
                               retryAfter: restoredInstant(forKey: Self.retryAfterKey))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 25
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    func canStartScheduledScan(interval: TimeInterval) -> Bool {
        !inFlight && budget.remaining(at: .now, interval: interval) == .zero
    }

    func fetch(area: ScanArea, interval: TimeInterval, trigger: ScanTrigger,
               onStart: @MainActor @Sendable () -> Bool) async throws -> [Flight]? {
        try Task.checkCancellation()
        guard !inFlight, budget.remaining(at: .now, interval: interval, scan: trigger) == .zero else { return nil }
        inFlight = true
        defer { inFlight = false }
        let lat = area.center.latitude.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(5)).grouping(.never))
        let lon = area.center.longitude.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(5)).grouping(.never))
        let url = URL(string: "https://api.adsb.lol/v2/lat/\(lat)/lon/\(lon)/dist/\(area.coverage.radius)")!
        guard await onStart() else { return nil }
        return try await fetchFlights(URLRequest(url: url), isScan: true)
    }

    func search(_ query: LiveFlightQuery) async throws -> [Flight] {
        while inFlight { try await Task.sleep(for: .milliseconds(250)) }
        try Task.checkCancellation()
        inFlight = true
        defer { inFlight = false }

        for path in query.lookupPaths {
            let url = URL(string: "https://api.adsb.lol/v2/\(path)")!
            let flights = try await fetchFlights(URLRequest(url: url, timeoutInterval: 8))
            let now = Date.now
            let live = flights.filter { $0.hasLivePosition(at: now) }
            if !live.isEmpty {
                let unique = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, second in
                    first.observedAt >= second.observedAt ? first : second
                })
                return unique.values.sorted { ($0.callsign, $0.id) < ($1.callsign, $1.id) }
            }
        }
        return []
    }

    private func fetchFlights(_ request: URLRequest, isScan: Bool = false) async throws -> [Flight] {
        var request = request
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request, isScan: isScan)
        guard (200..<300).contains(response.statusCode) else { throw ServiceError.http(response.statusCode) }
        return try JSONDecoder().decode(ADSBResponse.self, from: data).flights()
    }

    // Called with inFlight held across the wait and network request.
    private func send(_ request: URLRequest, isScan: Bool = false) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let now = ContinuousClock.now
        if let retryAfter = budget.retryAfter, now < retryAfter { throw ServiceError.http(429) }
        let delay = budget.remaining(at: now, scan: nil)
        if delay > .zero { try await Task.sleep(for: delay) }
        try Task.checkCancellation()

        let timestamp = Date.now.timeIntervalSince1970
        budget.recordRequest(at: .now, isScan: isScan)
        UserDefaults.standard.set(timestamp, forKey: Self.requestKey)
        if isScan { UserDefaults.standard.set(timestamp, forKey: Self.scanAttemptKey) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.http(0) }
        if http.statusCode == 429 {
            let receivedAt = Date.now
            let delay = Self.retryDelay(for: http.value(forHTTPHeaderField: "Retry-After"), receivedAt: receivedAt)
            budget.retryAfter = .now + .seconds(delay)
            UserDefaults.standard.set(receivedAt.timeIntervalSince1970 + delay, forKey: Self.retryAfterKey)
        }
        try Task.checkCancellation()
        return (data, http)
    }

    static func retryDelay(for header: String?, receivedAt: Date) -> TimeInterval {
        guard let value = header?.trimmingCharacters(in: .whitespaces) else { return 60 }
        if let seconds = UInt32(value) {
            return max(PollingInterval.minimum, TimeInterval(seconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let retryAt = formatter.date(from: value) else { return 60 }
        return max(PollingInterval.minimum, retryAt.timeIntervalSince(receivedAt))
    }

    func fetchTrace(for aircraftID: String, through observation: Date) async throws -> (full: ADSBTrace?, recent: ADSBTrace?) {
        let hex = aircraftID.lowercased()
        guard hex.wholeMatch(of: /[0-9a-f]{6}/) != nil else { return (nil, nil) }
        let full = try await fetchTrace(TraceKey(hex: hex, scope: .full))
        if let latest = full?.latestObservation, observation.timeIntervalSince(latest) <= 30 {
            return (full, nil)
        }
        do {
            let recent = try await fetchTrace(TraceKey(hex: hex, scope: .recent))
            return (full, recent)
        } catch {
            try Task.checkCancellation()
            if let full { return (full, nil) }
            throw error
        }
    }

    private func fetchTrace(_ key: TraceKey) async throws -> ADSBTrace? {
        try Task.checkCancellation()
        let now = ContinuousClock.now
        traceCache = traceCache.filter { $0.value.expires > now }
        if let cached = traceCache[key] { return cached.trace }
        while inFlight { try await Task.sleep(for: .milliseconds(250)) }
        try Task.checkCancellation()

        inFlight = true
        defer { inFlight = false }
        let url = URL(string: "https://api.adsb.lol/1/trace/\(key.scope.rawValue)/\(key.hex)")!
        let (data, http) = try await send(URLRequest(url: url, timeoutInterval: 8))
        let trace: ADSBTrace?
        switch http.statusCode {
        case 404: trace = nil
        case 200..<300:
            let decoded = try JSONDecoder().decode(ADSBTrace.self, from: data)
            trace = decoded.icao.lowercased() == key.hex ? decoded : nil
        default: throw ServiceError.http(http.statusCode)
        }
        if traceCache.count >= 16, let oldest = traceCache.min(by: { $0.value.expires < $1.value.expires })?.key {
            traceCache.removeValue(forKey: oldest)
        }
        traceCache[key] = (trace, .now + .seconds(60))
        return trace
    }

    enum ServiceError: LocalizedError {
        case http(Int)
        var errorDescription: String? {
            switch self {
            case .http(429): "adsb.lol returned HTTP 429. Scanning will resume after the cooldown."
            case .http(let status): "adsb.lol returned HTTP \(status). Retrying at the selected update interval."
            }
        }
    }
}
