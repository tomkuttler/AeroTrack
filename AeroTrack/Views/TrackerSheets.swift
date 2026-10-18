import SwiftUI

struct FlightList: View {
    let store: TrackerStore
    let search: String
    let collapseSheet: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let flights = store.renderTracks(at: context.date).filter {
                search.isEmpty || $0.flight.callsign.localizedStandardContains(search)
                    || $0.flight.registration.localizedStandardContains(search)
                    || (store.isDemo && store.appearance(for: $0.flight).displayName().localizedStandardContains(search))
            }

            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.isDemo ? "Demo aircraft" : "Nearby flights")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    flightSummary(count: flights.count)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 8)

                if flights.isEmpty {
                    ContentUnavailableView(
                        store.isLoading ? "Scanning airspace" : "No matching aircraft",
                        systemImage: "airplane",
                        description: search.isEmpty
                            ? Text("Move the map to another area for the next scan, or use the demo to test 3D motion.")
                            : Text("Try another search.")
                    )
                }

                ForEach(flights) { track in
                    Button {
                        store.select(track.id)
                        collapseSheet()
                    } label: {
                        flightRow(track)
                    }
                    .buttonStyle(.plain)
                    Divider()
                }

                Button(store.isDemo ? "Switch to live adsb.lol data" : "Try offline orientation demo",
                       systemImage: store.isDemo ? "antenna.radiowaves.left.and.right" : "play.circle") {
                    store.toggleDemo()
                    collapseSheet()
                }
                .padding(.vertical, 12)

                Text("Moving or zooming the map refreshes traffic once the map settles. Selecting a flight loads its recorded path back to departure when available.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    private func flightRow(_ track: FlightTrack) -> some View {
        HStack(spacing: 13) {
            Image(systemName: "airplane")
                .foregroundStyle(TrackerTheme.accent)
                .frame(width: 36, height: 36)
                .background(TrackerTheme.accent.opacity(0.1), in: .rect(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(store.isDemo ? store.appearance(for: track.flight).displayName() : track.flight.callsign)
                    .font(.headline)
                Text("\(store.isDemo ? track.flight.callsign : track.flight.registration) · \(track.flight.aircraftType)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(Int(track.flight.altitudeMeters / 0.3048)) ft")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func flightSummary(count: Int) -> Text {
        guard !store.isDemo, let coverage = store.scanCoverage else { return Text("\(count) aircraft") }
        if coverage.isPartial {
            return Text("\(count) aircraft · \(coverage.radius) NM radius · Partial coverage")
        }
        return Text("\(count) aircraft · \(coverage.radius) NM radius")
    }
}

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
        .presentationDetents([.medium, .large]).preferredColorScheme(.dark).tint(TrackerTheme.accent)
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

private struct AboutAeroTrack: View {
    let pollingInterval: TimeInterval
    @Environment(\.dismiss) private var dismiss
    private static let dedicatedAircraftTypes = AircraftModelKind.allCases
        .filter { $0 != .genericJet }
        .map(\.icaoType)
        .formatted(.list(type: .and))

    var body: some View {
        NavigationStack {
            List {
                Section("Explore") {
                    Text("Select a plane from the map or Flights list to follow it. Pinch to zoom, rotate with two fingers, and use the 2D/3D button to change perspective. Dragging stops follow mode.")
                    Text("The path starts at the earliest available position for the current flight. Colors range from blue near ground level to gold at 40,000 feet. Gray marks missing altitude. The tip follows the aircraft’s estimated position between reports. Tap Fit path to see the available track in 2D.")
                    Text("Below a 70 km camera distance, \(Self.dedicatedAircraftTypes) flights use dedicated 3D models. Other types use a generic jet. The offline demo shows every model and livery together.")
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
                    Text("Scheduled scans run every \(Int(pollingInterval)) seconds. Panning or zooming refreshes traffic after the map settles. The offline demo uses synthetic data.")
                }
                Section("A220 model credits") {
                    Text("Airbus A220 by BlueMesh, licensed under Creative Commons Attribution 3.0. AeroTrack converted it to the white A220-300 and derived the A220-100 by shortening the fuselage, adjusting the wingspan, and redrawing the cabin windows and doors.")
                    Link("Airbus A220 source", destination: URL(string: "https://sketchfab.com/3d-models/airbus-a220-ce4fbb839e6b4bb989422426bfc8fd1c")!)
                    Link("CC BY 3.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/3.0/")!)
                }
                Section("Lufthansa City livery credits") {
                    Text("AeroTrack authored the A220-300, A320neo and A319-100 Lufthansa City paints from user-supplied side-profile references. Airline marks remain the property of their owners. The crane and Lufthansa title reuse the project's existing artwork; the alliance badge comes from the supplied A321 texture.")
                    Link("Lufthansa crane artwork", destination: URL(string: "https://commons.wikimedia.org/wiki/File:Lufthansa_Logo_(Crane).svg")!)
                }
                Section("737 MAX 8 model credits") {
                    Text("Boeing 737 MAX 8 by Dlourine, licensed under Creative Commons Attribution 4.0. AeroTrack removed detached parts, simplified the mesh and converted it to meter-scale USDZ.")
                    Link("737 MAX 8 source", destination: URL(string: "https://sketchfab.com/3d-models/boeing-737-max-8-380d0315b8774117a3b1820f4857e00e")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                }
                Section("747-400 model credits") {
                    Text("British Airways Boeing 747-400 by OUTPISTON. AeroTrack repainted the exterior white and converted it to meter-scale USDZ under Creative Commons Attribution-NonCommercial-ShareAlike 4.0.")
                    Link("747-400 source", destination: URL(string: "https://sketchfab.com/3d-models/british-airways-boeing-747-400-20bdb877b722499592cdff98a077137d")!)
                    Link("CC BY-NC-SA 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by-nc-sa/4.0/")!)
                }
                Section("747-8 model credits") {
                    Text("Boeing 747-830I Lufthansa by Nobilis 2, licensed under Creative Commons Attribution 4.0. Converted to meter-scale USDZ for AeroTrack. The white variant uses the same airframe with the airline markings removed.")
                    Link("Lufthansa 747-8 source", destination: URL(string: "https://sketchfab.com/3d-models/boeing-747-830i-lufthansa-934101c4f36b4ecab6242a13507954a8")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                }
                Section("767-300 model credits") {
                    Text("Icelandair Boeing 767-319 by car66254, licensed under Creative Commons Attribution 4.0. AeroTrack repainted the aircraft white, simplified the mesh, and converted it to static meter-scale USDZ.")
                    Link("Icelandair 767-319 source", destination: URL(string: "https://sketchfab.com/3d-models/icelandair-boeing-767-319-123b5a5c3337487d9187cf3f026f61e2")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                }
                Section("777-300ER model") {
                    Text("AeroTrack converted the supplied Boeing 777-300ER GLB to a static meter-scale USDZ with optimized textures and geometry.")
                }
                Section("787-9 model credits") {
                    Text("Lufthansa Boeing 787-9 Dreamliner by car66254, licensed under Creative Commons Attribution 4.0. Converted to meter-scale USDZ with simplified geometry for AeroTrack. The white variant uses the same airframe with the airline markings removed.")
                    Link("Lufthansa 787-9 source", destination: URL(string: "https://sketchfab.com/3d-models/lufthansa-boeing-787-9-dreamliner-1d985d911bba4937b69d723cd766018d")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                }
                Section("A330 model credits") {
                    Text("The supplied A330-300 texture credits Craig Ritchie for the model and Kyle Meeks and Juergen Baumbusch for the paint kit.")
                }
                Section("A340-300 model credits") {
                    Text("Dave Love SketchFab published the Lufthansa model under Creative Commons Attribution 4.0.")
                    Text("The supplied texture credits Andrew Quintal for the original model, Jay Savelli for model development and Juergen Baumbusch for the paint kit.")
                    Link("Original Lufthansa model", destination: URL(string: "https://sketchfab.com/3d-models/lufthansa-airbus-a340-600-499ae6227c734f59a54c101a537ca6c7")!)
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
                Section("A320-200 and A320neo model credits") {
                    Text("Both A320-200 variants use the Lufthansa Airbus A320-200 by Blue Mesh. AeroTrack repainted the white variant.")
                    Link("A320-200 source", destination: URL(string: "https://sketchfab.com/3d-models/airbus-a320-200-lufthansa-d78fe1ede1f7483cb9fd7734d055b417")!)
                    Text("Lufthansa Airbus A320neo (A320-271N) by car66254, licensed under Creative Commons Attribution 4.0.")
                    Link("Lufthansa A320neo source", destination: URL(string: "https://sketchfab.com/3d-models/lufthansa-airbus-a320-271n-a58ab801a4a74ac8a7c8371832a06ba5")!)
                    Link("CC BY 4.0 license", destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!)
                    Text("Converted to USDZ, aligned and rescaled for AeroTrack. The A320neo mesh was simplified and CAD edge lines were removed.")
                }
                Section("A321 and A321neo model credits") {
                    Link("Airbus A321 Lufthansa by Omni Studio 3D", destination: URL(string: "https://sketchfab.com/3d-models/airbus-a321-lufthansa-210bc8e4dfa64bf3a7872692550aedaa")!)
                    Text("Both A321 variants share this mesh. AeroTrack optimized the mesh and repainted the generic variant.")
                    Link("Airbus A321neo Delta Airlines by Omni Studio 3D", destination: URL(string: "https://sketchfab.com/3d-models/airbus-a321neo-delta-airlines-a217b16402584c8a9e97790991293132")!)
                    Text("AeroTrack repainted the A321neo white and converted it to meter-scale USDZ.")
                }
                Section("A319-100 model credits") {
                    Text("The supplied A319-100 texture credits Bluescreen. AeroTrack optimized the model and painted the Lufthansa variant using reference photos.")
                    Link("Lufthansa A319-100 reference photo", destination: URL(string: "https://www.flugzeug-bild.de/bild/passagierflugzeuge~airbus~a-319/161823/lufthansa-lh-dlh-d-ailk-aschaffenburg-airbus-a.html")!)
                    Link("Lufthansa crane artwork", destination: URL(string: "https://commons.wikimedia.org/wiki/File:Lufthansa_Logo_(Crane).svg")!)
                }
            }
            .navigationTitle("About AeroTrack").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.preferredColorScheme(.dark).tint(TrackerTheme.accent)
    }
}
