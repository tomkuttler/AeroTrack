import Testing
import SceneKit
import Metal
import UIKit
import simd
@testable import AeroTrack

private enum ProjectionFixture {
    static let width = 640.0
    static let height = 480.0

    static func make(heading: Double, pitch: Double, distance: Double = 12_000,
                     offsetCamera: Bool = false) throws -> MapProjection {
        let h = heading.radians, p = pitch.radians
        let right = SIMD3(cos(h), 0, sin(h))
        let up = SIMD3(sin(h) * cos(p), sin(p), -cos(h) * cos(p))
        let back = SIMD3(-sin(h) * sin(p), cos(p), cos(h) * sin(p))
        let eye = back * distance + (offsetCamera ? right * 240 + up * 120 : .zero)
        let principal = offsetCamera ? SIMD2(286.0, 271.0) : SIMD2(width / 2, height / 2)
        func screen(_ east: Double, _ north: Double) -> SIMD2<Double> {
            let relative = SIMD3(east, 0, -north) - eye
            let depth = -simd_dot(back, relative)
            return principal + SIMD2(920 * simd_dot(right, relative) / depth,
                                      -920 * simd_dot(up, relative) / depth)
        }
        let sample = min(1000, distance * 0.08)
        return try #require(MapProjection(
            screenPoints: [screen(-sample, -sample), screen(sample, -sample),
                           screen(sample, sample), screen(-sample, sample)],
            sampleMeters: sample, width: width, height: height,
            heading: heading, pitch: pitch, cameraDistance: distance))
    }
}

struct ProjectionRenderingTests {
    @Test func cameraFactorizationPreservesAlignmentThroughFullRotation() throws {
        for heading in stride(from: 0.0, to: 360.0, by: 5) {
            // Include both sides of the low-pitch calibration branch, and an
            // off-center camera/principal point like a map with padded content.
            for pitch in [0.0, 0.5, 2.8, 3, 20, 58, 75] {
                for distance in [5000.0, 12_000, 69_000] {
                    let projection = try ProjectionFixture.make(heading: heading, pitch: pitch,
                                                                 distance: distance, offsetCamera: true)
                    let view = projection.cameraTransform.inverse
                    let cameraProjection = projection.cameraProjectionMatrix
                    #expect(cameraProjection.columns.2.z < 0)
                    #expect(abs(cameraProjection.columns.2.w + 1) < 0.001)
                    let basis = simd_float3x3(columns: (SIMD3(projection.cameraTransform.columns.0.x,
                                                                            projection.cameraTransform.columns.0.y,
                                                                            projection.cameraTransform.columns.0.z),
                                                              SIMD3(projection.cameraTransform.columns.1.x,
                                                                    projection.cameraTransform.columns.1.y,
                                                                    projection.cameraTransform.columns.1.z),
                                                              SIMD3(projection.cameraTransform.columns.2.x,
                                                                    projection.cameraTransform.columns.2.y,
                                                                    projection.cameraTransform.columns.2.z)))
                    #expect(abs(simd_determinant(basis) - 1) < 0.0001)
                    for position: SIMD3<Double> in [SIMD3(0, 1500, 0), SIMD3(450, 0, 300), SIMD3(-600, 2500, -400)] {
                        let target = projection.project(east: position.x, north: -position.z, altitude: position.y)
                        let local = view * SIMD4<Float>(Float(position.x), Float(position.y), Float(position.z), 1)
                        let clip = cameraProjection * local
                        #expect(clip.w > 0)
                        #expect(abs(Double((clip.x / clip.w + 1) / 2) * ProjectionFixture.width - target.x) < 0.03)
                        #expect(abs(Double((1 - clip.y / clip.w) / 2) * ProjectionFixture.height - target.y) < 0.03)
                    }
                }
            }
        }
    }

    @MainActor @Test func upperSurfaceOccludesLowerSurfaceAtEveryCameraHeading() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.usesReverseZ = true
        let scene = SCNScene()
        scene.background.contents = UIColor.black
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.wantsHDR = false
        scene.rootNode.addChildNode(camera)
        renderer.scene = scene
        renderer.pointOfView = camera
        // Reproduce thin upper/lower aircraft surfaces. Both sides are visible,
        // so a depth reversal exposes magenta instead of simply culling it.
        for (altitude, color) in [(1501.0, UIColor.green), (1499.0, UIColor.magenta)] {
            let plane = SCNPlane(width: 1000, height: 1000)
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = color
            material.isDoubleSided = true
            plane.materials = [material]
            let node = SCNNode(geometry: plane)
            node.position.y = Float(altitude)
            node.eulerAngles.x = -.pi / 2
            scene.rootNode.addChildNode(node)
        }
        for heading in stride(from: 0.0, to: 360.0, by: 15) {
            for pitch in [0.0, 20, 58, 75] {
                let projection = try ProjectionFixture.make(heading: heading, pitch: pitch)
                camera.simdTransform = projection.cameraTransform
                camera.camera?.projectionTransform = SCNMatrix4(projection.cameraProjectionMatrix)
                let image = renderer.snapshot(atTime: 0,
                                              with: CGSize(width: ProjectionFixture.width, height: ProjectionFixture.height),
                                              antialiasingMode: .none)
                let cgImage = try #require(image.cgImage)
                let point = projection.project(east: 0, north: 0, altitude: 1500)
                let pixel = try #require(cgImage.cropping(to: CGRect(x: floor(point.x), y: floor(point.y), width: 1, height: 1)))
                var rgba = [UInt8](repeating: 0, count: 4)
                try rgba.withUnsafeMutableBytes { buffer in
                    let context = try #require(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                                                         bitsPerComponent: 8, bytesPerRow: 4,
                                                         space: CGColorSpaceCreateDeviceRGB(),
                                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
                #expect(rgba[1] > 200 && rgba[0] < 25 && rgba[2] < 25,
                        "Lower surface leaked through at heading \(heading)°, pitch \(pitch)°: \(rgba)")
            }
        }
    }
}
