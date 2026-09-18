# Imported A320 models

| Source GLB | In the app | ICAO type | Source triangles | Runtime triangles |
| --- | --- | --- | ---: | ---: |
| `A320.glb` | A320 · White | A320 | 2,147 | 2,147 |
| `A320_lufthansa.glb` | A320 · Lufthansa | A320 | 37,078 | 37,078 |
| `A320neo_lufthansa.glb` | A320neo · Lufthansa | A20N | 283,262 | 160,724 |
| `A320neo_lufthansa.glb` | A320neo · White | A20N | 283,262 | 160,724 |

Tap **Try demo** or **Display → Aircraft preview → Show all demo aircraft** to see the variants alongside the other models and liveries. Select an aircraft on the map or in **Flights** to follow it. Each variant also has a named Xcode preview in `ContentView.swift`. In a Debug build, use `--demo` with `--a320-white`, `--a320-lufthansa`, `--a320neo-white`, or `--a320neo-lufthansa` to focus on that model.

The white A320-200 is the default for live A320 flights. **Display → A320 models → Live A320 model** also offers the imported Lufthansa A320 and the AI A320. Live A20N flights default to the white A320neo and use the paint selected under **Live A320neo paint**.

## Conversion

The script takes the original GLBs and writes the final USDZs to `../Runtime/`. It requires Python with NumPy, Node.js, meshoptimizer 1.3.0, ImageMagick and Apple's USD command-line tools. XcodeGen includes the new packages in the app.

```sh
npm install --prefix /tmp/aerotrack-model-tools meshoptimizer@1.3.0
python3 Scripts/prepare_open_source_a320.py \
  --meshoptimizer /tmp/aerotrack-model-tools/node_modules/meshoptimizer/meshopt_simplifier.js
xcodegen generate
```

The models are aligned to +Y up and −Z nose and uniformly scaled to 37.57 m. The conversion retains the supplied paint and landing gear. It re-encodes grayscale and indexed PNGs as RGBA for SceneKit on iOS. The white A320-200's optional glTF specular extension is approximated with its base metallic/roughness material in USD Preview Surface.

The Lufthansa A320-200 retains its full mesh. Its bundled base color, metallic/roughness and normal maps are downsampled to 2,048 pixels per side. The glTF ambient-occlusion map is omitted in the USDZ conversion.

The Lufthansa A320neo conversion removes CAD edge lines and fully transparent faces. It merges same-material parts and simplifies the remaining geometry with meshoptimizer, holding the fuselage and fin detail in place around the lettering and windows. The runtime mesh has 43.3% fewer triangles. [meshoptimizer documentation](https://github.com/zeux/meshoptimizer/tree/master/js#simplifier)

The white A320neo uses the same simplified mesh. A white base-color texture replaces the blue fuselage and tail paint and the airline markings. Smoothed fuselage normals remove the shading from the source's raised wordmark. The conversion retains the windows, lights and landing gear.

The manifest records source hashes, attribution, transform and mesh counts. See the [model credits](../credits.md).
