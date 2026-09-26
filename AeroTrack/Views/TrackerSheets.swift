import SwiftUI

struct FlightList: View {
    let store: TrackerStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let flights = store.renderTracks(at: context.date).filter {
                    search.isEmpty || $0.flight.callsign.localizedStandardContains(search)
                        || $0.flight.registration.localizedStandardContains(search)
                        || (store.isDemo && store.appearance(for: $0.flight).displayName.localizedStandardContains(search))
                }
                List {
                    Section {
                        ForEach(flights) { track in
                            Button {
                                store.select(track.id)
                                dismiss()
                            } label: {
                                HStack(spacing: 13) {
                                    Image(systemName: "airplane").foregroundStyle(TrackerTheme.accent)
                                        .frame(width: 36, height: 36).background(TrackerTheme.accent.opacity(0.1), in: .rect(cornerRadius: 10))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(store.isDemo ? store.appearance(for: track.flight).displayName : track.flight.callsign)
                                            .font(.headline).foregroundStyle(.white)
                                        Text("\(store.isDemo ? track.flight.callsign : track.flight.registration) · \(track.flight.aircraftType)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(Int(track.flight.altitudeMeters / 0.3048)) ft").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                                }.padding(.vertical, 4)
                            }
                        }
                    } header: { Text(store.isDemo ? "Demo aircraft" : "Within 100 nautical miles of scan center") }
                    if flights.isEmpty {
                        ContentUnavailableView(store.isLoading ? "Scanning airspace" : "No matching aircraft", systemImage: "airplane", description: Text("Move the map to another area for the next scan, or use the demo to test 3D motion."))
                    }
                    Section {
                        Button(store.isDemo ? "Switch to live adsb.lol data" : "Try offline orientation demo", systemImage: store.isDemo ? "antenna.radiowaves.left.and.right" : "play.circle") {
                            store.toggleDemo()
                            dismiss()
                        }
                    } footer: { Text("Live requests share the update interval selected in Display across all map areas. Selecting a flight makes no additional request.") }
                }
            }
            .searchable(text: $search, prompt: store.isDemo ? "Model or livery" : "Callsign or registration")
            .navigationTitle("Flights")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.preferredColorScheme(.dark).tint(TrackerTheme.accent)
    }
}

struct DisplaySettings: View {
    @Bindable var store: TrackerStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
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
                    LabeledContent("Requests per minute", value: (60 / store.pollingInterval).formatted(.number.precision(.fractionLength(0...1))))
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
                    Picker("Live A320 model", selection: $store.liveA320Model) {
                        ForEach([AircraftModelKind.importedA320, .importedA320Lufthansa, .a320], id: \.self) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    Picker("Live AI A320 paint", selection: $store.a320Livery) {
                        ForEach(AircraftLivery.allCases) { livery in
                            Text(livery.displayName).tag(livery)
                        }
                    }
                    Picker("Live A320neo paint", selection: $store.useLufthansaA320neo) {
                        Text("White").tag(false)
                        Text("Lufthansa").tag(true)
                    }
                } header: { Text("A320 models") }
                footer: { Text("The selected A320neo paint applies to all live A20N flights.") }
                Section {
                    Picker("Live A319 paint", selection: $store.useLufthansaA319) {
                        Text("Generic").tag(false)
                        Text("Lufthansa").tag(true)
                    }
                    Picker("Live A321 paint", selection: $store.useLufthansaA321) {
                        Text("Generic").tag(false)
                        Text("Lufthansa").tag(true)
                    }
                    Picker("Live A330-300 paint", selection: $store.useLufthansaA330) {
                        Text("White").tag(false)
                        Text("Lufthansa").tag(true)
                    }
                    Picker("Live A340-600 paint", selection: $store.useLufthansaA340) {
                        Text("White").tag(false)
                        Text("Lufthansa").tag(true)
                    }
                    Picker("Live A350-900 paint", selection: $store.useLufthansaA350900) {
                        Text("White").tag(false)
                        Text("Lufthansa").tag(true)
                    }
                    Picker("Live A350-1000 paint", selection: $store.useLufthansaA350) {
                        Text("White").tag(false)
                        Text("Lufthansa").tag(true)
                    }
                    Picker("Live A380 paint", selection: $store.a380Livery) {
                        ForEach(A380Livery.allCases) { livery in
                            Text(livery.displayName).tag(livery)
                        }
                    }
                    Picker("Live 747-8 paint", selection: $store.useLufthansaB7478) {
                        Text("White").tag(false)
                        Text("Lufthansa").tag(true)
                    }
                    Picker("Live 787-9 paint", selection: $store.useLufthansaB7879) {
                        Text("White").tag(false)
                        Text("Lufthansa").tag(true)
                    }
                    Button("Show all demo aircraft", systemImage: "play.circle") {
                        store.showDemo()
                        dismiss()
                    }
                } header: { Text("Aircraft preview") }
                footer: { Text("The demo shows one aircraft of each model and livery. Tap an aircraft to follow it.") }
                Section {
                    LabeledContent("3D model threshold", value: "Camera distance < 70 km")
                    LabeledContent("Live scan radius", value: "100 nautical miles")
                    LabeledContent("Minimum request interval", value: "\(Int(store.pollingInterval)) seconds")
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
            }
            .navigationTitle("Display")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large]).preferredColorScheme(.dark).tint(TrackerTheme.accent)
    }
}

