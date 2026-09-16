# Imported A320 models

| Source GLB | In the app | ICAO type | Source triangles | Runtime triangles |
| --- | --- | --- | ---: | ---: |
| `A320.glb` | A320 · White | A320 | 2,147 | 2,147 |
| `A320neo_lufthansa.glb` | A320neo · Lufthansa | A20N | 283,262 | 160,724 |

Tap **Try demo** or **Display → Aircraft preview → Show all demo aircraft** to see both imports alongside the other models and liveries. Select either import on the map or in **Flights** to follow it. Both models also have named Xcode previews in `ContentView.swift`. In a Debug build, use `--demo --a320-white` or `--demo --a320neo-lufthansa` to start the demo focused on that model.

The white A320-200 is the default for live A320 flights. **Display → A320 models** can switch live A320 flights to the AI model. The Lufthansa A320neo represents live A20N flights regardless of airline.

## Conversion

The script takes the original GLBs and writes the final USDZs to `../Runtime/`. It requires Python with NumPy, Node.js, meshoptimizer 1.3.0, ImageMagick and Apple's USD command-line tools. XcodeGen includes the new packages in the app.

```sh
npm install --prefix /tmp/aerotrack-model-tools meshoptimizer@1.3.0
python3 Scripts/prepare_open_source_a320.py \
  --meshoptimizer /tmp/aerotrack-model-tools/node_modules/meshoptimizer/meshopt_simplifier.js
xcodegen generate
```

Both models are aligned to +Y up and −Z nose and uniformly scaled to 37.57 m. The conversion retains the supplied paint and landing gear. It re-encodes grayscale and indexed PNGs as RGBA for SceneKit on iOS. The white model's optional glTF specular extension is approximated with its base metallic/roughness material in USD Preview Surface.

The Lufthansa conversion removes CAD edge lines and fully transparent faces. It merges same-material parts and simplifies the remaining geometry with meshoptimizer, holding the fuselage and fin detail in place around the lettering and windows. The runtime mesh has 43.3% fewer triangles. [meshoptimizer documentation](https://github.com/zeux/meshoptimizer/tree/master/js#simplifier)

The manifest records source hashes, attribution, transform and mesh counts. See the [model credits](../credits.md).
