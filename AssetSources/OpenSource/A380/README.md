# Imported A380 models

The untouched downloads are `A380.glb` (white) and `A380_lufthansa.glb`, both credited to **Nobilis 2** under **CC BY 4.0**. Source metadata is embedded in the GLBs and retained in `processed/manifest.json`; [../credits.md](../credits.md) records the credits. The supplied Lufthansa artwork uses a yellow crane disc; it is preserved as supplied rather than repainted into the newer navy/white scheme.

## In the app and previews

- Live flights with ICAO type **A388** use the imported A380.
- **Display → Aircraft preview → Live A380 paint** switches between White and Lufthansa for all live A388 flights.
- Tap **Try demo** or **Display → Aircraft preview → Show all demo aircraft** to see both A380 liveries alongside the other models. Select either A380 on the map or in **Flights** to follow it. The demo makes no flight API requests.
- `ContentView.swift` has interactive Xcode previews named **A380 · Lufthansa** and **A380 · White**. They start in synthetic follow mode with rendering enabled and live flight polling disabled.
- The debug launch argument `--demo` opens the full lineup. Add `--a380-white` or `--a380-lufthansa` to start focused on that aircraft.

## Conversion

From the repository root:

```sh
python3 Scripts/prepare_a380.py
xcodegen generate
```

For source geometry inspection only, add `--inspect`; this does not generate runtime outputs. The converter is for these two inspected static GLBs, not an arbitrary compressed/animated model importer. It uses the existing NumPy installation and Apple USD command-line tools.

The conversion:

1. Traverses each active glTF scene and applies all nested node transforms, including normal transforms. Source cameras/lights are not imported.
2. Keeps a single still fan state per engine, omitting eight coincident blurred/slow fan-state meshes. Source totals are 6,778 triangles; runtime totals are **6,658 triangles in eight mesh parts** for each paint.
3. Rotates the flattened source 180° about Y so the nose points −Z and up remains +Y. A pivot near the forward fuselage barrel supports attitude rotation.
4. Uniformly scales to **72.7 m length**. The preserved model proportions give **79.027 m span**, slightly smaller than Airbus's published 79.8 m. No nonuniform geometry correction is applied. Dimensions reference: [Airbus A380 facts and figures](https://www.airbus.com/sites/g/files/jlcbta136/files/2022-02/Airbus-A380-Facts-and-Figures-February-2022.pdf).
5. Retains four materials, referenced UV0 coordinates, source PNG/JPEG base-color textures, metallic/roughness texture channels and factors, sampler wrapping and double-sided surfaces. Unused extra UV sets are not needed by these materials. glTF/USD V-origin differences are handled during conversion.
6. Checks that both sources share the same positions, faces and UVs, then writes `../Runtime/A380.usdz` with the White paint and validates it with `usdchecker`.
7. Writes the three Lufthansa color atlases and `materials.json` to `../Runtime/Liveries/A380-lufthansa/`. The paint overrides preserve the scalar roughness settings and reuse the base model's packed metalness and roughness texture.

`processed/manifest.json` records the original hashes, attribution, transforms, bounds, mesh counts, omitted fan meshes and livery path. The original GLBs contain the source textures.

## Visual inspection

```sh
mkdir -p AssetSources/OpenSource/A380/previews
xcrun swift -module-cache-path /tmp/AeroTrackSwiftCache Scripts/render_aircraft.swift \
  AssetSources/OpenSource/Runtime/A380.usdz \
  AssetSources/OpenSource/A380/previews/white --keep-materials
```

Use the **A380 · Lufthansa** Xcode preview or `--demo --a380-lufthansa` to inspect the Lufthansa textures applied by the app. Check both sides, top, cockpit, tail and engines. Native renders need GPU access.
