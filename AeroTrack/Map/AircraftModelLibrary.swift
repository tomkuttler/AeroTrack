import Foundation
import SceneKit
import os

enum AircraftModelKind: String, CaseIterable, Sendable {
    case a220300
    case a319
    case a319Lufthansa
    case a320
    case importedA320
    case importedA320Lufthansa
    case a320neo
    case a320neoWhite
    case a321
    case a321Lufthansa
    case a330Lufthansa
    case a330White
    case a340Lufthansa
    case a340White
    case a350900Lufthansa
    case a350900White
    case a350
    case a350Lufthansa
    case a380
    case b7478Lufthansa
    case b7478White
    case b7879Lufthansa
    case b7879White
    case genericJet

    init(icaoType: String, useImportedA320: Bool = true, useLufthansaA321: Bool = false,
         useLufthansaA319: Bool = false, useLufthansaA320neo: Bool = false,
         useLufthansaA320: Bool = false, useLufthansaA330: Bool = false,
         useLufthansaA340: Bool = false, useLufthansaA350: Bool = false,
         useLufthansaA350900: Bool = false, useLufthansaB7478: Bool = false,
         useLufthansaB7879: Bool = false) {
        switch icaoType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "BCS3": self = .a220300
        case "A319": self = useLufthansaA319 ? .a319Lufthansa : .a319
        case "A320":
            if useImportedA320 { self = useLufthansaA320 ? .importedA320Lufthansa : .importedA320 }
            else { self = .a320 }
        case "A20N": self = useLufthansaA320neo ? .a320neo : .a320neoWhite
        case "A321": self = useLufthansaA321 ? .a321Lufthansa : .a321
        case "A333": self = useLufthansaA330 ? .a330Lufthansa : .a330White
        case "A346": self = useLufthansaA340 ? .a340Lufthansa : .a340White
        case "A359": self = useLufthansaA350900 ? .a350900Lufthansa : .a350900White
        case "A35K": self = useLufthansaA350 ? .a350Lufthansa : .a350
        case "A388": self = .a380
        case "B748": self = useLufthansaB7478 ? .b7478Lufthansa : .b7478White
        case "B789": self = useLufthansaB7879 ? .b7879Lufthansa : .b7879White
        default: self = .genericJet
        }
    }

    var displayName: String {
        switch self {
        case .a220300: "A220-300 · White"
        case .a319: "A319 · Generic"
        case .a319Lufthansa: "A319 · Lufthansa"
        case .a320: "AI A320"
        case .importedA320: "A320 · White"
        case .importedA320Lufthansa: "A320 · Lufthansa"
        case .a320neo: "A320neo · Lufthansa"
        case .a320neoWhite: "A320neo · White"
        case .a321: "A321 · Generic"
        case .a321Lufthansa: "A321 · Lufthansa"
        case .a330Lufthansa: "A330-300 · Lufthansa"
        case .a330White: "A330-300 · White"
        case .a340Lufthansa: "A340-600 · Lufthansa"
        case .a340White: "A340-600 · White"
        case .a350900Lufthansa: "A350-900 · Lufthansa"
        case .a350900White: "A350-900 · White"
        case .a350: "A350-1000 · White"
        case .a350Lufthansa: "A350-1000 · Lufthansa"
        case .a380: "Open-source A380"
        case .b7478Lufthansa: "747-8 · Lufthansa"
        case .b7478White: "747-8 · White"
        case .b7879Lufthansa: "787-9 · Lufthansa"
        case .b7879White: "787-9 · White"
        case .genericJet: "Generic jet model"
        }
    }

    var icaoType: String {
        switch self {
        case .a220300: "BCS3"
        case .a319, .a319Lufthansa: "A319"
        case .a320, .importedA320, .importedA320Lufthansa: "A320"
        case .a320neo, .a320neoWhite: "A20N"
        case .a321, .a321Lufthansa: "A321"
        case .a330Lufthansa, .a330White: "A333"
        case .a340Lufthansa, .a340White: "A346"
        case .a350900Lufthansa, .a350900White: "A359"
        case .a350, .a350Lufthansa: "A35K"
        case .a380: "A388"
        case .b7478Lufthansa, .b7478White: "B748"
        case .b7879Lufthansa, .b7879White: "B789"
        case .genericJet: "B738"
        }
    }

    func nodeName(livery: AircraftLivery, a380Livery: A380Livery = .white) -> String {
        switch self {
        case .a320: "\(rawValue):\(livery.rawValue)"
        case .a380: "\(rawValue):\(a380Livery.rawValue)"
        default: rawValue
        }
    }

    var isWidebody: Bool {
        switch self {
        case .a330Lufthansa, .a330White, .a340Lufthansa, .a340White,
             .a350900Lufthansa, .a350900White, .a350, .a350Lufthansa, .a380,
             .b7478Lufthansa, .b7478White, .b7879Lufthansa, .b7879White: true
        default: false
        }
    }
}

