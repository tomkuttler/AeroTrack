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
    var useLufthansaA319 = UserDefaults.standard.bool(forKey: "useLufthansaA319") {
        didSet {
            if !isPreview { UserDefaults.standard.set(useLufthansaA319, forKey: "useLufthansaA319") }
        }
    }
    var useImportedA320 = UserDefaults.standard.object(forKey: "useImportedA320") as? Bool ?? true {
        didSet {
            if !isPreview { UserDefaults.standard.set(useImportedA320, forKey: "useImportedA320") }
        }
    }
    var useLufthansaA320 = UserDefaults.standard.bool(forKey: "useLufthansaA320") {
        didSet {
            if !isPreview { UserDefaults.standard.set(useLufthansaA320, forKey: "useLufthansaA320") }
        }
    }
    var liveA320Model: AircraftModelKind {
        get {
            AircraftModelKind(icaoType: "A320", useImportedA320: useImportedA320,
                              useLufthansaA320: useLufthansaA320)
        }
        set {
            useImportedA320 = newValue != .a320
            useLufthansaA320 = newValue == .importedA320Lufthansa
        }
    }
    var useLufthansaA321 = UserDefaults.standard.bool(forKey: "useLufthansaA321") {
        didSet {
            if !isPreview { UserDefaults.standard.set(useLufthansaA321, forKey: "useLufthansaA321") }
        }
    }
    var useLufthansaA320neo = UserDefaults.standard.bool(forKey: "useLufthansaA320neo") {
        didSet {
            if !isPreview { UserDefaults.standard.set(useLufthansaA320neo, forKey: "useLufthansaA320neo") }
        }
    }
    var useLufthansaA330 = UserDefaults.standard.bool(forKey: "useLufthansaA330") {
        didSet {
            if !isPreview { UserDefaults.standard.set(useLufthansaA330, forKey: "useLufthansaA330") }
        }
    }
    var useLufthansaA340 = UserDefaults.standard.bool(forKey: "useLufthansaA340") {
        didSet {
            if !isPreview { UserDefaults.standard.set(useLufthansaA340, forKey: "useLufthansaA340") }
        }
    }
    var useLufthansaA350 = UserDefaults.standard.bool(forKey: "useLufthansaA350") {
        didSet {
            if !isPreview { UserDefaults.standard.set(useLufthansaA350, forKey: "useLufthansaA350") }
        }
    }
    var useLufthansaA350900 = UserDefaults.standard.bool(forKey: "useLufthansaA350900") {
        didSet {
            if !isPreview { UserDefaults.standard.set(useLufthansaA350900, forKey: "useLufthansaA350900") }
        }
    }
    var useLufthansaB7478 = UserDefaults.standard.bool(forKey: "useLufthansaB7478") {
        didSet {
            if !isPreview { UserDefaults.standard.set(useLufthansaB7478, forKey: "useLufthansaB7478") }
        }
    }
    var useLufthansaB7879 = UserDefaults.standard.bool(forKey: "useLufthansaB7879") {
        didSet {
            if !isPreview { UserDefaults.standard.set(useLufthansaB7879, forKey: "useLufthansaB7879") }
        }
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

    private var demoEpoch = Date.now
    private let service = ADSBService.shared
    static let modelThreshold: Double = 70_000

    init(previewAircraft: AircraftModelKind? = nil, previewA380Livery: A380Livery = .lufthansa,
         previewDemo: Bool = false) {
        isPreview = previewDemo || previewAircraft != nil
        if isPreview {
            showDemo()
            if let previewAircraft { focusDemoAircraft(previewAircraft, paint: previewA380Livery) }
        }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if !isPreview, arguments.contains("--demo") {
            showDemo()
            if arguments.contains("--a220") { focusDemoAircraft(.a220300) }
            if arguments.contains("--a319-generic") { focusDemoAircraft(.a319) }
            if arguments.contains("--a319-lufthansa") { focusDemoAircraft(.a319Lufthansa) }
            if arguments.contains("--a320-white") { focusDemoAircraft(.importedA320) }
            if arguments.contains("--a320-lufthansa") { focusDemoAircraft(.importedA320Lufthansa) }
            if arguments.contains("--a320neo-white") { focusDemoAircraft(.a320neoWhite) }
            if arguments.contains("--a320neo-lufthansa") { focusDemoAircraft(.a320neo) }
            if arguments.contains("--a321-generic") { focusDemoAircraft(.a321) }
            if arguments.contains("--a321-lufthansa") { focusDemoAircraft(.a321Lufthansa) }
            if arguments.contains("--a330-lufthansa") { focusDemoAircraft(.a330Lufthansa) }
            if arguments.contains("--a330-white") { focusDemoAircraft(.a330White) }
            if arguments.contains("--a340-lufthansa") { focusDemoAircraft(.a340Lufthansa) }
            if arguments.contains("--a340-white") { focusDemoAircraft(.a340White) }
            if arguments.contains("--a350") { focusDemoAircraft(.a350) }
            if arguments.contains("--a350-lufthansa") { focusDemoAircraft(.a350Lufthansa) }
            if arguments.contains("--a350-900-lufthansa") { focusDemoAircraft(.a350900Lufthansa) }
            if arguments.contains("--a350-900-white") { focusDemoAircraft(.a350900White) }
            if arguments.contains("--a380-white") { focusDemoAircraft(.a380, paint: .white) }
            if arguments.contains("--a380-lufthansa") { focusDemoAircraft(.a380, paint: .lufthansa) }
            if arguments.contains("--b747-8-lufthansa") { focusDemoAircraft(.b7478Lufthansa) }
            if arguments.contains("--b747-8-white") { focusDemoAircraft(.b7478White) }
            if arguments.contains("--b787-9-lufthansa") { focusDemoAircraft(.b7879Lufthansa) }
            if arguments.contains("--b787-9-white") { focusDemoAircraft(.b7879White) }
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

    private func focusDemoAircraft(_ kind: AircraftModelKind, paint: A380Livery = .white) {
        let appearance = AircraftAppearance(kind: kind, livery: a320Livery, a380Livery: paint)
        modelScale = kind.isWidebody ? 10 : 20
        select(DemoFlights.id(for: appearance))
    }

    func overview() {
        isFollowing = false
        selectedID = nil
        cameraRevision += 1
    }

    func appearance(for flight: Flight) -> AircraftAppearance {
        if isDemo, let appearance = DemoFlights.appearancesByID[flight.id] { return appearance }
        return AircraftAppearance(kind: AircraftModelKind(icaoType: flight.aircraftType, useImportedA320: useImportedA320,
                                                           useLufthansaA321: useLufthansaA321,
                                                           useLufthansaA319: useLufthansaA319,
                                                           useLufthansaA320neo: useLufthansaA320neo,
                                                           useLufthansaA320: useLufthansaA320,
                                                           useLufthansaA330: useLufthansaA330,
                                                           useLufthansaA340: useLufthansaA340,
                                                           useLufthansaA350: useLufthansaA350,
                                                           useLufthansaA350900: useLufthansaA350900,
                                                           useLufthansaB7478: useLufthansaB7478,
                                                           useLufthansaB7879: useLufthansaB7879),
                                  livery: a320Livery, a380Livery: a380Livery)
    }
}

enum DemoFlights {
    static let referenceAltitude = 1_500.0

    private static let appearances =
        [AircraftAppearance(kind: .a319), AircraftAppearance(kind: .a319Lufthansa),
         AircraftAppearance(kind: .a320neoWhite), AircraftAppearance(kind: .a320neo),
         AircraftAppearance(kind: .a321), AircraftAppearance(kind: .a321Lufthansa),
         AircraftAppearance(kind: .importedA320), AircraftAppearance(kind: .importedA320Lufthansa)] +
        AircraftLivery.allCases.map { AircraftAppearance(kind: .a320, livery: $0) } +
        [AircraftAppearance(kind: .genericJet)] +
        A380Livery.allCases.map { AircraftAppearance(kind: .a380, a380Livery: $0) } +
        [AircraftAppearance(kind: .a330White), AircraftAppearance(kind: .a330Lufthansa),
         AircraftAppearance(kind: .a340White), AircraftAppearance(kind: .a340Lufthansa),
         AircraftAppearance(kind: .a350), AircraftAppearance(kind: .a350Lufthansa),
         AircraftAppearance(kind: .a350900White), AircraftAppearance(kind: .a350900Lufthansa),
         AircraftAppearance(kind: .b7478White), AircraftAppearance(kind: .b7478Lufthansa),
         AircraftAppearance(kind: .b7879White), AircraftAppearance(kind: .b7879Lufthansa),
         AircraftAppearance(kind: .a220300)]

    static let appearancesByID = Dictionary(uniqueKeysWithValues: appearances.map { (id(for: $0), $0) })

    static func id(for appearance: AircraftAppearance) -> String { "demo-\(appearance.nodeName)" }

    // Two columns keep all models in the portrait map. Each aircraft flies the
    // same small orbit around its own center so the formation stays in frame.
    private static let lineup = appearances.enumerated().map { index, appearance in
        let middleRow = Double((appearances.count - 1) / 2) / 2
        let north = (middleRow - Double(index / 2)) * 685
        let lastRowHasOneAircraft = appearances.count % 2 == 1 && index == appearances.count - 1
        let east = lastRowHasOneAircraft ? 0 : (index.isMultiple(of: 2) ? -820.0 : 820.0)
        let center = GeoPoint.frankfurt.destination(meters: north, bearing: 0)
            .destination(meters: east, bearing: 90)
        return (id: id(for: appearance), callsign: "DEMO \(index + 1)", type: appearance.kind.icaoType, center: center)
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
