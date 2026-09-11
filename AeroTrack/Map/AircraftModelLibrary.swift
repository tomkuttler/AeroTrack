import Foundation
import SceneKit
import os

enum AircraftModelKind: String, CaseIterable, Sendable {
    case a320
    case a380
    case genericJet

    init(icaoType: String) {
        // The imported mesh represents the A320 ceo. Other family members and
        // the A20N retain the generic model until their own assets are available.
        switch icaoType.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "A320": self = .a320
        case "A388": self = .a380
        default: self = .genericJet
        }
    }

    var displayName: String {
        switch self {
        case .a320: "AI A320"
        case .a380: "Open-source A380"
        case .genericJet: "Generic jet model"
        }
    }

    var icaoType: String {
        switch self {
        case .a320: "A320"
        case .a380: "A388"
        case .genericJet: "B738"
        }
    }

    func nodeName(livery: AircraftLivery, a380Livery: A380Livery = .white) -> String {
        switch self {
        case .a320: "\(rawValue):\(livery.rawValue)"
        case .a380: "\(rawValue):\(a380Livery.rawValue)"
        case .genericJet: rawValue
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
