import Testing
import Foundation
import simd
import MapKit
import SceneKit
import Metal
@testable import AeroTrack

struct FlightTests {
    @Test func decodingSparseAndGroundTelemetry() throws {
        let json = #"""
        {"now": 1794250000000, "ac": [
          {"hex":"abc001","flight":" DLH123 ","lat":50,"lon":8,"alt_baro":12000,"alt_geom":12500,"gs":250,"true_heading":359,"roll":-12.5,"seen_pos":3},
          {"hex":"abc002","lat":50,"lon":8,"alt_baro":"ground","gs":0,"seen_pos":0},
          {"hex":"abc003","lat":50,"lon":8,"alt_baro":12000,"seen_pos":70},
          {"hex":"abc004","lat":95,"lon":8,"alt_baro":12000,"seen_pos":0},
          {"hex":"abc005","lat":50,"lon":8,"alt_baro":"10000","gs":"bad","roll":"invalid","seen_pos":0}
        ]}
        """#
        let response = try JSONDecoder().decode(ADSBResponse.self, from: Data(json.utf8))
        let flights = response.flights()
        #expect(flights.count == 3)
        #expect(flights[0].callsign == "DLH123")
        #expect(abs(flights[0].altitudeMeters - 3810) < 0.001)
        #expect(flights[0].geometricAltitude)
        #expect(flights[0].roll == -12.5)
        #expect(flights[0].observedAt == response.timestamp.addingTimeInterval(-3))
        #expect(flights[1].onGround && flights[1].altitudeMeters == 0)
        #expect(flights[2].speedKnots == 0 && flights[2].roll == nil)
        #expect(!flights[2].hasTrack && !flights[2].hasVerticalRate)
        #expect(response.timestamp.timeIntervalSince1970 == 1794250000)
    }

    @Test func budgetCountsFailedAttemptsAndRegionChanges() {
        let start = Date(timeIntervalSince1970: 1000)
        var budget = RequestBudget()
        let reservation1 = budget.reserve(at: start)
        #expect(reservation1)
        let reservation2 = !budget.reserve(at: start.addingTimeInterval(59.999))
        #expect(reservation2)
        let reservation3 = !budget.reserve(at: start.addingTimeInterval(-100))
        #expect(reservation3)
        // Restoring the persisted timestamp still blocks the next request.
        var restored = RequestBudget(lastAttempt: budget.lastAttempt)
        let reservation4 = !restored.reserve(at: start.addingTimeInterval(30))
        #expect(reservation4)
        let reservation5 = restored.reserve(at: start.addingTimeInterval(60))
        #expect(reservation5)
        let reservation6 = !restored.reserve(at: start.addingTimeInterval(60))
        #expect(reservation6)
        let reservation7 = restored.reserve(at: start.addingTimeInterval(120))
        #expect(reservation7)
    }

    @Test func changingPollingIntervalReusesTheLastRequestTimestamp() {
        let start = Date(timeIntervalSince1970: 1000)
        var budget = RequestBudget(lastAttempt: start)
        #expect(budget.remaining(at: start.addingTimeInterval(3), interval: 5) == 2)
        #expect(budget.remaining(at: start.addingTimeInterval(3), interval: 60) == 57)
        let early = budget.reserve(at: start.addingTimeInterval(4.999), interval: 5)
        #expect(!early)
        let shorter = budget.reserve(at: start.addingTimeInterval(5), interval: 5)
        #expect(shorter)
        let duplicate = budget.reserve(at: start.addingTimeInterval(5), interval: 1)
        #expect(!duplicate)
        let longer = budget.reserve(at: start.addingTimeInterval(64.999), interval: 60)
        #expect(!longer)
        let next = budget.reserve(at: start.addingTimeInterval(65), interval: 60)
        #expect(next)
    }

    @Test func pollingIntervalRejectsInvalidSavedValues() {
        #expect(PollingInterval.clamped(0) == 1)
        #expect(PollingInterval.clamped(600) == 60)
        #expect(PollingInterval.clamped(.nan) == 5)
        #expect(PollingInterval.clamped(.infinity) == 5)
    }

    @Test func correctionsFinishBeforeTheNextScheduledObservation() {
        let epoch = Date(timeIntervalSince1970: 1000)
        let flight = example(at: epoch)
        let old = FlightPose(position: GeoPoint(latitude: 50.01, longitude: 8.01), altitude: 900,
                             heading: 50, pitch: 0, roll: 0, track: 90)
        for interval in [1.0, 2, 5, 10, 60] {
            let duration = PollingInterval.correctionDuration(for: interval)
            let corrected = FlightTrack(flight: flight, correctionFrom: old, receivedAt: epoch, correctionDuration: duration)
            let raw = FlightTrack(flight: flight, receivedAt: epoch)
            #expect(duration < interval)
            #expect(abs(corrected.pose(at: epoch).position.latitude - old.position.latitude) < 1e-9)
            #expect(abs(corrected.pose(at: epoch).position.longitude - old.position.longitude) < 1e-9)
            let date = epoch.addingTimeInterval(duration)
            let actual = corrected.pose(at: date)
            let target = raw.pose(at: date)
            #expect(abs(actual.position.latitude - target.position.latitude) < 1e-9)
            #expect(abs(actual.position.longitude - target.position.longitude) < 1e-9)
            #expect(abs(actual.altitude - target.altitude) < 1e-9)
            #expect(abs(actual.heading - target.heading) < 1e-9)
        }
    }

    @Test func predictionMovesContinuouslyAndFreezesWhenStale() {
        let epoch = Date(timeIntervalSince1970: 1000)
        let flight = example(at: epoch)
        let track = FlightTrack(flight: flight, receivedAt: epoch)
        let a = track.pose(at: epoch.addingTimeInterval(30))
        let b = track.pose(at: epoch.addingTimeInterval(30.016))
        #expect(a.position.longitude > flight.position.longitude)
        #expect(b.position.longitude > a.position.longitude)
        #expect(abs(a.altitude - (flight.altitudeMeters + 152.4)) < 0.001)
        #expect(track.pose(at: epoch.addingTimeInterval(90)).position == track.pose(at: epoch.addingTimeInterval(300)).position)
    }

    @Test func correctionStartsAtPreviousPoseAndWrapsHeading() {
        let epoch = Date(timeIntervalSince1970: 1000)
        var flight = example(at: epoch)
        flight.trueHeading = 1
        let old = FlightPose(position: GeoPoint(latitude: 50, longitude: 8), altitude: 900, heading: 359, pitch: 0, roll: 0, track: 90)
        let track = FlightTrack(flight: flight, correctionFrom: old, receivedAt: epoch)
        let start = track.pose(at: epoch)
        let middle = track.pose(at: epoch.addingTimeInterval(4))
        #expect(start.position == old.position)
        #expect(start.altitude == old.altitude)
        #expect(start.heading == 359)
        #expect(middle.heading < 2 || middle.heading > 358)
        #expect(track.pose(at: epoch.addingTimeInterval(8)).heading == 1)
    }

    @Test func positiveBankAndClimbUseConsistentAxes() {
        let yaw = simd_quatf(angle: -.pi / 2, axis: SIMD3(0, 1, 0))
        let pitch = simd_quatf(angle: .pi / 12, axis: SIMD3(1, 0, 0))
        let roll = simd_quatf(angle: -.pi / 6, axis: SIMD3(0, 0, 1))
        #expect(yaw.act(SIMD3(0, 0, -1)).x > 0.99) // heading east
        #expect(pitch.act(SIMD3(0, 0, -1)).y > 0) // nose up
        #expect(roll.act(SIMD3(1, 0, 0)).y < 0) // right wing down
    }

    @Test func reportedBankIsNotArtificiallyFlattened() {
        var flight = example(at: .now)
        flight.roll = 95
        #expect(flight.rollEstimate == 95)
        flight.roll = -95
        #expect(flight.rollEstimate == -95)
    }

    @Test func turnPredictionIsBounded() {
        let epoch = Date(timeIntervalSince1970: 1000)
        var flight = example(at: epoch)
        flight.trackRate = 1
        let track = FlightTrack(flight: flight, receivedAt: epoch)
        #expect(track.pose(at: epoch.addingTimeInterval(10)).track == 100)
        #expect(track.pose(at: epoch.addingTimeInterval(60)).track == 105)
    }

    private func example(at date: Date) -> Flight {
        Flight(id: "test", callsign: "TEST", registration: "TEST", aircraftType: "A320",
               position: GeoPoint(latitude: 50, longitude: 8), altitudeMeters: 1000,
               geometricAltitude: true, speedKnots: 250, track: 90, verticalRate: 1000,
               observedAt: date, onGround: false)
    }
}

struct ProjectionTests {
    @Test func groundAndAltitudeMatchPerspectiveAtEveryHeading() throws {
        for heading in [0.0, 45, 90, 180, 270] {
            for pitch in [0.0, 20, 58, 75] {
                let size = SIMD2<Double>(390, 844)
                let focal = 920.0
                let distance = 12_000.0
                let sample = 1000.0
                func expected(_ x: Double, _ north: Double, _ altitude: Double) -> SIMD2<Double> {
                    let h = heading.radians
                    let p = pitch.radians
                    let right = x * cos(h) - north * sin(h)
                    let along = x * sin(h) + north * cos(h)
                    let depth = distance + along * sin(p) - altitude * cos(p)
                    return SIMD2(size.x / 2 + focal * right / depth,
                                 size.y / 2 - focal * (along * cos(p) + altitude * sin(p)) / depth)
                }
                let corners = [expected(-sample, -sample, 0), expected(sample, -sample, 0), expected(sample, sample, 0), expected(-sample, sample, 0)]
                let projection = try #require(MapProjection(screenPoints: corners, sampleMeters: sample,
                                                            width: size.x, height: size.y, heading: heading, pitch: pitch, cameraDistance: distance))
                for altitude in [0.0, 1500, 5000] {
                    let actual = projection.project(east: 450, north: -300, altitude: altitude)
                    let target = expected(450, -300, altitude)
                    #expect(abs(actual.x - target.x) < 0.001)
                    #expect(abs(actual.y - target.y) < 0.001)
                    let clip = projection.matrix * SIMD4<Float>(450, Float(altitude), 300, 1)
                    #expect(abs(Double((clip.x / clip.w + 1) / 2) * size.x - target.x) < 0.01)
                    #expect(abs(Double((1 - clip.y / clip.w) / 2) * size.y - target.y) < 0.01)
                }
            }
        }
    }
}

struct MapLifecycleTests {
    @MainActor @Test func initialLayoutKeepsTheScanAndCameraAtFrankfurt() async throws {
        let store = TrackerStore()
        let view = AircraftMapContainer(store: store)
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutIfNeeded()
        view.setActive(true)
        defer { view.setActive(false) }
        try await Task.sleep(for: .seconds(1))
        #expect(abs(store.queryCenter.latitude - GeoPoint.frankfurt.latitude) < 0.001)
        #expect(abs(store.queryCenter.longitude - GeoPoint.frankfurt.longitude) < 0.001)
        #expect(abs(view.map.camera.centerCoordinate.latitude - GeoPoint.frankfurt.latitude) < 0.001)
        #expect(abs(view.map.camera.centerCoordinate.longitude - GeoPoint.frankfurt.longitude) < 0.001)
    }
}

struct AircraftAssetTests {
    @MainActor @Test func importedA380VariantsRetainMaterialsScaleAndSharedGeometry() throws {
        let library = AircraftModelLibrary()
        let lufthansaAtlas = try #require(Bundle.main.url(forResource: "texture-0", withExtension: "jpg",
                                                          subdirectory: "Liveries/A380-lufthansa"))
        var variants: [AircraftModelKind: SCNGeometry] = [:]
        func geometryNodes(_ node: SCNNode) -> [SCNNode] {
            (node.geometry == nil ? [] : [node]) + node.childNodes.flatMap(geometryNodes)
        }
        for kind in [AircraftModelKind.a380White, .a380Lufthansa] {
            let first = library.makeNode(for: kind)
            let second = library.makeNode(for: kind)
            let nodes = geometryNodes(first)
            let shared = geometryNodes(second)
            #expect(nodes.count == 8)
            #expect(nodes.compactMap(\.geometry).flatMap(\.elements).reduce(0) { $0 + $1.primitiveCount } == 6_658)
            #expect(first.name == kind.rawValue)
            #expect(abs(first.boundingBox.max.z - first.boundingBox.min.z - 72.7) < 0.02)
            #expect(abs(first.boundingBox.max.x - first.boundingBox.min.x - 79.027) < 0.02)
            var highest = SCNVector3(0, -Float.infinity, 0)
            for (node, clone) in zip(nodes, shared) {
                let geometry = try #require(node.geometry)
                #expect(geometry === clone.geometry)
                #expect(!geometry.sources(for: .texcoord).isEmpty)
                #expect(geometry.materials.allSatisfy { $0.diffuse.contents != nil && $0.name != "NeutralPaint" })
                let position = try #require(geometry.sources(for: .vertex).first)
                #expect(position.bytesPerComponent == 4 && position.usesFloatComponents)
                position.data.withUnsafeBytes { bytes in
                    for index in 0..<position.vectorCount {
                        let offset = position.dataOffset + index * position.dataStride
                        let p = SCNVector3(bytes.loadUnaligned(fromByteOffset: offset, as: Float.self),
                                          bytes.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                                          bytes.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
                        let world = node.convertPosition(p, to: first)
                        if world.y > highest.y { highest = world }
                    }
                }
            }
            // The fin belongs behind the pivot, with the nose pointing -Z.
            #expect(highest.y > 15 && highest.z > 25)
            variants[kind] = try #require(nodes.first?.geometry)
        }
        let white = try #require(variants[.a380White])
        let lufthansa = try #require(variants[.a380Lufthansa])
        #expect(white.firstMaterial !== lufthansa.firstMaterial)
        #expect(white.sources(for: .vertex).first?.data == lufthansa.sources(for: .vertex).first?.data)
        #expect((white.firstMaterial?.diffuse.contents as? URL)?.lastPathComponent == "A380.usdz")
        #expect((lufthansa.firstMaterial?.diffuse.contents as? URL) == lufthansaAtlas)
    }

    @MainActor @Test func livePreviewFocusesTheRequestedA380WithoutChangingLivePaint() async throws {
        let savedPaint = UserDefaults.standard.string(forKey: "a380LiveryPreview")
        for kind in [AircraftModelKind.a380White, .a380Lufthansa] {
            let store = TrackerStore(previewAircraft: kind)
            #expect(store.isPreview && store.isDemo && store.isFollowing)
            let flight = try #require(store.selected?.flight)
            #expect(flight.aircraftType == "A388")
            #expect(store.model(for: flight) == kind)
            #expect(store.modelScale == 10)
            // A preview's run method returns without entering live API polling.
            await store.run()
            #expect(store.lastUpdate == nil && !store.isLoading)
            store.overview()
            #expect(store.selected == nil && !store.isFollowing)
            #expect(store.renderTracks(at: .now).count == DemoFlights.modelsByID.count)
        }
        #expect(UserDefaults.standard.string(forKey: "a380LiveryPreview") == savedPaint)
    }

    @MainActor @Test func liveA380PaintUsesTheExistingSavedPreference() throws {
        let defaults = UserDefaults.standard
        let key = "a380LiveryPreview"
        let saved = defaults.object(forKey: key)
        defer {
            if let saved { defaults.set(saved, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
        let preview = TrackerStore(previewAircraft: .a380White)
        let flight = try #require(preview.selected?.flight)

        defaults.removeObject(forKey: key)
        #expect(TrackerStore().model(for: flight) == .a380Lufthansa)
        defaults.set("white", forKey: key)
        let live = TrackerStore()
        #expect(live.model(for: flight) == .a380White)
        live.useLufthansaA380 = true
        #expect(live.model(for: flight) == .a380Lufthansa)
        #expect(defaults.string(forKey: key) == "lufthansa")
        live.useLufthansaA380 = false
        #expect(defaults.string(forKey: key) == "white")
    }

    @MainActor @Test func demoStartsWithOneAircraftPerModelAndLivery() throws {
        let store = TrackerStore()
        store.toggleDemo()
        #expect(store.isDemo && !store.isFollowing && store.selectedID == nil)

        let tracks = store.renderTracks(at: .now)
        let models = tracks.map { store.model(for: $0.flight) }
        let expected = Set(["importedA320", "importedA320Lufthansa", "a320neo", "a320neoWhite",
                            "a319", "a319Lufthansa", "a321", "a321Lufthansa", "a330Lufthansa", "a330White",
                            "genericJet", "a380White", "a380Lufthansa", "a340White", "a340Lufthansa",
                            "a350", "a350Lufthansa", "a350900Lufthansa", "a350900White", "a220300",
                            "b7478Lufthansa", "b7478White", "b7879Lufthansa", "b7879White"])
        #expect(models.count == expected.count)
        #expect(Set(models.map(\.rawValue)) == expected)
        #expect(zip(tracks, models).allSatisfy { $0.flight.aircraftType == $1.icaoType })

        let whiteA320 = try #require(tracks.first { store.model(for: $0.flight) == .importedA320 })
        store.select(whiteA320.id)
        #expect(store.isFollowing && store.selected?.id == whiteA320.id)
        #expect(store.renderTracks(at: .now).map(\.id) == tracks.map(\.id))
        store.overview()
        #expect(store.selected == nil && store.isDemo)
        store.toggleDemo()
        #expect(!store.isDemo && store.renderTracks(at: .now).isEmpty)
    }

    @Test func aircraftTypesSelectOnlyTheMatchingAirframe() {
        #expect(AircraftModelKind(icaoType: " a320\n") == .importedA320)
        #expect(AircraftModelKind(icaoType: "A320", useLufthansaA320: true) == .importedA320Lufthansa)
        #expect(AircraftModelKind(icaoType: " a20n\n") == .a320neoWhite)
        #expect(AircraftModelKind(icaoType: "A20N", useLufthansaA320neo: true) == .a320neo)
        #expect(AircraftModelKind(icaoType: " a319\n") == .a319)
        #expect(AircraftModelKind(icaoType: "A319", useLufthansaA319: true) == .a319Lufthansa)
        #expect(AircraftModelKind(icaoType: " a321\n") == .a321)
        #expect(AircraftModelKind(icaoType: "A321", useLufthansaA321: true) == .a321Lufthansa)
        #expect(AircraftModelKind(icaoType: " a333\n") == .a330White)
        #expect(AircraftModelKind(icaoType: "A333", useLufthansaA330: true) == .a330Lufthansa)
        #expect(AircraftModelKind(icaoType: " a346\n") == .a340White)
        #expect(AircraftModelKind(icaoType: "A346", useLufthansaA340: true) == .a340Lufthansa)
        #expect(AircraftModelKind(icaoType: " a35k\n") == .a350)
        #expect(AircraftModelKind(icaoType: "A35K", useLufthansaA350: true) == .a350Lufthansa)
        #expect(AircraftModelKind(icaoType: " a359\n") == .a350900White)
        #expect(AircraftModelKind(icaoType: "A359", useLufthansaA350900: true) == .a350900Lufthansa)
        #expect(AircraftModelKind(icaoType: " a388\n") == .a380White)
        #expect(AircraftModelKind(icaoType: "A388", useLufthansaA380: true) == .a380Lufthansa)
        #expect(AircraftModelKind(icaoType: " bcs3\n") == .a220300)
        #expect(AircraftModelKind(icaoType: " b748\n") == .b7478White)
        #expect(AircraftModelKind(icaoType: "B748", useLufthansaB7478: true) == .b7478Lufthansa)
        #expect(AircraftModelKind(icaoType: " b789\n") == .b7879White)
        #expect(AircraftModelKind(icaoType: "B789", useLufthansaB7879: true) == .b7879Lufthansa)
        for type in ["BCS1", "A19N", "A21N", "A332", "A339", "A342", "A343", "A345",
                     "B738", "B744", "B788", "B78X", "Aircraft", ""] {
            #expect(AircraftModelKind(icaoType: type) == .genericJet)
        }
    }

    @MainActor @Test func importedAircraftPreviewsRenderBundledMeterScaleMeshes() async throws {
        let library = AircraftModelLibrary()
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.autoenablesDefaultLighting = true
        let variants: [(AircraftModelKind, String, Float, Int)] = [
            (.a220300, "BCS3", 38.70, 27_526),
            (.a319, "A319", 33.84, 55_554),
            (.a319Lufthansa, "A319", 33.84, 55_554),
            (.importedA320, "A320", 37.57, 37_078),
            (.importedA320Lufthansa, "A320", 37.57, 37_078),
            (.a320neo, "A20N", 37.57, 160_724),
            (.a320neoWhite, "A20N", 37.57, 160_724),
            (.a321, "A321", 44.51, 49_982),
            (.a321Lufthansa, "A321", 44.51, 49_982),
            (.a330Lufthansa, "A333", 63.66, 2_040),
            (.a330White, "A333", 63.66, 2_040),
            (.a340Lufthansa, "A346", 75.27, 26_369),
            (.a340White, "A346", 75.27, 26_369),
            (.a350, "A35K", 73.78, 60_343),
            (.a350Lufthansa, "A35K", 73.78, 60_343),
            (.a350900Lufthansa, "A359", 66.80, 60_882),
            (.a350900White, "A359", 66.80, 58_982),
            (.b7478Lufthansa, "B748", 76.30, 9_527),
            (.b7478White, "B748", 76.30, 9_527),
            (.b7879Lufthansa, "B789", 62.80, 164_170),
            (.b7879White, "B789", 62.80, 164_153)
        ]
        for (kind, icao, length, triangleCount) in variants {
            let store = TrackerStore(previewAircraft: kind)
            let flight = try #require(store.selected?.flight)
            #expect(store.isPreview && store.isDemo && store.isFollowing)
            #expect(flight.aircraftType == icao)
            #expect(store.model(for: flight) == kind)
            await store.run()
            #expect(store.lastUpdate == nil)

            let node = library.makeNode(for: store.model(for: flight))
            let bounds = node.boundingBox
            #expect(abs(bounds.max.z - bounds.min.z - length) < 0.05)
            #expect(abs(bounds.max.z + bounds.min.z) < 0.05)
            #expect(bounds.min.y < 0 && bounds.max.y > 0)
            var meshes: [SCNGeometry] = []
            node.enumerateChildNodes { part, _ in
                if let geometry = part.geometry { meshes.append(geometry) }
            }
            let triangles = meshes.flatMap(\.elements).reduce(0) { $0 + $1.primitiveCount }
            #expect(triangles == triangleCount)
            #expect(meshes.contains { !$0.sources(for: .texcoord).isEmpty })
            #expect(meshes.flatMap(\.materials).allSatisfy { $0.diffuse.contents != nil })
            #expect(store.renderTracks(at: .now).contains { $0.flight.aircraftType == "B738" })

            // Exercise Metal texture creation as well as the USDZ importer.
            let scene = SCNScene()
            let camera = SCNNode()
            camera.camera = SCNCamera()
            camera.position = SCNVector3(34, 20, -38)
            camera.look(at: SCNVector3Zero)
            scene.rootNode.addChildNode(camera)
            scene.rootNode.addChildNode(node)
            renderer.scene = scene
            renderer.pointOfView = camera
            let image = renderer.snapshot(atTime: 0, with: CGSize(width: 240, height: 240), antialiasingMode: .none)
            #expect(image.cgImage != nil)
        }
    }

    @MainActor @Test func a320LiveryDoesNotChangeTheWhiteAirframe() throws {
        let library = AircraftModelLibrary()
        let white = library.makeNode(for: .importedA320)
        let whiteGeometry = try #require(AircraftModelLibrary.airframeGeometry(in: white))
        let whitePaint = try #require(whiteGeometry.firstMaterial)
        let whiteTexture = try #require(whitePaint.diffuse.contents as? URL)

        let lufthansa = library.makeNode(for: .importedA320Lufthansa)
        let lufthansaTexture = try #require(Bundle.main.url(forResource: "A320-lufthansa-basecolor",
                                                             withExtension: "png", subdirectory: "Liveries"))
        var paintedParts = 0
        lufthansa.enumerateChildNodes { part, _ in
            guard let geometry = part.geometry else { return }
            paintedParts += 1
            #expect(geometry.materials.allSatisfy { ($0.diffuse.contents as? URL) == lufthansaTexture })
        }
        #expect(paintedParts == 31)
        #expect((whiteGeometry.firstMaterial?.diffuse.contents as? URL) == whiteTexture)
        #expect(whiteTexture != lufthansaTexture)

        let repeatLufthansa = library.makeNode(for: .importedA320Lufthansa)
        #expect(AircraftModelLibrary.airframeGeometry(in: lufthansa) === AircraftModelLibrary.airframeGeometry(in: repeatLufthansa))
    }

    @MainActor @Test func a321LufthansaPaintPreservesTheGenericMaterials() throws {
        let library = AircraftModelLibrary()
        let generic = library.makeNode(for: .a321)
        let genericPaint = try #require(AircraftModelLibrary.airframeGeometry(in: generic)?.firstMaterial)
        let genericTexture = try #require(genericPaint.diffuse.contents as? URL)
        let genericRoughness = try #require(genericPaint.roughness.contents as? NSNumber)

        let lufthansa = library.makeNode(for: .a321Lufthansa)
        let lufthansaPaint = try #require(AircraftModelLibrary.airframeGeometry(in: lufthansa)?.firstMaterial)
        let lufthansaTexture = try #require(Bundle.main.url(forResource: "texture-0", withExtension: "png",
                                                            subdirectory: "Liveries/A321-lufthansa"))
        let lufthansaRoughness = try #require(lufthansaPaint.roughness.contents as? NSNumber)
        #expect(lufthansaPaint !== genericPaint)
        #expect((lufthansaPaint.diffuse.contents as? URL) == lufthansaTexture)
        #expect((lufthansaPaint.emission.contents as? URL) == lufthansaTexture)
        #expect(abs(lufthansaRoughness.doubleValue - 0.11374088) < 0.000001)
        #expect((lufthansaPaint.normal.contents as? URL) == (genericPaint.normal.contents as? URL))

        let retained = try #require(AircraftModelLibrary.airframeGeometry(in: generic)?.firstMaterial)
        #expect((retained.diffuse.contents as? URL) == genericTexture)
        #expect((retained.roughness.contents as? NSNumber) == genericRoughness)
        #expect((retained.emission.contents as? URL) == nil)
    }

    @MainActor @Test func a319LufthansaUsesSeparateRearDoorPaint() throws {
        let library = AircraftModelLibrary()
        func paintTextures(in airframe: SCNNode) -> [String: URL] {
            var textures: [String: URL] = [:]
            airframe.enumerateChildNodes { part, _ in
                for material in part.geometry?.materials ?? [] {
                    guard let name = material.name, let url = material.diffuse.contents as? URL else { continue }
                    textures[name] = url
                }
            }
            return textures
        }

        let generic = library.makeNode(for: .a319)
        let genericTextures = paintTextures(in: generic)
        #expect(Set(genericTextures.keys) == Set(["M0", "M1"]))
        #expect(Set(genericTextures.values).count == 1)

        let folder = "Liveries/A319-lufthansa"
        let body = try #require(Bundle.main.url(forResource: "basecolor", withExtension: "png", subdirectory: folder))
        let doors = try #require(Bundle.main.url(forResource: "rear-doors-basecolor", withExtension: "png", subdirectory: folder))
        let lufthansa = library.makeNode(for: .a319Lufthansa)
        #expect(paintTextures(in: lufthansa) == ["M0": body, "M1": doors])
        #expect(paintTextures(in: generic) == genericTextures)
    }

    @MainActor @Test func lufthansaPaintAtlasOverridesLeaveTheWhiteMaterialsIntact() throws {
        let library = AircraftModelLibrary()
        func check(white whiteKind: AircraftModelKind, lufthansa lufthansaKind: AircraftModelKind, folder: String,
                   fileExtension: String = "png") throws {
            let white = library.makeNode(for: whiteKind)
            let whiteGeometry = try #require(AircraftModelLibrary.airframeGeometry(in: white))
            let whitePaint = try #require(whiteGeometry.firstMaterial)
            let whiteTexture = try #require(whitePaint.diffuse.contents as? URL)

            let lufthansa = library.makeNode(for: lufthansaKind)
            let lufthansaPaint = try #require(AircraftModelLibrary.airframeGeometry(in: lufthansa)?.firstMaterial)
            let lufthansaTexture = try #require(Bundle.main.url(forResource: "basecolor", withExtension: fileExtension,
                                                                subdirectory: folder))
            #expect(lufthansaPaint !== whitePaint)
            #expect((lufthansaPaint.diffuse.contents as? URL) == lufthansaTexture)
            #expect((whiteGeometry.firstMaterial?.diffuse.contents as? URL) == whiteTexture)
        }

        try check(white: .a330White, lufthansa: .a330Lufthansa, folder: "Liveries/A330-lufthansa")
        try check(white: .a350, lufthansa: .a350Lufthansa, folder: "Liveries/A350-1000-lufthansa")
        try check(white: .b7478White, lufthansa: .b7478Lufthansa, folder: "Liveries/B747-8-lufthansa", fileExtension: "jpg")
    }

    @MainActor @Test func a340LufthansaReplacesTheFuselageAtlasAndKeepsTheWingAtlas() throws {
        let library = AircraftModelLibrary()
        func materials(in airframe: SCNNode) -> [String: SCNMaterial] {
            var result: [String: SCNMaterial] = [:]
            airframe.enumerateChildNodes { part, _ in
                for material in part.geometry?.materials ?? [] {
                    if let name = material.name { result[name] = material }
                }
            }
            return result
        }

        let white = library.makeNode(for: .a340White)
        let whiteMaterials = materials(in: white)
        let wing = try #require(whiteMaterials["M0"])
        let whiteAtlas = try #require(wing.diffuse.contents as? URL)
        let lufthansaAtlas = try #require(Bundle.main.url(forResource: "basecolor", withExtension: "jpg",
                                                          subdirectory: "Liveries/A340-lufthansa"))
        let lufthansa = materials(in: library.makeNode(for: .a340Lufthansa))
        #expect(lufthansa["M0"] === wing)
        #expect((lufthansa["M1"]?.diffuse.contents as? URL) == lufthansaAtlas)
        #expect((materials(in: white)["M1"]?.diffuse.contents as? URL) == whiteAtlas)
    }

    @MainActor @Test func a350900LufthansaAddsDecalsAndRestoresTheNavyPanelFinish() throws {
        let library = AircraftModelLibrary()
        func materials(in airframe: SCNNode) -> [String: SCNMaterial] {
            var result: [String: SCNMaterial] = [:]
            airframe.enumerateChildNodes { part, _ in
                for material in part.geometry?.materials ?? [] {
                    if let name = material.name { result[name] = material }
                }
            }
            return result
        }

        let whiteNode = library.makeNode(for: .a350900White)
        let lufthansa = materials(in: library.makeNode(for: .a350900Lufthansa))
        let white = materials(in: whiteNode)
        for decal in ["M5", "M6", "M26"] {
            #expect(lufthansa[decal] != nil)
            #expect(white[decal] == nil)
        }

        let metallicFuselage = try #require(lufthansa["M4"]?.metalness.contents as? NSNumber)
        let paintedTail = try #require(lufthansa["M23"]?.metalness.contents as? NSNumber)
        let whiteFuselage = try #require(white["M4"]?.metalness.contents as? NSNumber)
        let roughness = try #require(lufthansa["M4"]?.roughness.contents as? NSNumber)
        #expect(abs(metallicFuselage.doubleValue - 0.2) < 0.000001)
        #expect(paintedTail.doubleValue == 0)
        #expect(whiteFuselage.doubleValue == 0)
        #expect(abs(roughness.doubleValue - 0.2) < 0.000001)
    }

    @Test func appBundlesOneAirframeForModelsWithSeparateLiveries() {
        let assets = Bundle.main.urls(forResourcesWithExtension: "usdz", subdirectory: nil) ?? []
        let airframes = ["A319", "A320", "A320neo", "A321", "A330", "A340",
                         "A350-900", "A350-1000", "A380", "B747-8", "B787-9"]
        for airframe in airframes {
            let models = assets.map(\.lastPathComponent).filter {
                $0 == "\(airframe).usdz" || $0.hasPrefix("\(airframe)-")
            }
            #expect(models == ["\(airframe).usdz"])
        }
    }

    @MainActor @Test func lufthansaRestoresTheNavyPaintOnSharedMeshes() throws {
        let library = AircraftModelLibrary()
        func navyPanel(in airframe: SCNNode, named slot: String) -> SCNMaterial? {
            var panel: SCNMaterial?
            airframe.enumerateChildNodes { part, _ in
                if let material = part.geometry?.materials.first(where: { $0.name == slot }) { panel = material }
            }
            return panel
        }

        func colorComponents(of paint: Any?) throws -> [CGFloat] {
            let paint = try #require(paint)
            let color: CGColor
            if let uiColor = paint as? UIColor {
                color = uiColor.cgColor
            } else {
                try #require(CFGetTypeID(paint as AnyObject) == CGColor.typeID)
                color = paint as! CGColor
            }
            let components = try #require(color.components)
            try #require(components.count == 4)
            return Array(components.prefix(3))
        }

        let neoWhite = library.makeNode(for: .a320neoWhite)
        let neoWhiteTexture = try #require(navyPanel(in: neoWhite, named: "M70")?.diffuse.contents as? URL)
        let neoLufthansa = library.makeNode(for: .a320neo)
        let neoColor = try colorComponents(of: navyPanel(in: neoLufthansa, named: "M70")?.diffuse.contents)
        #expect(zip(neoColor, [0.0509804, 0.0392157, 0.196078]).allSatisfy { abs($0 - $1) < 0.000001 })
        #expect((navyPanel(in: neoWhite, named: "M70")?.diffuse.contents as? URL) == neoWhiteTexture)

        let dreamlinerWhite = library.makeNode(for: .b7879White)
        let dreamlinerLufthansa = library.makeNode(for: .b7879Lufthansa)
        let dreamlinerColor = try colorComponents(of: navyPanel(in: dreamlinerLufthansa, named: "M90")?.diffuse.contents)
        let whiteColor = try colorComponents(of: navyPanel(in: dreamlinerWhite, named: "M90")?.diffuse.contents)
        #expect(zip(dreamlinerColor, [0, 0.0784314, 0.196078]).allSatisfy { abs($0 - $1) < 0.000001 })
        #expect(whiteColor == [1, 1, 1])
    }
}