struct PrototypeInfo: View {
    let pollingInterval: TimeInterval
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Explore") {
                    Text("Select a plane from the map or Flights list to follow it. Pinch to zoom, rotate with two fingers, and use the 2D/3D button to change perspective. Dragging stops follow mode.")
                    Text("Below a 70 km camera distance, BCS3, A319, A320, A20N, A321, A333, A346, A359, A35K, A388, B748 and B789 flights use their dedicated 3D models. Other types use a generic jet. The offline demo shows every model and livery together.")
                }
                Section("Reported and estimated orientation") {
                    Text("Yaw uses true heading when reported; otherwise it follows ground track. Magnetic heading is not substituted for true heading.")
                    Text("Roll uses reported bank when available. Otherwise it is estimated from speed and turn rate, or held level when those values are missing.")
                    Text("Pitch is an estimated flight-path angle from vertical speed and true airspeed (groundspeed as fallback). It is not measured nose attitude; angle of attack and wind can make the actual pitch different.")
                }
                Section("Sparse observations") {
                    Text("Positions are predicted using speed, track and vertical rate between scans. A reported turn rate is continued for up to 15 seconds, then motion continues straight. New observations ease into place over up to 8 seconds, shortening the correction window for faster updates.")
                    Text("Prediction stops 90 seconds after the position observation. Old aircraft fade, then disappear at 120 seconds. Prediction cannot reproduce unobserved turns between scans, even with frequent polling.")
                }
                Section("Altitude") {
                    Text("Geometric WGS84 altitude is preferred; barometric altitude is used as a fallback. The map uses a flat reference surface. Terrain, geoid and atmospheric corrections are not applied, so vertical alignment near the ground is approximate.")
                }
                Section("Data") {
                    Link("adsb.lol API documentation", destination: URL(string: "https://api.adsb.lol/docs")!)
                    Text("The selected update interval (currently \(Int(pollingInterval)) seconds) limits requests, including errors, region changes and app restarts. The demo is synthetic and makes no flight API calls. This is an orientation proof of concept.")
                }
                Section("A220 model credits") {
                    Text("Airbus A220 by BlueMesh, licensed under Creative Commons Attribution 3.0. Converted to USDZ with plain white paint and new glazing and door artwork.")
                    Link("Airbus A220 source", destination: URL(string: "https://sketchfab.com/3d-models/airbus-a220-ce4fbb839e6b4bb989422426bfc8fd1c")!)
                    Link("CC BY 3.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/3.0/")!)
                }
                Section("747-8 model credits") {
                    Text("Boeing 747-830I Lufthansa by Nobilis 2, licensed under Creative Commons Attribution 4.0. Converted to meter-scale USDZ for AeroTrack. The white variant uses the same airframe with the airline markings removed.")
                    Link("Lufthansa 747-8 source", destination: URL(string: "https://sketchfab.com/3d-models/boeing-747-830i-lufthansa-934101c4f36b4ecab6242a13507954a8")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                }
                Section("787-9 model credits") {
                    Text("Lufthansa Boeing 787-9 Dreamliner by car66254, licensed under Creative Commons Attribution 4.0. Converted to meter-scale USDZ with simplified geometry for AeroTrack. The white variant uses the same airframe with the airline markings removed.")
                    Link("Lufthansa 787-9 source", destination: URL(string: "https://sketchfab.com/3d-models/lufthansa-boeing-787-9-dreamliner-1d985d911bba4937b69d723cd766018d")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                }
                Section("A330 model credits") {
                    Text("The supplied A330-300 texture credits Craig Ritchie for the model and Kyle Meeks and Juergen Baumbusch for the paint kit.")
                }
                Section("A340 model credits") {
                    Text("Lufthansa Airbus A340-600 by Dave Love SketchFab, licensed under Creative Commons Attribution 4.0.")
                    Text("The supplied texture credits Andrew Quintal for the original model, Jay Savelli for model development and Juergen Baumbusch for the paint kit.")
                    Link("Lufthansa A340-600 source", destination: URL(string: "https://sketchfab.com/3d-models/lufthansa-airbus-a340-600-499ae6227c734f59a54c101a537ca6c7")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                    Text("Converted to USDZ, aligned and rescaled for AeroTrack. The mesh and textures were reduced for the app.")
                }
                Section("A350-900 model credits") {
                    Text("A350-900 Lufthansa by arya.g.winarto, licensed under Creative Commons Attribution 4.0. Converted to USDZ with simplified engine fans and restored glass and tail decal materials. The white variant uses the same airframe with the airline markings removed.")
                    Link("Lufthansa A350-900 source", destination: URL(string: "https://sketchfab.com/3d-models/a350-900-lufthansa-09f4a206ec89489b82609b6df630dc85")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                }
                Section("A380 model credits") {
                    Text("Airbus A380 - 800 and Airbus A380-841 Lufthansa by Nobilis 2, licensed under Creative Commons Attribution 4.0.")
                    Link("White A380 source", destination: URL(string: "https://sketchfab.com/3d-models/airbus-a380-800-cfd1092a207b4085a32fbb89c6b32f25")!)
                    Link("Lufthansa A380 source", destination: URL(string: "https://sketchfab.com/3d-models/airbus-a380-841-lufthansa-edbffac71f88480c82f5690b777e7416")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                    Text("Converted to USDZ, aligned and rescaled for AeroTrack. Alternate engine-fan states removed; original artwork retained.")
                }
                Section("A320 and A320neo model credits") {
                    Text("White Airbus A320-200 by Dave Love SketchFab and Lufthansa Airbus A320neo (A320-271N) by car66254. Both are licensed under Creative Commons Attribution 4.0.")
                    Link("White A320 source", destination: URL(string: "https://sketchfab.com/3d-models/white-airbus-a320-200-cf7c3f80fced48d18d6409af66579c62")!)
                    Text("The supplied Lufthansa A320 GLB has no embedded attribution or license metadata.")
                    Link("Lufthansa A320neo source", destination: URL(string: "https://sketchfab.com/3d-models/lufthansa-airbus-a320-271n-a58ab801a4a74ac8a7c8371832a06ba5")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                    Text("Converted to USDZ, aligned and rescaled for AeroTrack. The Lufthansa model’s mesh was simplified and CAD edge lines were removed.")
                }
                Section("A321 model credits") {
                    Link("Airbus A321-200 by NATS", destination: URL(string: "https://sketchfab.com/3d-models/airbus-a321-200-1ab7435f44674e21ad9c0ce12bb0ea72")!)
                    Link("Airbus A321 Lufthansa by Omni Studio 3D", destination: URL(string: "https://sketchfab.com/3d-models/airbus-a321-lufthansa-210bc8e4dfa64bf3a7872692550aedaa")!)
                    Text("Converted to USDZ, aligned, rescaled and optimized for AeroTrack.")
                }
                Section("A319 model credits") {
                    Text("The supplied A319 texture credits Bluescreen. AeroTrack optimized the model and painted the Lufthansa variant using reference photos.")
                    Link("Lufthansa A319 reference photo", destination: URL(string: "https://www.flugzeug-bild.de/bild/passagierflugzeuge~airbus~a-319/161823/lufthansa-lh-dlh-d-ailk-aschaffenburg-airbus-a.html")!)
                    Link("Lufthansa crane artwork", destination: URL(string: "https://commons.wikimedia.org/wiki/File:Lufthansa_Logo_(Crane).svg")!)
                }
            }
            .navigationTitle("About the prototype").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.preferredColorScheme(.dark).tint(TrackerTheme.accent)
    }
}
