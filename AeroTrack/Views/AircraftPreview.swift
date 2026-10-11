#if DEBUG
import SceneKit
import SwiftUI
import simd

#Preview("Aircraft and Liveries") {
    AircraftPreview()
}

struct AircraftPreviewScreen: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AircraftPreview()
                .navigationTitle("Aircraft and Liveries")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackgroundVisibility(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

private struct AircraftPreview: View {
    private static let appearancesByAirframe = Dictionary(
        grouping: DemoFlights.appearances(in: .bundled), by: \.airframe
    )

    @State private var appearance = AircraftAppearance(airframe: .a320200)
    @State private var background = Color(white: 0.18)
    @State private var showsBackgroundPicker = false

    var body: some View {
        AircraftPreviewScene(appearance: appearance, background: background)
            .accessibilityLabel(appearance.displayName())
            .contextMenu {
                Button("Background Color…", systemImage: "paintpalette") {
                    showsBackgroundPicker = true
                }
                ForEach(AircraftModelKind.allCases, id: \.self) { airframe in
                    Menu(airframe.displayName) {
                        ForEach(Self.appearancesByAirframe[airframe, default: []], id: \.self) { option in
                            Button {
                                appearance = option
                            } label: {
                                let name = LiveryCatalog.bundled.entry(for: option)?.displayName
                                    ?? (airframe == .genericJet ? "Default" : "White")
                                if option == appearance {
                                    Label(name, systemImage: "checkmark")
                                } else {
                                    Text(name)
                                }
                            }
                        }
                    }
                }
            }
            .ignoresSafeArea()
            .sheet(isPresented: $showsBackgroundPicker) {
                AircraftPreviewColorPicker(selection: $background)
                    .safeAreaInset(edge: .bottom) {
                        Button("Done") { showsBackgroundPicker = false }
                            .buttonStyle(.borderedProminent)
                            .padding(.bottom, 12)
                    }
                    .presentationDragIndicator(.visible)
            }
    }
}

private struct AircraftPreviewColorPicker: UIViewControllerRepresentable {
    @Binding var selection: Color

    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.selectedColor = UIColor(selection)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIColorPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        let selection: Binding<Color>

        init(selection: Binding<Color>) { self.selection = selection }

        func colorPickerViewController(_ viewController: UIColorPickerViewController,
                                       didSelect color: UIColor, continuously: Bool) {
            selection.wrappedValue = Color(uiColor: color)
        }
    }
}

private struct AircraftPreviewScene: UIViewRepresentable {
    let appearance: AircraftAppearance
    let background: Color

    func makeUIView(context: Context) -> AircraftPreviewSceneView {
        AircraftPreviewSceneView(frame: .zero, options: nil)
    }

    func updateUIView(_ view: AircraftPreviewSceneView, context: Context) {
        view.show(appearance)
        view.backgroundColor = UIColor(background)
    }
}

private final class AircraftPreviewSceneView: SCNView {
    private let models = AircraftModelLibrary()
    private var displayedAppearance: AircraftAppearance?
    private var model: SCNNode?

    override init(frame: CGRect, options: [String: Any]? = nil) {
        super.init(frame: frame, options: options)
        let scene = SCNScene()
        let camera = SCNCamera()
        camera.fieldOfView = 36
        camera.wantsHDR = false
        camera.zNear = 0.05
        camera.zFar = 100

        let cameraNode = SCNNode()
        cameraNode.camera = camera
        cameraNode.simdPosition = simd_normalize(SIMD3<Float>(1, 0.6, -1)) * 3.8
        cameraNode.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(cameraNode)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 650
        scene.rootNode.addChildNode(ambient)

        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 1_200
        sun.eulerAngles = SCNVector3(-0.7, -0.5, 0)
        scene.rootNode.addChildNode(sun)

        self.scene = scene
        pointOfView = cameraNode
        antialiasingMode = .multisampling4X
        allowsCameraControl = true
        cameraControlConfiguration.allowsTranslation = true
        defaultCameraController.automaticTarget = false
        defaultCameraController.target = SCNVector3Zero
        defaultCameraController.interactionMode = .orbitTurntable
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Frame the aircraft along the shorter viewport dimension.
        pointOfView?.camera?.projectionDirection = bounds.width <= bounds.height ? .horizontal : .vertical
    }

    func show(_ appearance: AircraftAppearance) {
        guard displayedAppearance != appearance else { return }
        let nextModel = models.makeNode(for: appearance)
        let bounds = nextModel.boundingBox
        let minimum = SIMD3<Float>(bounds.min)
        let maximum = SIMD3<Float>(bounds.max)
        let center = (minimum + maximum) / 2
        let radius = simd_distance(minimum, maximum) / 2

        // Center and normalize each airframe so changing liveries preserves the camera framing.
        nextModel.simdScale = SIMD3(repeating: 1 / radius)
        nextModel.simdPosition = -center / radius
        model?.removeFromParentNode()
        scene?.rootNode.addChildNode(nextModel)
        model = nextModel
        displayedAppearance = appearance
    }
}
#endif