enum A380Livery: String, CaseIterable, Identifiable, Sendable {
    case white, lufthansa
    var id: String { rawValue }
    var displayName: String { self == .white ? "White" : "Lufthansa" }
}

enum AircraftLivery: String, CaseIterable, Identifiable, Sendable {
    case lufthansa, airbus, neutral

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .lufthansa: "Lufthansa"
        case .airbus: "Airbus house style"
        case .neutral: "Neutral"
        }
    }
}

struct AircraftAppearance: Sendable {
    let kind: AircraftModelKind
    var livery: AircraftLivery = .neutral
    var a380Livery: A380Livery = .white

    var nodeName: String { kind.nodeName(livery: livery, a380Livery: a380Livery) }

    var displayName: String {
        switch kind {
        case .a320: "\(kind.displayName) · \(livery.displayName)"
        case .a380: "A380 · \(a380Livery.displayName)"
        default: kind.displayName
        }
    }
}

/// Loads each airframe once; flight nodes share immutable geometry and materials.
/// Each painted variant owns its geometry/materials; switching paint never mutates
/// a shared neutral template or another aircraft's material assignment.
@MainActor
final class AircraftModelLibrary {
    private let templates: [AircraftModelKind: SCNNode]
    private var paintedTemplates: [AircraftLivery: SCNNode] = [:]
    private let a380Templates: [A380Livery: SCNNode]
    private let bundle: Bundle
    let hasA320Asset: Bool
    var hasA380Assets: Bool { a380Templates.count == A380Livery.allCases.count }

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        let generic = AircraftModel.make()
        var templates: [AircraftModelKind: SCNNode] = [.genericJet: generic]
        do {
            let detailed = try Self.load("A320", bundle: bundle)
            let medium = try Self.load("A320-medium", bundle: bundle)
            let low = try Self.load("A320-low", bundle: bundle)
            guard let geometry = Self.airframeGeometry(in: detailed),
                  let mediumGeometry = Self.airframeGeometry(in: medium),
                  let lowGeometry = Self.airframeGeometry(in: low) else {
                throw AssetError.missingGeometry
            }
            // Keep the original shape at close range and select smaller meshes
            // by projected screen size, including the current magnification.
            geometry.levelsOfDetail = [
                SCNLevelOfDetail(geometry: mediumGeometry, screenSpaceRadius: 160),
                SCNLevelOfDetail(geometry: lowGeometry, screenSpaceRadius: 60)
            ]
            templates[.a320] = detailed
            hasA320Asset = true
        } catch {
            Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                .error("A320 asset unavailable; using generic jet: \(error.localizedDescription)")
            hasA320Asset = false
        }
        let importedAssets: [(AircraftModelKind, String)] = [
            (.a220300, "OpenSource-A220-300-white"),
            (.a319, "OpenSource-A319-generic"),
            (.a319Lufthansa, "OpenSource-A319-lufthansa"),
            (.importedA320, "OpenSource-A320-white"),
            (.importedA320Lufthansa, "OpenSource-A320-lufthansa"),
            (.a320neo, "OpenSource-A320neo-lufthansa"),
            (.a320neoWhite, "OpenSource-A320neo-white"),
            (.a321, "OpenSource-A321-generic"),
            (.a321Lufthansa, "OpenSource-A321-lufthansa"),
            (.a330Lufthansa, "OpenSource-A330-lufthansa"),
            (.a330White, "OpenSource-A330-white"),
            (.a340Lufthansa, "OpenSource-A340-lufthansa"),
            (.a340White, "OpenSource-A340-white"),
            (.a350900Lufthansa, "OpenSource-A350-900-lufthansa"),
            (.a350900White, "OpenSource-A350-900-white"),
            (.a350, "OpenSource-A350-1000"),
            (.a350Lufthansa, "OpenSource-A350-1000-lufthansa"),
            (.b7478Lufthansa, "OpenSource-B747-8-lufthansa"),
            (.b7478White, "OpenSource-B747-8-white"),
            (.b7879Lufthansa, "OpenSource-B787-9-lufthansa"),
            (.b7879White, "OpenSource-B787-9-white")
        ]
        for (kind, name) in importedAssets {
            do {
                let node = try Self.load(name, bundle: bundle, neutralPaint: false)
                guard Self.airframeGeometry(in: node) != nil else { throw AssetError.missingGeometry }
                templates[kind] = node
            } catch {
                Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                    .error("\(name) unavailable; using generic jet: \(error.localizedDescription)")
            }
        }
        self.templates = templates
        var a380Templates: [A380Livery: SCNNode] = [:]
        for livery in A380Livery.allCases {
            do {
                a380Templates[livery] = try Self.load("OpenSource-A380-\(livery.rawValue)", bundle: bundle, neutralPaint: false)
            } catch {
                Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                    .error("A380 asset unavailable; using generic jet: \(error.localizedDescription)")
            }
        }
        self.a380Templates = a380Templates
    }

    func makeNode(for kind: AircraftModelKind, livery: AircraftLivery = .neutral, a380Livery: A380Livery = .white) -> SCNNode {
        var template = templates[kind] ?? templates[.genericJet]!
        if kind == .a380 { template = a380Templates[a380Livery] ?? template }
        if kind == .a320, livery != .neutral {
            if let painted = paintedTemplates[livery] {
                template = painted
            } else {
                do {
                    let painted = try Self.load("A320-\(livery.rawValue)", bundle: bundle, neutralPaint: false)
                    guard let geometry = Self.airframeGeometry(in: painted),
                          !geometry.sources(for: .texcoord).isEmpty else { throw AssetError.missingGeometry }
                    template = painted
                } catch {
                    Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                        .error("Painted A320 unavailable; using neutral: \(error.localizedDescription)")
                }
                paintedTemplates[livery] = template
            }
        }
        let node = template.clone()
        node.name = kind.nodeName(livery: livery, a380Livery: a380Livery)
        return node
    }

    static func airframeGeometry(in node: SCNNode) -> SCNGeometry? {
        if let geometry = node.geometry { return geometry }
        for child in node.childNodes {
            if let geometry = airframeGeometry(in: child) { return geometry }
        }
        return nil
    }

    private static func load(_ name: String, bundle: Bundle, neutralPaint: Bool = true) throws -> SCNNode {
        guard let url = bundle.url(forResource: name, withExtension: "usdz")
            ?? bundle.url(forResource: name, withExtension: "usdz", subdirectory: "Aircraft") else {
            throw AssetError.missingFile(name)
        }
        let scene = try SCNScene(url: url, options: nil)
        let root = SCNNode()
        for child in Array(scene.rootNode.childNodes) { root.addChildNode(child) }
        guard neutralPaint else { return root }
        // Source was untextured. Use a restrained neutral material; no invented
        // airline paint or window decals are added to the generated geometry.
        let paint = SCNMaterial()
        paint.name = "NeutralPaint"
        paint.lightingModel = .physicallyBased
        paint.diffuse.contents = CGColor(red: 0.78, green: 0.83, blue: 0.88, alpha: 1)
        paint.metalness.contents = 0.15
        paint.roughness.contents = 0.5
        root.enumerateChildNodes { node, _ in node.geometry?.materials = [paint] }
        return root
    }

    private enum AssetError: LocalizedError {
        case missingFile(String)
        case missingGeometry
        var errorDescription: String? {
            switch self {
            case .missingFile(let name): "Missing \(name).usdz"
            case .missingGeometry: "The aircraft asset has no mesh geometry"
            }
        }
    }
}
