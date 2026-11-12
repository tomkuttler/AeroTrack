import Foundation
import CoreGraphics
import ImageIO
import SceneKit
import UIKit
import os

/// Flight nodes clone cached templates and share their geometry and materials.
@MainActor
final class AircraftModelLibrary {
    enum TextureResolution {
        case original, map
    }

    private let bundle: Bundle
    private let catalog: LiveryCatalog
    private let textureResolution: TextureResolution
    private let genericJet = AircraftModel.make()
    private var airframeTemplates: [AircraftModelKind: SCNNode] = [:]
    private var liveryTemplates: [AircraftAppearance: SCNNode] = [:]

    init(bundle: Bundle = .main, catalog: LiveryCatalog? = nil, textureResolution: TextureResolution = .original) {
        self.bundle = bundle
        self.catalog = catalog ?? (bundle.bundleURL == Bundle.main.bundleURL ? .bundled : LiveryCatalog(bundle: bundle))
        self.textureResolution = textureResolution
    }

    func makeNode(for appearance: AircraftAppearance) -> SCNNode {
        let template = template(for: appearance)
        let node = template.clone()
        node.name = appearance.id
        return node
    }

    private func template(for appearance: AircraftAppearance) -> SCNNode {
        let airframe = airframeTemplate(for: appearance.airframe)
        guard airframe !== genericJet, let entry = catalog.entry(for: appearance) else { return airframe }
        if let cached = liveryTemplates[appearance] { return cached }
        let painted = loadLivery(entry, for: airframe, stripeColor: appearance.condorStripeColor)
        liveryTemplates[appearance] = painted
        return painted
    }

    private func airframeTemplate(for kind: AircraftModelKind) -> SCNNode {
        guard kind != .genericJet else { return genericJet }
        if let cached = airframeTemplates[kind] { return cached }
        let airframe = loadAirframe(kind.rawValue) ?? genericJet
        airframeTemplates[kind] = airframe
        return airframe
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
        let stripeMask: String?
        var baseColorLinearP3: [CGFloat]?
        var roughness: Double?
        var metalness: Double?
        var emissionUsesBaseColor: Bool?
    }

    private func loadLivery(_ entry: LiveryCatalog.Entry, for airframe: SCNNode,
                            stripeColor: CondorStripeColor?) -> SCNNode {
        let delta: (Int, Int, Int)?
        if let source = entry.defaultStripeColor?.rgb, let target = stripeColor?.rgb {
            delta = (target.0 - source.0, target.1 - source.1, target.2 - source.2)
        } else {
            delta = nil
        }
        do {
            let path = entry.materials as NSString
            let subdirectory = path.deletingLastPathComponent
            let folder = subdirectory.isEmpty ? "Liveries" : "Liveries/\(subdirectory)"
            let overrides = try materialRecipe(path.lastPathComponent, in: folder)
            let painted = try applyingLivery(overrides, in: folder, to: airframe, stripeDelta: delta)
            if let decals = entry.decals {
                let url = try liveryResource(decals, in: folder)
                let decalNode = try Self.loadScene(at: url)
                if let recipe = entry.decalMaterials {
                    let decalOverrides = try materialRecipe(recipe, in: folder)
                    painted.addChildNode(try applyingLivery(decalOverrides, in: folder, to: decalNode, stripeDelta: delta))
                } else {
                    painted.addChildNode(decalNode)
                }
            }
            return painted
        } catch {
            Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                .error("\(entry.appearance.id) paint unavailable: \(error.localizedDescription)")
            return stripeColor == nil ? airframe : template(for: entry.appearance)
        }
    }

    private func materialRecipe(_ filename: String, in folder: String) throws -> [String: MaterialOverride] {
        let url = try liveryResource(filename, in: folder)
        return try JSONDecoder().decode([String: MaterialOverride].self, from: Data(contentsOf: url))
    }

