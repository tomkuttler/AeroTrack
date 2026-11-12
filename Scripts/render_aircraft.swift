import AppKit
import SceneKit
import Metal

let arguments = CommandLine.arguments
let scene = try SCNScene(url: URL(fileURLWithPath: arguments[1]), options: nil)
let bounds = scene.rootNode.boundingBox
let framing = max(bounds.max.x - bounds.min.x, bounds.max.z - bounds.min.z) * 0.62
let paint = SCNMaterial()
paint.diffuse.contents = NSColor(calibratedRed: 0.72, green: 0.79, blue: 0.85, alpha: 1)
paint.lightingModel = .physicallyBased
paint.roughness.contents = 0.55
if !arguments.contains("--keep-materials") {
    scene.rootNode.enumerateChildNodes { node, _ in
        if let geometry = node.geometry { geometry.materials = [paint] }
    }
}
// Apply the default colors in the same external material recipes as the app.
func applyRecipe(_ filename: String, in folder: URL, to root: SCNNode) throws {
    let data = try Data(contentsOf: folder.appendingPathComponent(filename))
    let recipe = try JSONSerialization.jsonObject(with: data) as! [String: [String: Any]]
    var unmatched = Set(recipe.keys)
    root.enumerateChildNodes { node, _ in
        for material in node.geometry?.materials ?? [] {
            guard let name = material.name, let properties = recipe[name] else { continue }
            if let filename = properties["baseColor"] as? String {
                material.diffuse.contents = folder.appendingPathComponent(filename)
            }
            if let components = properties["baseColorLinearP3"] as? [CGFloat] {
                material.diffuse.contents = NSColor(cgColor: CGColor(
                    colorSpace: CGColorSpace(name: CGColorSpace.linearDisplayP3)!, components: components + [1])!)
            }
            if let roughness = properties["roughness"] as? NSNumber { material.roughness.contents = roughness }
            if let metalness = properties["metalness"] as? NSNumber { material.metalness.contents = metalness }
            if properties["emissionUsesBaseColor"] as? Bool == true {
                material.emission.contents = material.diffuse.contents
                material.emission.contentsTransform = material.diffuse.contentsTransform
                material.emission.mappingChannel = material.diffuse.mappingChannel
                material.emission.wrapS = material.diffuse.wrapS
                material.emission.wrapT = material.diffuse.wrapT
            }
            unmatched.remove(name)
        }
    }
    precondition(unmatched.isEmpty, "Unmatched paint slots: \(unmatched)")
}
if let option = arguments.firstIndex(of: "--livery"), option + 1 < arguments.count {
    let folder = URL(fileURLWithPath: arguments[option + 1], isDirectory: true)
    try applyRecipe("materials.json", in: folder, to: scene.rootNode)
    let decals = folder.appendingPathComponent("decals.usdz")
    if FileManager.default.fileExists(atPath: decals.path) {
        let overlay = try SCNScene(url: decals, options: nil)
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("decal-materials.json").path) {
            try applyRecipe("decal-materials.json", in: folder, to: overlay.rootNode)
        }
        for child in Array(overlay.rootNode.childNodes) { scene.rootNode.addChildNode(child) }
    }
}
scene.background.contents = NSColor(calibratedWhite: 0.12, alpha: 1)
let ambient = SCNNode(); ambient.light = SCNLight(); ambient.light!.type = .ambient; ambient.light!.intensity = 500
scene.rootNode.addChildNode(ambient)
let sun = SCNNode(); sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 1100; sun.eulerAngles = SCNVector3(-0.7, -0.5, 0)
scene.rootNode.addChildNode(sun)
let camera = SCNNode(); camera.camera = SCNCamera(); camera.camera!.usesOrthographicProjection = true; camera.camera!.orthographicScale = Double(framing); camera.camera!.zFar = 500
scene.rootNode.addChildNode(camera)
let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
renderer.scene = scene; renderer.pointOfView = camera
for (name, position, up) in [
    ("front", SCNVector3(0, 0, -100), SCNVector3(0, 1, 0)),
    ("side", SCNVector3(100, 0, 0), SCNVector3(0, 1, 0)),
    ("left", SCNVector3(-100, 0, 0), SCNVector3(0, 1, 0)),
    ("top", SCNVector3(0, 100, 0), SCNVector3(0, 0, -1)),
    ("underside", SCNVector3(0, -100, 0), SCNVector3(0, 0, 1)),
    ("perspective", SCNVector3(65, 40, -65), SCNVector3(0, 1, 0))
] {
    camera.position = position
    camera.look(at: SCNVector3(0, 0, 0), up: up, localFront: SCNVector3(0, 0, -1))
    let image = renderer.snapshot(atTime: 0, with: CGSize(width: 1000, height: 1000), antialiasingMode: .multisampling4X)
    var rect = CGRect(x: 0, y: 0, width: 1000, height: 1000)
    guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil), let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { fatalError("Snapshot failed") }
    let path = arguments[2] + "-" + name + ".png"
    try png.write(to: URL(fileURLWithPath: path))
    print(path)
}
