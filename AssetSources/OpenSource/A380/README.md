# Imported A380 models

The untouched downloads are `A380.glb` (white) and `A380_lufthansa.glb`, both credited to **Nobilis 2** under **CC BY 4.0**. Source metadata is embedded in the GLBs and retained in `processed/manifest.json`; [../credits.md](../credits.md) records the credits. The supplied Lufthansa artwork uses a yellow crane disc; it is preserved as supplied rather than repainted into the newer navy/white scheme.

## In the app and previews

- Live flights with ICAO type **A388** use the imported A380. AI A320 and generic fallback selection remain available for their own types.
- **Display → A380 and model comparison → A380 paint** switches between White and Lufthansa. This is a saved manual paint preview applied to all A388 flights; automatic airline matching is not implemented.
- In the same section, choose **Demo aircraft → Open-source A380 / AI A320**, then **Preview aircraft on map**. Switching aircraft uses the same synthetic motion and the current magnification. Starting the A380 demo sets 10× magnification to fit the larger aircraft; adjust Model size for a true-scale comparison. The demo makes no flight API requests.
- `ContentView.swift` has named interactive Xcode previews: **A380 · Lufthansa**, **A380 · White**, and **AI A320**. They start in synthetic follow mode with rendering enabled and live flight polling disabled.
- Debug launch arguments: `--demo` starts the A380 demo with the saved paint; add `--a380-white` or `--a380-lufthansa` to force a paint for inspection.

The first two synthetic flights use the selected demo airframe; the third remains a generic B738 fallback. The AI A320 and open-source A380 are different aircraft, so this is a comparison of model appearance and rendering rather than a same-airframe geometry comparison.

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
6. Writes self-contained USDZs and runs `usdchecker`, then copies the final packages into `AssetSources/OpenSource/Runtime/` for the app build. Existing AI outputs are not touched.

No new texture painting, geometry simplification, normal-map generation or extra LODs are performed. `processed/manifest.json` records original hashes, attribution, transforms, bounds, mesh counts and omitted fan meshes. `processed/white/` and `processed/lufthansa/` contain reproducible USD intermediates, extracted original texture bytes and packaged exports. Only final runtime packages are bundled.

## Visual inspection

```sh
mkdir -p AssetSources/OpenSource/A380/previews
xcrun swift -module-cache-path /tmp/AeroTrackSwiftCache Scripts/render_aircraft.swift \
  AssetSources/OpenSource/Runtime/OpenSource-A380-lufthansa.usdz \
  AssetSources/OpenSource/A380/previews/lufthansa --keep-materials
```

Repeat with `OpenSource-A380-white.usdz` and the `white` prefix. The render helper now frames models using their bounds. Keep `--keep-materials` or it will replace the imported paint with neutral material. Inspect both sides, top, cockpit, tail, all engines and a moving map view. Native renders need GPU access.

Runtime files are `OpenSource-A380-white.usdz` and `OpenSource-A380-lufthansa.usdz`; their distinct names avoid collisions with the AI A320. `project.yml` includes `AssetSources/OpenSource/Runtime/` in the resource build phase. The app's About sheet includes model source links, author, license and conversion changes.

Validation: 17 app tests passed, including A380 material/geometry/scale/axis checks and synthetic preview behavior. Both USDZ packages passed `usdchecker`, both imported variants were rendered, and both white and Lufthansa A380s were visually checked over the moving map.
