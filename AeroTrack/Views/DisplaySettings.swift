import SwiftUI

struct DisplaySettings: View {
    @Bindable var store: TrackerStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ScanIndicatorStyle.settingsKey) private var scanIndicatorStyle = ScanIndicatorStyle.defaultStyle
    @State private var showsAbout = false
    @State private var flightStatusKey = ""
    @State private var flightStatusKeyError: String?
    #if DEBUG
    @State private var showsAircraftPreview = false
    #endif

    private var rowBackground: Color {
        colorScheme == .dark ? Color(red: 50 / 255, green: 54 / 255, blue: 84 / 255) : .white
    }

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
                        Text("\(Int(PollingInterval.minimum))s").font(.caption)
                    } maximumValueLabel: {
                        Text("60s").font(.caption)
                    }
                    .accessibilityValue("Every \(Int(store.pollingInterval)) seconds")
                    HStack {
                        ForEach([Int(PollingInterval.minimum), 5, 10, 60], id: \.self) { seconds in
                            Button("\(seconds)s") { store.pollingInterval = Double(seconds) }
                                .frame(maxWidth: .infinity)
                        }
                    }.font(.caption.bold()).buttonStyle(.borderless)
                    LabeledContent("Area scans per minute", value: (60 / store.pollingInterval).formatted(.number.precision(.fractionLength(0...1))))
                } header: { Text("Live flight updates") }
                footer: { Text("Start at 5 seconds. Try \(Int(PollingInterval.minimum)) seconds for turns or 10 seconds for cruising. Shorter intervals reduce prediction drift when fresh telemetry is available. The setting is saved and takes effect automatically. The offline demo is unaffected.") }
                .listRowBackground(rowBackground)
                Section("Flight details") {
                    LabeledContent("AeroDataBox", value: store.hasFlightStatusKey ? "Key saved" : "Key required")
                    if store.hasFlightStatusKey {
                        flightStatusQuotaRows
                    }
                    SecureField("RapidAPI key", text: $flightStatusKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button(store.hasFlightStatusKey ? "Replace API key" : "Save API key", action: saveFlightStatusKey)
                        .disabled(flightStatusKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if store.hasFlightStatusKey {
                        Button("Remove API key", role: .destructive) { updateFlightStatusKey(nil) }
                    }
                    if let flightStatusKeyError {
                        Text(flightStatusKeyError).font(.caption).foregroundStyle(TrackerTheme.warning)
                    }
                    Link("Get an AeroDataBox key on RapidAPI", destination: URL(string: "https://rapid.aerodatabox.com/pricing")!)
                }
                .listRowBackground(rowBackground)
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
                .listRowBackground(rowBackground)
                Section {
                    Button("Show all demo aircraft", systemImage: "play.circle") {
                        store.showDemo()
                        dismiss()
                    }
                } header: { Text("Demo") }
                footer: { Text("The demo places each model in a row, with white aircraft on the left and one column per airline. Empty spaces mean no bundled livery is available. Tap an aircraft to follow it.") }
                .listRowBackground(rowBackground)
                #if DEBUG
                Section {
                    Button("Aircraft and Liveries", systemImage: "cube") {
                        showsAircraftPreview = true
                    }
                } header: { Text("Debug") }
                footer: { Text("Tap the preview title to choose an airline. Use the arrows to browse its aircraft. Press and hold the canvas for direct model selection or background color.") }
                .listRowBackground(rowBackground)
                #endif
                Section {
                    LabeledContent("3D model threshold", value: "Camera distance < 70 km")
                    LabeledContent("Live scan radius", value: "100 nautical miles")
                    LabeledContent("Minimum scan interval", value: "\(Int(store.pollingInterval)) seconds")
                    LabeledContent("Correction smoothing", value: "\(store.correctionDuration.formatted(.number.precision(.fractionLength(0...1)))) seconds")
                }
                .listRowBackground(rowBackground)
                if store.isDemo {
                    Section {
                        Button("Use live flight data", systemImage: "antenna.radiowaves.left.and.right") {
                            store.toggleDemo()
                            dismiss()
                        }
                    }
                    .listRowBackground(rowBackground)
                }
                Section {
                    Button("About AeroTrack", systemImage: "info.circle") { showsAbout = true }
                }
                .listRowBackground(rowBackground)
            }
            .scrollContentBackground(.hidden)
            .background(TrackerTheme.surface)
            .navigationTitle("Settings")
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

    @ViewBuilder private var flightStatusQuotaRows: some View {
        if let quota = store.flightStatusQuota {
            let dateFormat = Date.FormatStyle(date: .abbreviated, time: .shortened)
            let resetPassed = quota.resetsAt.map { $0 <= .now } ?? false
            LabeledContent(resetPassed ? "Last reported API units" : "API units remaining") {
                if let limit = quota.limit {
                    Text("\(quota.remainingUnits, format: .number) of \(limit, format: .number)")
                } else {
                    Text(quota.remainingUnits, format: .number)
                }
            }
            LabeledContent(resetPassed ? "Quota reset" : "Quota resets",
                           value: quota.resetsAt?.formatted(dateFormat) ?? "Unavailable")
            LabeledContent("Last checked", value: quota.receivedAt.formatted(dateFormat))
        } else {
            LabeledContent("API units remaining", value: "Awaiting flight lookup")
        }
    }

    private func saveFlightStatusKey() {
        let key = flightStatusKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            flightStatusKeyError = "Paste the RapidAPI key as a single line without spaces."
            return
        }
        updateFlightStatusKey(key)
    }

    private func updateFlightStatusKey(_ key: String?) {
        do {
            try store.setFlightStatusKey(key)
            flightStatusKey = ""
            flightStatusKeyError = nil
        } catch {
            flightStatusKeyError = "The Keychain couldn’t update your API key. Try again."
        }
    }
}
