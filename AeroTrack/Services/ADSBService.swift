import Foundation

enum PollingInterval {
    static let range: ClosedRange<Double> = 1...60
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

struct RequestBudget: Sendable {
    private(set) var lastAttempt: Date?

    func remaining(at date: Date, interval: TimeInterval = 60) -> TimeInterval {
        guard let lastAttempt else { return 0 }
        return max(0, PollingInterval.clamped(interval) - date.timeIntervalSince(lastAttempt))
    }

    mutating func reserve(at date: Date, interval: TimeInterval = 60) -> Bool {
        guard remaining(at: date, interval: interval) == 0 else { return false }
        lastAttempt = date
        return true
    }
}

/// Live scans share a persisted request budget. Scans and trace downloads never overlap.
actor ADSBService {
    private enum TraceScope: String {
        case full, recent
    }

    private struct TraceKey: Hashable {
        let hex: String
        let scope: TraceScope
    }

    static let shared = ADSBService()
    private static let attemptKey = "adsb.lastRequestAttempt"
    private var budget: RequestBudget
    private var inFlight = false
    private var lastMonotonicAttempt: ContinuousClock.Instant?
    private let session: URLSession
    private var traceCache: [TraceKey: (trace: ADSBTrace?, expires: ContinuousClock.Instant)] = [:]

    init() {
        let previous = UserDefaults.standard.double(forKey: Self.attemptKey)
        budget = RequestBudget(lastAttempt: previous > 0 ? Date(timeIntervalSince1970: previous) : nil)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 25
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    func secondsUntilNextRequest(interval: TimeInterval) -> TimeInterval {
        let interval = PollingInterval.clamped(interval)
        let monotonic = lastMonotonicAttempt.map {
            let elapsed = $0.duration(to: .now).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            return max(0, interval - seconds)
        } ?? 0
        return max(monotonic, budget.remaining(at: .now, interval: interval))
    }

    func fetch(around point: GeoPoint, interval: TimeInterval) async throws -> [Flight]? {
        guard !inFlight, secondsUntilNextRequest(interval: interval) <= 0, budget.reserve(at: .now, interval: interval) else { return nil }
        // Persist BEFORE suspension, so cancellation, failure, relaunch and rapid taps cannot bypass it.
        UserDefaults.standard.set(budget.lastAttempt!.timeIntervalSince1970, forKey: Self.attemptKey)
        lastMonotonicAttempt = .now
        inFlight = true
        defer { inFlight = false }
        let lat = point.latitude.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(5)).grouping(.never))
        let lon = point.longitude.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(5)).grouping(.never))
        let url = URL(string: "https://api.adsb.lol/v2/lat/\(lat)/lon/\(lon)/dist/100")!
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ServiceError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try JSONDecoder().decode(ADSBResponse.self, from: data).flights()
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
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 8))
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw ServiceError.http(0) }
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
            switch self { case .http(let status): "adsb.lol returned HTTP \(status). Retrying at the selected update interval." }
        }
    }
}
