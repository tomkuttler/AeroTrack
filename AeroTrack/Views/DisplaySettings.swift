import SwiftUI

struct DisplaySettings: View {
    @Bindable var store: TrackerStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ScanIndicatorStyle.settingsKey) private var scanIndicatorStyle = ScanIndicatorStyle.defaultStyle
    @State private var showsAbout = false
    #if DEBUG
    @State private var showsAircraftPreview = false
    #endif

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Fetch indicator", selection: $scanIndicatorStyle) {
                        Text("Compact").tag(ScanIndicatorStyle.compact)
                        Text("Expanded").tag(ScanIndicatorStyle.expanded)
                    }
                    HStack {
                        Label("Update every", systemImage: "antenna.radiowaves.left.and.right")
                        Spacer()
                        Text("\(Int(store.pollingInterval)) s")
                            .monospacedDigit().foregroundStyle(TrackerTheme.accent)
                    }
                    Slider(value: $store.pollingInterval, in: PollingInterval.range, step: 1) {
                        Text("Live flight update interval")
                    } minimumValueLabel: {
                        Text("1s").font(.caption)
                    } maximumValueLabel: {
                        Text("60s").font(.caption)
                    }
                    .accessibilityValue("Every \(Int(store.pollingInterval)) seconds")
                    HStack {
                        ForEach([2, 5, 10, 60], id: \.self) { seconds in
                            Button("\(seconds)s") { store.pollingInterval = Double(seconds) }
                                .frame(maxWidth: .infinity)
                        }
                    }.font(.caption.bold()).buttonStyle(.borderless)
                    LabeledContent("Area scans per minute", value: (60 / store.pollingInterval).formatted(.number.precision(.fractionLength(0...1))))
                } header: { Text("Live flight updates") }
                footer: { Text("Start at 5 seconds. Try 1–2 seconds for turns, or 10 seconds for cruising. Shorter intervals reduce prediction drift when fresh telemetry is available. The setting is saved and takes effect automatically; the offline demo is unaffected.") }
                Section {
                    HStack {
                        Label("Model size", systemImage: "cube")
                        Spacer()
                        Text("\(Int(store.modelScale))×").monospacedDigit().foregroundStyle(TrackerTheme.accent)
                    }
                    Slider(value: $store.modelScale, in: 1...40, step: 1)
                        .accessibilityLabel("Aircraft model magnification")
                    HStack {
                        Button("True size") { store.modelScale = 1 }
                        Spacer()
                        Button("20×") { store.modelScale = 20 }
                        Spacer()
                        Button("40×") { store.modelScale = 40 }
                    }.font(.caption.bold()).buttonStyle(.borderless)
                } header: { Text("Spatial orientation test") }
                footer: { Text("Magnification changes the aircraft geometry only. Position, altitude and attitude retain their original values. Large models may intersect the ground or overlap nearby aircraft.") }
                Section {
                    Button("Show all demo aircraft", systemImage: "play.circle") {
                        store.showDemo()
                        dismiss()
                    }
                } header: { Text("Demo") }
                footer: { Text("The demo places each model in a row, with white aircraft on the left and one column per airline. Empty spaces mean no bundled livery is available. Tap an aircraft to follow it.") }
                #if DEBUG
                Section {
                    Button("Aircraft and Liveries", systemImage: "cube") {
                        showsAircraftPreview = true
                    }
                } header: { Text("Debug") }
                footer: { Text("Press and hold the canvas to choose an aircraft, livery, or background color.") }
                #endif
                Section {
                    LabeledContent("3D model threshold", value: "Camera distance < 70 km")
                    LabeledContent("Live scan radius", value: "100 nautical miles")
                    LabeledContent("Minimum scan interval", value: "\(Int(store.pollingInterval)) seconds")
                    LabeledContent("Correction smoothing", value: "\(store.correctionDuration.formatted(.number.precision(.fractionLength(0...1)))) seconds")
                }
                if store.isDemo {
                    Section {
                        Button("Use live flight data", systemImage: "antenna.radiowaves.left.and.right") {
                            store.toggleDemo()
                            dismiss()
                        }
                    }
                }
                Section {
                    Button("About AeroTrack", systemImage: "info.circle") { showsAbout = true }
                }
            }
            .navigationTitle("Display")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).tint(TrackerTheme.accent)
        .sheet(isPresented: $showsAbout) {
            AboutAeroTrack(pollingInterval: store.pollingInterval)
        }
        #if DEBUG
        .fullScreenCover(isPresented: $showsAircraftPreview) {
            AircraftPreviewScreen()
        }
        #endif
    }
}
