import Foundation
import SceneKit
import os

enum AircraftModelKind: String, CaseIterable, Sendable {
    case a220300
    case a319
    case a319Lufthansa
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

    init(icaoType: String, useLufthansaA321: Bool = false,
         useLufthansaA319: Bool = false, useLufthansaA320neo: Bool = false,
         useLufthansaA320: Bool = false, useLufthansaA330: Bool = false,
         useLufthansaA340: Bool = false, useLufthansaA350: Bool = false,
         useLufthansaA350900: Bool = false, useLufthansaB7478: Bool = false,
         useLufthansaB7879: Bool = false) {
        switch icaoType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "BCS3": self = .a220300
        case "A319": self = useLufthansaA319 ? .a319Lufthansa : .a319
        case "A320": self = useLufthansaA320 ? .importedA320Lufthansa : .importedA320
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
        case .importedA320, .importedA320Lufthansa: "A320"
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

    func nodeName(a380Livery: A380Livery) -> String {
        self == .a380 ? "\(rawValue):\(a380Livery.rawValue)" : rawValue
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

struct AircraftAppearance: Sendable {
    let kind: AircraftModelKind
    var a380Livery: A380Livery = .white

    var nodeName: String { kind.nodeName(a380Livery: a380Livery) }

    var displayName: String {
        switch kind {
        case .a380: "A380 · \(a380Livery.displayName)"
        default: kind.displayName
        }
    }
}

/// Flight nodes clone cached templates and share their geometry and materials.
@MainActor
final class AircraftModelLibrary {
    private let bundle: Bundle
    private let templates: [AircraftModelKind: SCNNode]
    private let a380Templates: [A380Livery: SCNNode]
    var hasA380Assets: Bool { a380Templates.count == A380Livery.allCases.count }

    private lazy var a319Airframe = loadAirframe("A319")
    private lazy var a320Airframe = loadAirframe("A320")
    private lazy var a320neoAirframe = loadAirframe("A320neo")
    private lazy var a321Airframe = loadAirframe("A321")
    private lazy var a330Airframe = loadAirframe("A330")
    private lazy var a340Airframe = loadAirframe("A340")
    private lazy var a350900Airframe = loadAirframe("A350-900")
    private lazy var a3501000Airframe = loadAirframe("A350-1000")
    private lazy var a319Lufthansa = loadLivery("A319-lufthansa", for: a319Airframe)
    private lazy var a320neoLufthansa = loadLivery("A320neo-lufthansa", for: a320neoAirframe)
    private lazy var a321Lufthansa = loadLivery("A321-lufthansa", for: a321Airframe)
    private lazy var a330Lufthansa = loadLivery("A330-lufthansa", for: a330Airframe)
    private lazy var a340Lufthansa = loadLivery("A340-lufthansa", for: a340Airframe)
    private lazy var a350900Lufthansa = loadLivery("A350-900-lufthansa", for: a350900Airframe, decals: "decals.usdz")
    private lazy var a3501000Lufthansa = loadLivery("A350-1000-lufthansa", for: a3501000Airframe)

    private lazy var a320Lufthansa: SCNNode? = {
        guard let airframe = a320Airframe else { return nil }
        do {
            let paint = MaterialOverride(baseColor: "A320-lufthansa-basecolor.png")
            return try applyingLivery(["M0": paint], in: "Liveries", to: airframe)
        } catch {
            Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                .error("A320 Lufthansa paint unavailable; using white: \(error.localizedDescription)")
            return airframe
        }
    }()

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        let generic = AircraftModel.make()
        var templates: [AircraftModelKind: SCNNode] = [.genericJet: generic]
        let importedAssets: [(AircraftModelKind, String)] = [
            (.a220300, "A220-300-white"),
            (.b7478Lufthansa, "B747-8-lufthansa"),
            (.b7478White, "B747-8-white"),
            (.b7879Lufthansa, "B787-9-lufthansa"),
            (.b7879White, "B787-9-white")
        ]
        for (kind, name) in importedAssets {
            do {
                let node = try Self.load(name, bundle: bundle)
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
                a380Templates[livery] = try Self.load("A380-\(livery.rawValue)", bundle: bundle)
            } catch {
                Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                    .error("A380 asset unavailable; using generic jet: \(error.localizedDescription)")
            }
        }
        self.a380Templates = a380Templates
    }

    func makeNode(for kind: AircraftModelKind, a380Livery: A380Livery = .white) -> SCNNode {
        let template = switch kind {
        case .a319: a319Airframe
        case .a319Lufthansa: a319Lufthansa
        case .importedA320: a320Airframe
        case .importedA320Lufthansa: a320Lufthansa
        case .a320neoWhite: a320neoAirframe
        case .a320neo: a320neoLufthansa
        case .a321: a321Airframe
        case .a321Lufthansa: a321Lufthansa
        case .a330White: a330Airframe
        case .a330Lufthansa: a330Lufthansa
        case .a340White: a340Airframe
        case .a340Lufthansa: a340Lufthansa
        case .a350900White: a350900Airframe
        case .a350900Lufthansa: a350900Lufthansa
        case .a350: a3501000Airframe
        case .a350Lufthansa: a3501000Lufthansa
        case .a380: a380Templates[a380Livery]
        default: templates[kind]
        }
        let node = (template ?? templates[.genericJet]!).clone()
        node.name = kind.nodeName(a380Livery: a380Livery)
        return node
    }

    static func airframeGeometry(in node: SCNNode) -> SCNGeometry? {
        if let geometry = node.geometry { return geometry }
        for child in node.childNodes {
            if let geometry = airframeGeometry(in: child) { return geometry }
        }
        return nil
    }

    private struct MaterialOverride: Decodable {
        let baseColor: String?
        var baseColorLinearP3: [CGFloat]?
        var roughness: Double?
        var metalness: Double?
        var emissionUsesBaseColor: Bool?
    }

    private func loadLivery(_ name: String, for airframe: SCNNode?, decals: String? = nil) -> SCNNode? {
        guard let airframe else { return nil }
        do {
            let folder = "Liveries/\(name)"
            let recipe = try liveryResource("materials.json", in: folder)
            let overrides = try JSONDecoder().decode([String: MaterialOverride].self, from: Data(contentsOf: recipe))
            let painted = try applyingLivery(overrides, in: folder, to: airframe)
            if let decals {
                let url = try liveryResource(decals, in: folder)
                painted.addChildNode(try Self.loadScene(at: url))
            }
            return painted
        } catch {
            Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                .error("\(name) paint unavailable; using base paint: \(error.localizedDescription)")
            return airframe
        }
    }

    private func applyingLivery(_ overrides: [String: MaterialOverride], in folder: String, to airframe: SCNNode) throws -> SCNNode {
        let baseColors = try overrides.compactMapValues { material -> Any? in
            if let texture = material.baseColor { return try liveryResource(texture, in: folder) }
            guard let components = material.baseColorLinearP3 else { return nil }
            guard components.count == 3, let space = CGColorSpace(name: CGColorSpace.linearDisplayP3),
                  let color = CGColor(colorSpace: space, components: components + [1]) else {
                throw AssetError.invalidBaseColor
            }
            return color
        }
        let painted = airframe.clone()
        var unmatched = Set(overrides.keys)
        painted.enumerateChildNodes { part, _ in
            guard let geometry = part.geometry,
                  geometry.materials.contains(where: { overrides[$0.name ?? ""] != nil }) else { return }
            // SceneKit geometry copies share vertex data and can have their own materials.
            let copy = geometry.copy() as! SCNGeometry
            copy.materials = geometry.materials.map { material in
                guard let name = material.name, let override = overrides[name] else { return material }
                let paint = material.copy() as! SCNMaterial
                if let baseColor = baseColors[name] { paint.diffuse.contents = baseColor }
                if let roughness = override.roughness { paint.roughness.contents = NSNumber(value: roughness) }
                if let metalness = override.metalness { paint.metalness.contents = NSNumber(value: metalness) }
                if override.emissionUsesBaseColor == true { Self.useBaseColorForEmission(on: paint) }
                unmatched.remove(name)
                return paint
            }
            part.geometry = copy
        }
        if let name = unmatched.sorted().first { throw AssetError.missingMaterial(name) }
        return painted
    }

    private static func useBaseColorForEmission(on material: SCNMaterial) {
        let baseColor = material.diffuse
        let emission = material.emission
        emission.contents = baseColor.contents
        emission.contentsTransform = baseColor.contentsTransform
        emission.mappingChannel = baseColor.mappingChannel
        emission.wrapS = baseColor.wrapS
        emission.wrapT = baseColor.wrapT
        emission.minificationFilter = baseColor.minificationFilter
        emission.magnificationFilter = baseColor.magnificationFilter
        emission.mipFilter = baseColor.mipFilter
        emission.maxAnisotropy = baseColor.maxAnisotropy
        emission.textureComponents = baseColor.textureComponents
    }

    private func liveryResource(_ filename: String, in folder: String) throws -> URL {
        guard let url = bundle.url(forResource: filename, withExtension: nil, subdirectory: folder) else {
            throw AssetError.missingFile("\(folder)/\(filename)")
        }
        return url
    }

    private func loadAirframe(_ name: String) -> SCNNode? {
        do {
            let node = try Self.load(name, bundle: bundle)
            guard Self.airframeGeometry(in: node) != nil else { throw AssetError.missingGeometry }
            return node
        } catch {
            Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                .error("\(name) unavailable; using generic jet: \(error.localizedDescription)")
            return nil
        }
    }

    private static func load(_ name: String, bundle: Bundle) throws -> SCNNode {
        guard let url = bundle.url(forResource: name, withExtension: "usdz")
            ?? bundle.url(forResource: name, withExtension: "usdz", subdirectory: "Aircraft") else {
            throw AssetError.missingFile("\(name).usdz")
        }
        return try loadScene(at: url)
    }

    private static func loadScene(at url: URL) throws -> SCNNode {
        let scene = try SCNScene(url: url, options: nil)
        let root = SCNNode()
        for child in Array(scene.rootNode.childNodes) { root.addChildNode(child) }
        return root
    }

    private enum AssetError: LocalizedError {
        case missingFile(String)
        case missingGeometry
        case missingMaterial(String)
        case invalidBaseColor
        var errorDescription: String? {
            switch self {
            case .missingFile(let filename): "Missing \(filename)"
            case .missingGeometry: "The aircraft asset has no mesh geometry"
            case .missingMaterial(let name): "The aircraft asset has no \(name) material"
            case .invalidBaseColor: "The livery's solid color must contain three linear Display P3 components"
            }
        }
    }
}
