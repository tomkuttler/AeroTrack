import Foundation
import os

enum AircraftModelKind: String, CaseIterable, Decodable, Sendable {
    // Declaration order is the order of airframes in the demo lineup.
    case genericJet = "generic-jet"
    case a220100 = "A220-100"
    case a220300 = "A220-300"
    case a319100 = "A319-100"
    case a320200 = "A320-200"
    case a320neo = "A320neo"
    case a321 = "A321"
    case a321neo = "A321neo"
    case a330200 = "A330-200"
    case a330200f = "A330-200F"
    case a330300 = "A330-300"
    case a330800neo = "A330-800neo"
    case a330900neo = "A330-900neo"
    case a340300 = "A340-300"
    case a350900 = "A350-900"
    case a3501000 = "A350-1000"
    case a380 = "A380"
    case b737800 = "B737-800"
    case b737900 = "B737-900"
    case b737Max8 = "B737-MAX-8"
    case b7378200 = "B737-8200"
    case b737Max9 = "B737-MAX-9"
    case b747400 = "B747-400"
    case b7478 = "B747-8"
    case b767300 = "B767-300"
    case b777200er = "B777-200ER"
    case b777300er = "B777-300ER"
    case b777f = "B777F"
    case b7879 = "B787-9"
    case e190 = "E190"
    case e195 = "E195"
    case e195e2 = "E195-E2"

    // A332 defaults to the passenger A330-200 and B38M defaults to the MAX 8.
    static let airframesByICAOType = Dictionary(
        uniqueKeysWithValues: allCases
            .filter { $0 != .genericJet && $0 != .a330200f && $0 != .b7378200 }
            .map { ($0.icaoType, $0) }
    )

    init(icaoType: String) {
        let type = icaoType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self = Self.airframesByICAOType[type] ?? .genericJet
    }

    var displayName: String {
        switch self {
        case .b737800: "737-800"
        case .b737900: "737-900"
        case .b737Max8: "737 MAX 8"
        case .b7378200: "737-8200"
        case .b737Max9: "737 MAX 9"
        case .b747400: "747-400"
        case .b7478: "747-8"
        case .b767300: "767-300"
        case .b777200er: "777-200ER"
        case .b777300er: "777-300ER"
        case .b777f: "777 Freighter"
        case .b7879: "787-9"
        case .e190: "Embraer 190"
        case .e195: "Embraer 195"
        case .genericJet: "Generic jet model"
        default: rawValue
        }
    }

    var icaoType: String {
        switch self {
        case .a220100: "BCS1"
        case .a220300: "BCS3"
        case .a319100: "A319"
        case .a320200: "A320"
        case .a320neo: "A20N"
        case .a321: "A321"
        case .a321neo: "A21N"
        case .a330200, .a330200f: "A332"
        case .a330300: "A333"
        case .a330800neo: "A338"
        case .a330900neo: "A339"
        case .a340300: "A343"
        case .a350900: "A359"
        case .a3501000: "A35K"
        case .a380: "A388"
        case .b737800: "B738"
        case .b737900: "B739"
        case .b737Max8, .b7378200: "B38M"
        case .b737Max9: "B39M"
        case .b747400: "B744"
        case .b7478: "B748"
        case .b767300: "B763"
        case .b777200er: "B772"
        case .b777300er: "B77W"
        case .b777f: "B77L" // ICAO uses this code for both the 777F and 777-200LR.
        case .b7879: "B789"
        case .e190: "E190"
        case .e195: "E195"
        case .e195e2: "E295"
        case .genericJet: ""
        }
    }

    var isWidebody: Bool {
        switch self {
        case .a330200, .a330200f, .a330300, .a330800neo, .a330900neo, .a340300, .a350900, .a3501000,
             .a380, .b747400, .b7478, .b767300, .b777200er, .b777300er, .b777f, .b7879: true
        default: false
        }
    }
}

struct AircraftAppearance: Hashable, Sendable {
    let airframe: AircraftModelKind
    // The airframe USDZ supplies the default white paint.
    let liveryID: String?
    let condorStripeColor: CondorStripeColor?

    init(airframe: AircraftModelKind, liveryID: String? = nil, condorStripeColor: CondorStripeColor? = nil) {
        self.airframe = airframe
        self.liveryID = liveryID
        self.condorStripeColor = condorStripeColor
    }

    var id: String {
        let name = airframe.rawValue.lowercased()
        let color = condorStripeColor.map { "-\($0.rawValue)" } ?? ""
        return airframe == .genericJet ? name : "\(name)-\(liveryID ?? "white")\(color)"
    }

    func displayName(in catalog: LiveryCatalog = .bundled) -> String {
        guard airframe != .genericJet else { return airframe.displayName }
        let entry = catalog.entry(for: self)
        let color = condorStripeColor ?? entry?.defaultStripeColor
        let airline = entry?.displayName ?? "White"
        let paint = color.map { "\(airline) \($0.displayName)" } ?? airline
        return "\(airframe.displayName) · \(paint)"
    }
}

struct LiveryCatalog: Sendable {
    struct Entry: Decodable, Sendable {
        let airframe: AircraftModelKind
        let id: String
        let displayName: String
        // Relative to Liveries. Textures and decals are relative to this file.
        let materials: String
        let decals: String?
        // Relative to the directory of the main material recipe.
        let decalMaterials: String?
        let defaultStripeColor: CondorStripeColor?

        var appearance: AircraftAppearance { .init(airframe: airframe, liveryID: id) }
    }

