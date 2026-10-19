import Foundation
import simd

/// Recovers MapKit's ground homography from four public coordinate conversions.
/// Extends it vertically using camera heading/pitch, so altitude, attitude and perspective
/// share one world space. No private MapKit camera APIs or guessed field of view.
struct MapProjection {
    let east: SIMD3<Double>
    let north: SIMD3<Double>
    let up: SIMD3<Double>
    let origin: SIMD3<Double>
    let depthScale: Double
    let width: Double
    let height: Double
    private let worldToClip: simd_double4x4
    private let cameraToWorld: simd_double4x4
    private let cameraToClip: simd_double4x4

    init?(screenPoints: [SIMD2<Double>], sampleMeters: Double, width: Double, height: Double,
          heading: Double, pitch: Double, cameraDistance: Double) {
        guard screenPoints.count == 4, sampleMeters > 0, width > 0, height > 0 else { return nil }
        let ground: [SIMD2<Double>] = [SIMD2(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)]
        var rows: [[Double]] = []
        for (p, s) in zip(ground, screenPoints) {
            rows.append([p.x, p.y, 1, 0, 0, 0, -s.x * p.x, -s.x * p.y, s.x])
            rows.append([0, 0, 0, p.x, p.y, 1, -s.y * p.x, -s.y * p.y, s.y])
        }
        guard let h = Self.solve(rows) else { return nil }
        east = SIMD3(h[0], h[3], h[6]) / sampleMeters
        north = SIMD3(h[1], h[4], h[7]) / sampleMeters
        origin = SIMD3(h[2], h[5], 1)
        let a = heading.radians
        let p = pitch.radians
        let right = east * cos(a) - north * sin(a)
        let forward = east * sin(a) + north * cos(a)
        let scale: Double
        let cx: Double
        let cy: Double
        let focal = right.x
        if abs(sin(p)) > 0.05 {
            scale = forward.z / sin(p)
            cx = forward.x / sin(p)
            cy = (forward.y + focal * cos(p)) / sin(p)
        } else {
            scale = 1 / max(1, cameraDistance)
            cx = origin.x * scale
            cy = origin.y * scale
        }
        guard scale.isFinite, scale > 0, focal > 0 else { return nil }
        depthScale = scale
        up = SIMD3(-cx * cos(p), -focal * sin(p) - cy * cos(p), -scale * cos(p))
        self.width = width
        self.height = height

        // Factor the recovered WORLD-to-screen mapping into an actual camera
        // pose and a camera-local projection. SceneKit's depth handling expects
        // a camera-local projection: embedding map rotation in that property
        // reversed surface occlusion for headings around 90–270 degrees.
        let linear = simd_double3x3(columns: (east, up, -north))
        guard abs(simd_determinant(linear)) > 1e-20 else { return nil }
        let eye = -simd_inverse(linear) * origin
        let back = simd_normalize(-SIMD3(east.z, up.z, -north.z))
        let desiredRight = SIMD3(cos(a), 0, sin(a))
        let horizontal = desiredRight - back * simd_dot(back, desiredRight)
        guard eye.x.isFinite, eye.y.isFinite, eye.z.isFinite,
              simd_length(horizontal) > 1e-10 else { return nil }
        let rightAxis = simd_normalize(horizontal)
        let upAxis = simd_cross(back, rightAxis)
        let pose = simd_double4x4(columns: (SIMD4(rightAxis, 0), SIMD4(upAxis, 0),
                                          SIMD4(back, 0), SIMD4(eye, 1)))

        let near = 0.5
        let far = 2_000_000.0
        let depthA = (far + near) / (far - near)
        let b = 2 * far * near / (far - near)
        func column(_ h: SIMD3<Double>, constant: Bool = false) -> SIMD4<Double> {
            SIMD4(2 * h.x / width - h.z, h.z - 2 * h.y / height,
                  depthA * h.z - (constant ? b * scale : 0), h.z)
        }
        let combined = simd_double4x4(columns: (column(east), column(up), column(-north), column(origin, constant: true)))
        worldToClip = combined
        cameraToWorld = pose
        // Normalize homogeneous depth to camera-space meters. Keep this
        // factorization in Double; subtracting the eye after conversion to Float loses
        // precision near the camera and can reintroduce surface flickering.
        cameraToClip = (combined * pose) * (1 / scale)
    }

    /// CPU world-to-clip transform. Do not assign this combined view/projection
    /// matrix to SCNCamera.projectionTransform. World: +X east, +Y up, -Z north.
    var matrix: simd_float4x4 { Self.floatMatrix(worldToClip) }

    var cameraTransform: simd_float4x4 { Self.floatMatrix(cameraToWorld) }
    var cameraProjectionMatrix: simd_float4x4 { Self.floatMatrix(cameraToClip) }

    private static func floatMatrix(_ m: simd_double4x4) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1),
                               SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
    }

    func project(east x: Double, north y: Double, altitude: Double) -> SIMD3<Double> {
        let h = east * x + north * y + up * altitude + origin
        return SIMD3(h.x / h.z, h.y / h.z, h.z)
    }

    func horizontalPosition(at point: SIMD2<Double>, altitude: Double) -> SIMD2<Double>? {
        let level = origin + up * altitude
        let eastAxis = SIMD2(east.x, east.y) - point * east.z
        let northAxis = SIMD2(north.x, north.y) - point * north.z
        let offset = point * level.z - SIMD2(level.x, level.y)
        let determinant = eastAxis.x * northAxis.y - eastAxis.y * northAxis.x
        guard abs(determinant) > 1e-12 else { return nil }

        let x = (offset.x * northAxis.y - offset.y * northAxis.x) / determinant
        let y = (eastAxis.x * offset.y - eastAxis.y * offset.x) / determinant
        guard x.isFinite, y.isFinite, level.z + east.z * x + north.z * y > 0 else { return nil }
        return SIMD2(x, y)
    }

    private static func solve(_ input: [[Double]]) -> [Double]? {
        var a = input
        let count = a.count
        for col in 0..<count {
            let pivot = (col..<count).max { abs(a[$0][col]) < abs(a[$1][col]) }!
            guard abs(a[pivot][col]) > 1e-10 else { return nil }
            a.swapAt(col, pivot)
            let divisor = a[col][col]
            for j in col...count { a[col][j] /= divisor }
            for row in 0..<count where row != col {
                let multiplier = a[row][col]
                for j in col...count { a[row][j] -= multiplier * a[col][j] }
            }
        }
        let result = a.map { $0[count] }
        return result.allSatisfy(\.isFinite) ? result : nil
    }
}
