import Foundation
import Observation

@MainActor @Observable
final class TrackerStore {
    var tracks: [FlightTrack] = []
    var selectedID: String?
    var isDemo = false
    var is3D = true
    var isFollowing = false
    var pollingInterval: TimeInterval = {
        let saved = UserDefaults.standard.object(forKey: PollingInterval.settingsKey) as? Double
        return PollingInterval.clamped(saved ?? PollingInterval.recommended)
    }() {
        didSet { UserDefaults.standard.set(pollingInterval, forKey: PollingInterval.settingsKey) }
    }
    var correctionDuration: TimeInterval { PollingInterval.correctionDuration(for: pollingInterval) }
    var modelScale: Double = 20
    let isPreview: Bool
    var demoAircraft: AircraftModelKind = .a380 {
        didSet { cameraRevision += 1 }
    }
    var a380Livery: A380Livery = {
        A380Livery(rawValue: UserDefaults.standard.string(forKey: "a380LiveryPreview") ?? "") ?? .lufthansa
    }() {
        didSet {
            if !isPreview { UserDefaults.standard.set(a380Livery.rawValue, forKey: "a380LiveryPreview") }
        }
    }
    var a320Livery: AircraftLivery = {
        let saved = UserDefaults.standard.string(forKey: "a320LiveryPreview") ?? ""
        return AircraftLivery(rawValue: saved) ?? .lufthansa
    }() {
        didSet { UserDefaults.standard.set(a320Livery.rawValue, forKey: "a320LiveryPreview") }
    }
    var cameraDistance: Double = 180_000
    var cameraRevision = 0
    var queryCenter = GeoPoint.frankfurt
    var isLoading = false
    var lastUpdate: Date?
    var nextRequestIn: Int = 0
    var errorMessage: String?
    var showFlights = false
    var showHelp = false
    var showSettings = false

    private let demoEpoch = Date.now
    private let service = ADSBService.shared
    static let modelThreshold: Double = 70_000

    init(previewAircraft: AircraftModelKind? = nil, previewA380Livery: A380Livery = .lufthansa) {
        isPreview = previewAircraft != nil
        if let previewAircraft {
            demoAircraft = previewAircraft
            a380Livery = previewA380Livery
            isDemo = true
            selectedID = "demo-1"
            isFollowing = true
            modelScale = previewAircraft == .a380 ? 10 : 20
        }
        #if DEBUG
        if !isPreview, ProcessInfo.processInfo.arguments.contains("--demo") {
            isDemo = true
            selectedID = "demo-1"
            isFollowing = true
            modelScale = 10
            if ProcessInfo.processInfo.arguments.contains("--a380-white") { a380Livery = .white }
            if ProcessInfo.processInfo.arguments.contains("--a380-lufthansa") { a380Livery = .lufthansa }
        }
        #endif
    }

    var modelsVisible: Bool { cameraDistance < Self.modelThreshold }
    var selected: FlightTrack? { renderTracks(at: .now).first { $0.id == selectedID } }

    func renderTracks(at date: Date) -> [FlightTrack] {
        if isDemo { return DemoFlights.tracks(at: date, epoch: demoEpoch, aircraft: demoAircraft) }
        return tracks.filter { date.timeIntervalSince($0.flight.observedAt) < 120 }
    }

    func run() async {
        guard !isPreview else { return }
        while !Task.isCancelled {
            if !isDemo {
                nextRequestIn = Int(ceil(await service.secondsUntilNextRequest(interval: pollingInterval)))
                if nextRequestIn == 0 {
                    isLoading = true
                    do {
                        if let flights = try await service.fetch(around: queryCenter, interval: pollingInterval) {
                            try Task.checkCancellation()
                            if !isDemo { merge(flights, at: .now) }
                        }
                    } catch is CancellationError {
                        isLoading = false
                        return
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                    isLoading = false
                    nextRequestIn = Int(ceil(await service.secondsUntilNextRequest(interval: pollingInterval)))
                }
            }
            do { try await Task.sleep(for: .seconds(0.25)) } catch { return }
        }
    }

    private func merge(_ flights: [Flight], at date: Date) {
        let previous = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { _, newest in newest })
        let unique = Dictionary(flights.map { ($0.id, $0) }, uniquingKeysWith: { _, newest in newest })
        tracks = unique.values.map { flight in
            FlightTrack(flight: flight, correctionFrom: previous[flight.id]?.pose(at: date), receivedAt: date, correctionDuration: correctionDuration)
        }.sorted { $0.flight.callsign < $1.flight.callsign }
        lastUpdate = date
        errorMessage = nil
        if let selectedID, !tracks.contains(where: { $0.id == selectedID }) {
            self.selectedID = nil
            isFollowing = false
        }
    }

    func select(_ id: String) {
        selectedID = id
        isFollowing = true
        cameraRevision += 1
        showFlights = false
    }

    func toggle3D() { is3D.toggle(); cameraRevision += 1 }

    func toggleDemo() {
        isDemo.toggle()
        selectedID = isDemo ? "demo-1" : nil
        isFollowing = isDemo
        if isDemo { modelScale = demoAircraft == .a380 ? 10 : 20 }
        queryCenter = .frankfurt
        cameraRevision += 1
    }

    func overview() {
        isFollowing = false
        selectedID = nil
        cameraRevision += 1
    }

    func modelDescription(for flight: Flight) -> String {
        switch AircraftModelKind(icaoType: flight.aircraftType) {
        case .a320: "AI A320 · \(a320Livery.displayName) preview"
        case .a380: "Open-source A380 · \(a380Livery.displayName) preview"
        case .genericJet: AircraftModelKind.genericJet.displayName
        }
    }
}

enum DemoFlights {
    /// Local synthetic telemetry for a repeatable attitude test; never calls the API.
    static func tracks(at date: Date, epoch: Date, aircraft: AircraftModelKind = .a380) -> [FlightTrack] {
        let t = date.timeIntervalSince(epoch)
        return (0..<3).map { index in
            let phase = Double(index) * 120 + t * 1.6
            let radius = 3_500.0 + Double(index) * 1_000
            let position = GeoPoint.frankfurt.destination(meters: radius, bearing: phase)
            let heading = (phase + 90).wrappedHeading
            let altitude = 1_500 + Double(index) * 700 + 300 * sin(t / 40)
            let speed = radius * 1.6.radians / 0.514444
            let flight = Flight(id: "demo-\(index + 1)", callsign: ["SPATIAL 01", "SPATIAL 02", "SPATIAL 03"][index],
                                registration: "Synthetic flight", aircraftType: index < 2 ? aircraft.icaoType : "B738", position: position,
                                altitudeMeters: altitude, geometricAltitude: true, speedKnots: speed,
                                track: heading, trueHeading: (heading - 4).wrappedHeading,
                                roll: atan(speed * 0.514444 * 1.6.radians / 9.80665).degrees,
                                trackRate: 1.6, verticalRate: 7.5 * cos(t / 40) / 0.00508,
                                trueAirspeed: speed, observedAt: date, onGround: false)
            return FlightTrack(flight: flight, correctionFrom: nil, receivedAt: date)
        }
    }
}