    static let bundled = LiveryCatalog(bundle: .main)
    // ICAO operator designators from FAA Order JO 7340.2, chapter 3.
    private static let liveriesByCallsignPrefix = [
        "AUA": "austrian", "BEL": "brussels-airlines", "CFG": "condor", "DLA": "air-dolomiti",
        "DLH": "lufthansa", "EDW": "edelweiss", "EWG": "eurowings", "EWL": "eurowings",
        "EJU": "easyjet", "EZS": "easyjet", "EZY": "easyjet",
        "GEC": "lufthansa-cargo", "ITY": "ita-airways", "LHX": "lufthansa-city",
        "OCN": "discover", "PGT": "pegasus-airlines", "RYR": "ryanair", "SWR": "swiss", "SXS": "sunexpress",
        "THY": "turkish-airlines", "TKC": "turkish-cargo", "TUI": "tuifly", "WZZ": "wizz-air"
    ]

    // Verified aircraft paint schemes. Sources are in LIVERIES.md.
    private static let liveriesByRegistration: [String: AircraftAppearance] = [
        "DABPU": .init(airframe: .b7879, liveryID: "lufthansa-100"),
        "DABYN": .init(airframe: .b7478, liveryID: "lufthansa-100"),
        "DAIFA": .init(airframe: .a3501000, liveryID: "lufthansa-100"),
        "DAIJP": .init(airframe: .a320neo, liveryID: "lufthansa-city"),
        "DAIMH": .init(airframe: .a380, liveryID: "lufthansa-100"),
        "DAIND": .init(airframe: .a320neo, liveryID: "lufthansa-100"),
        "DAING": .init(airframe: .a320neo, liveryID: "lufthansa-100"),
        "DAIUR": .init(airframe: .a320200, liveryID: "discover"),
        "DAIXL": .init(airframe: .a350900, liveryID: "lufthansa-100"),
        "HBIFB": .init(airframe: .a350900, liveryID: "swiss"),
        "HBIHD": .init(airframe: .a350900, liveryID: "edelweiss"),
        "HBIHF": .init(airframe: .a350900, liveryID: "edelweiss")
    ]

    // Known factory-built freighters with the shared A332 designator. See LIVERIES.md.
    private static let a330FreighterRegistrations: Set<String> = [
        "FHMRI", "HALHU", "TCJCI", "TCJDO", "TCJDP", "TCJDR", "TCJDS", "TCJOO", "TCJOU", "TCJOV"
    ]

    let entries: [Entry]
    private let entriesByAppearance: [AircraftAppearance: Entry]

    init(bundle: Bundle) {
        do {
            guard let url = bundle.url(forResource: "catalog", withExtension: "json", subdirectory: "Liveries") else {
                throw CatalogError.missingCatalog
            }
            try self.init(data: Data(contentsOf: url))
        } catch {
            Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                .error("Livery catalog unavailable; using base paint: \(error.localizedDescription)")
            self.init(entries: [], entriesByAppearance: [:])
        }
    }

    init(data: Data) throws {
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        var entriesByAppearance: [AircraftAppearance: Entry] = [:]
        for entry in entries {
            guard entry.airframe != .genericJet, entry.id != "white",
                  entry.id.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil else {
                throw CatalogError.invalidLivery(entry.appearance.id)
            }
            if entriesByAppearance.updateValue(entry, forKey: entry.appearance) != nil {
                throw CatalogError.duplicateLivery(entry.appearance.id)
            }
        }
        self.init(entries: entries, entriesByAppearance: entriesByAppearance)
    }

    private init(entries: [Entry], entriesByAppearance: [AircraftAppearance: Entry]) {
        self.entries = entries
        self.entriesByAppearance = entriesByAppearance
    }

    func entry(for appearance: AircraftAppearance) -> Entry? {
        entriesByAppearance[.init(airframe: appearance.airframe, liveryID: appearance.liveryID)]
    }

    func liveAppearance(for flight: Flight) -> AircraftAppearance {
        let reportedAirframe = AircraftModelKind(icaoType: flight.aircraftType)
        let registration = flight.registration.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        let airframe: AircraftModelKind = reportedAirframe == .a330200 && Self.a330FreighterRegistrations.contains(registration)
            ? .a330200f : reportedAirframe
        let base = AircraftAppearance(airframe: airframe)
        guard airframe != .genericJet else { return base }

        if let confirmed = Self.liveriesByRegistration[registration], confirmed.airframe == airframe {
            return entry(for: confirmed)?.appearance ?? base
        }
        if let (confirmedAirframe, color) = CondorStripeColor.registrations[registration],
           airframe == confirmedAirframe,
           let condor = entry(for: .init(airframe: airframe, liveryID: "condor")),
           let defaultColor = condor.defaultStripeColor {
            return .init(airframe: airframe, liveryID: condor.id, condorStripeColor: color == defaultColor ? nil : color)
        }

        let callsign = flight.callsign.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard callsign != registration,
              let match = callsign.wholeMatch(of: /([A-Z]{3})(?=[A-Z0-9]*[0-9])[A-Z0-9]{1,5}/),
              let liveryID = Self.liveriesByCallsignPrefix[String(match.1)] else { return base }
        let variant: AircraftModelKind = airframe == .b737Max8 && liveryID == "ryanair" ? .b7378200 : airframe
        let isTurkishFreighter = liveryID == "turkish-airlines" && (variant == .a330200f || variant == .b777f)
        let paint = isTurkishFreighter ? "turkish-cargo" : liveryID
        return entry(for: .init(airframe: variant, liveryID: paint))?.appearance
            ?? .init(airframe: variant)
    }

    private enum CatalogError: LocalizedError {
        case missingCatalog
        case invalidLivery(String)
        case duplicateLivery(String)

        var errorDescription: String? {
            switch self {
            case .missingCatalog: "Missing Liveries/catalog.json"
            case .invalidLivery(let id): "Invalid livery ID: \(id)"
            case .duplicateLivery(let id): "Duplicate livery: \(id)"
            }
        }
    }
}
