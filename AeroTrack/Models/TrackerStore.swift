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

    private var demoEpoch = Date.now
    private let service = ADSBService.shared
    static let modelThreshold: Double = 70_000

    init(previewAircraft: AircraftAppearance? = nil, previewDemo: Bool = false) {
        isPreview = previewDemo || previewAircraft != nil
        if isPreview {
            showDemo()
            if let previewAircraft { focusDemoAircraft(previewAircraft) }
        }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if !isPreview, arguments.contains("--demo") {
            showDemo()
            if let appearance = DemoFlights.appearance(forLaunchArguments: arguments) {
                focusDemoAircraft(appearance)
            }
        }
        #endif
    }

    var modelsVisible: Bool { cameraDistance < Self.modelThreshold }
    var isDemoOverview: Bool { isDemo && selectedID == nil }
    var selected: FlightTrack? { renderTracks(at: .now).first { $0.id == selectedID } }

    func renderTracks(at date: Date) -> [FlightTrack] {
        if isDemo { return DemoFlights.tracks(at: date, epoch: demoEpoch) }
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
        guard isDemo else { showDemo(); return }
        isDemo = false
        queryCenter = .frankfurt
        overview()
    }

    func showDemo() {
        if !isDemo {
            demoEpoch = .now
            modelScale = 12
            isDemo = true
        }
        queryCenter = .frankfurt
        overview()
    }

    private func focusDemoAircraft(_ appearance: AircraftAppearance) {
        modelScale = appearance.airframe.isWidebody ? 10 : 20
        select(DemoFlights.id(for: appearance))
    }

    func overview() {
        isFollowing = false
        selectedID = nil
        cameraRevision += 1
    }

    func appearance(for flight: Flight) -> AircraftAppearance {
        if isDemo, let appearance = DemoFlights.appearancesByID[flight.id] { return appearance }
        return AircraftAppearance(airframe: AircraftModelKind(icaoType: flight.aircraftType))
    }
}

enum DemoFlights {
    static let referenceAltitude = 1_500.0

    static func appearances(in catalog: LiveryCatalog) -> [AircraftAppearance] {
        let byAirframe = Dictionary(grouping: catalog.entries, by: \.airframe)
        return AircraftModelKind.allCases.flatMap { airframe in
            [AircraftAppearance(airframe: airframe)] + (byAirframe[airframe] ?? []).map(\.appearance)
        }
    }

    private static let appearances = appearances(in: .bundled)
    static let appearancesByID = Dictionary(uniqueKeysWithValues: appearances.map { (id(for: $0), $0) })

    static func id(for appearance: AircraftAppearance) -> String { "demo-\(appearance.id)" }

    static func appearance(forLaunchArguments arguments: [String], catalog: LiveryCatalog = .bundled) -> AircraftAppearance? {
        let aliases = [
            "--a220": "--a220-300-white",
            "--a319-generic": "--a319-white",
            "--a321-generic": "--a321-white",
            "--a340-white": "--a340-300-white",
            "--a340-lufthansa": "--a340-300-lufthansa",
            "--a350": "--a350-1000-white",
            "--a350-lufthansa": "--a350-1000-lufthansa"
        ]
        let byFlag = Dictionary(uniqueKeysWithValues: appearances(in: catalog).map { ("--\($0.id)", $0) })
        return arguments.reversed().lazy.compactMap { byFlag[aliases[$0] ?? $0] }.first
    }

    // Two columns keep all models in the portrait map. Each aircraft flies the
    // same small orbit around its own center so the formation stays in frame.
    private static let lineup = appearances.enumerated().map { index, appearance in
        let middleRow = Double((appearances.count - 1) / 2) / 2
        let north = (middleRow - Double(index / 2)) * 685
        let lastRowHasOneAircraft = appearances.count % 2 == 1 && index == appearances.count - 1
        let east = lastRowHasOneAircraft ? 0 : (index.isMultiple(of: 2) ? -820.0 : 820.0)
        let center = GeoPoint.frankfurt.destination(meters: north, bearing: 0)
            .destination(meters: east, bearing: 90)
        return (id: id(for: appearance), callsign: "DEMO \(index + 1)", type: appearance.airframe.icaoType, center: center)
    }

    /// Local synthetic telemetry for a repeatable attitude test; never calls the API.
    static func tracks(at date: Date, epoch: Date) -> [FlightTrack] {
        let t = date.timeIntervalSince(epoch)
        let turnRate = 6.0
        let phase = t * turnRate
        let radius = 330.0
        let heading = (phase + 90).wrappedHeading
        let speed = radius * turnRate.radians
        let altitude = referenceAltitude + 90 * sin(t / 12)
        return lineup.map { aircraft in
            let position = aircraft.center.destination(meters: radius, bearing: phase)
            let flight = Flight(id: aircraft.id, callsign: aircraft.callsign,
                                registration: "Synthetic flight", aircraftType: aircraft.type, position: position,
                                altitudeMeters: altitude, geometricAltitude: true, speedKnots: speed / 0.514444,
                                track: heading, trueHeading: (heading - 4).wrappedHeading,
                                roll: atan(speed * turnRate.radians / 9.80665).degrees,
                                trackRate: turnRate, verticalRate: 7.5 * cos(t / 12) / 0.00508,
                                trueAirspeed: speed / 0.514444, observedAt: date, onGround: false)
            return FlightTrack(flight: flight, correctionFrom: nil, receivedAt: date)
        }
    }
}