    private func applyingLivery(_ overrides: [String: MaterialOverride], in folder: String, to airframe: SCNNode,
                                stripeDelta: (Int, Int, Int)?) throws -> SCNNode {
        var recolored: [[URL]: UIImage] = [:]
        let baseColors = try overrides.compactMapValues { material -> Any? in
            if let texture = material.baseColor {
                let url = try liveryResource(texture, in: folder)
                guard let stripeDelta, let mask = material.stripeMask else { return url }
                let maskURL = try liveryResource(mask, in: folder)
                let key = [url, maskURL]
                if let cached = recolored[key] { return cached }
                let painted = try UIImage(cgImage: Self.recoloredTexture(url, mask: maskURL, delta: stripeDelta))
                recolored[key] = painted
                return painted
            }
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

    private static let rgba = CGBitmapInfo.byteOrder32Big.union(
        CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    )

    private static func recoloredTexture(_ textureURL: URL, mask maskURL: URL,
                                         delta: (Int, Int, Int)) throws -> CGImage {
        guard let texture = decodeImage(textureURL),
              let mask = decodeImage(maskURL), texture.width == mask.width, texture.height == mask.height,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let colorContext = rasterize(texture, in: space),
              let maskContext = rasterize(mask, in: space),
              let pixels = colorContext.data?.assumingMemoryBound(to: UInt8.self),
              let weights = maskContext.data?.assumingMemoryBound(to: UInt8.self) else {
            throw AssetError.invalidStripeMask(maskURL.lastPathComponent)
        }
        let byteCount = texture.width * texture.height * 4
        let adjustments = (0 ... 255).map { weight in
            let fraction = Double(weight) / 255
            return (Int((Double(delta.0) * fraction).rounded()),
                    Int((Double(delta.1) * fraction).rounded()),
                    Int((Double(delta.2) * fraction).rounded()))
        }
        for offset in stride(from: 0, to: byteCount, by: 4) where weights[offset] != 0 {
            let alpha = Int(pixels[offset + 3])
            let change = adjustments[(Int(weights[offset]) * alpha + 127) / 255]
            pixels[offset] = UInt8(clamping: min(alpha, Int(pixels[offset]) + change.0))
            pixels[offset + 1] = UInt8(clamping: min(alpha, Int(pixels[offset + 1]) + change.1))
            pixels[offset + 2] = UInt8(clamping: min(alpha, Int(pixels[offset + 2]) + change.2))
        }
        guard let recolored = colorContext.makeImage() else {
            throw AssetError.invalidStripeMask(maskURL.lastPathComponent)
        }
        return recolored
    }

    private static func decodeImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func rasterize(_ image: CGImage, in space: CGColorSpace) -> CGContext? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: space, bitmapInfo: rgba.rawValue) else {
            return nil
        }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context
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
        guard let url = resourceURL(filename, subdirectory: folder) else {
            throw AssetError.missingFile("\(folder)/\(filename)")
        }
        return url
    }

    private func loadAirframe(_ name: String) -> SCNNode? {
        do {
            let filename = "\(name).usdz"
            guard let url = resourceURL(filename) ?? resourceURL(filename, subdirectory: "Aircraft") else {
                throw AssetError.missingFile(filename)
            }
            let node = try Self.loadScene(at: url)
            guard Self.airframeGeometry(in: node) != nil else { throw AssetError.missingGeometry }
            return node
        } catch {
            Logger(subsystem: "com.tomkuttler.AeroTrack", category: "AircraftAssets")
                .error("\(name) unavailable; using generic jet: \(error.localizedDescription)")
            return nil
        }
    }

    private func resourceURL(_ filename: String, subdirectory: String? = nil) -> URL? {
        if textureResolution == .map {
            let folder = subdirectory.map { "MapAircraft/\($0)" } ?? "MapAircraft"
            if let variant = bundle.url(forResource: filename, withExtension: nil, subdirectory: folder) {
                return variant
            }
        }
        return bundle.url(forResource: filename, withExtension: nil, subdirectory: subdirectory)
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
        case invalidStripeMask(String)
        var errorDescription: String? {
            switch self {
            case .missingFile(let filename): "Missing \(filename)"
            case .missingGeometry: "The aircraft asset has no mesh geometry"
            case .missingMaterial(let name): "The aircraft asset has no \(name) material"
            case .invalidBaseColor: "The livery's solid color must contain three linear Display P3 components"
            case .invalidStripeMask(let filename): "Invalid Condor stripe mask \(filename)"
            }
        }
    }
}
