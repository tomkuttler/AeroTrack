# Imported A321 models

| Source | Runtime model | Source triangles | Runtime triangles |
| --- | --- | ---: | ---: |
| `A321_lufthansa.glb` | A321 · Generic | 78,824 | 49,982 |
| `A321_lufthansa.glb` | A321 · Lufthansa | 78,824 | 49,982 |

Both variants appear in **Try demo** and have named Xcode previews. Live `A321` flights default to Generic. **Display → Aircraft preview → Live A321 paint** applies the selected paint to all live A321 flights. Debug launch arguments `--demo --a321-generic` and `--demo --a321-lufthansa` focus the demo on the selected variant.

## Conversion

Run from the repository root with Python, NumPy, Node.js, ImageMagick and Apple's USD command-line tools available.

```sh
npm install --prefix /tmp/aerotrack-model-tools meshoptimizer@1.3.0
python3 Scripts/prepare_a321.py \
  --meshoptimizer /tmp/aerotrack-model-tools/node_modules/meshoptimizer/meshopt_simplifier.js
xcodegen generate
```

The converter aligns the source to +Y up and −Z nose, then scales it uniformly to 44.51 m. `../Runtime/OpenSource-A321.usdz` contains the shared mesh, UVs, and Generic paint. The Generic livery removes airline markings, sets paint roughness to `0.48`, and turns off emission on the painted surfaces. Textures are capped at 1,024 pixels per side. [Airbus A321ceo dimensions](https://www.aircraft.airbus.com/en/aircraft/a320-family/a321ceo)

`../Runtime/Liveries/OpenSource-A321-lufthansa/` contains seven original paint textures and a `materials.json` file that restores the original roughness and emission on the named materials. The emissive materials reuse their base-color texture. Both liveries share the normal maps and mechanical details. Use `--reference-directory` to export full-detail reference USDZs for visual comparison.

`manifest.json` records the source hash, mesh counts, transforms, runtime bounds and material override path. [Model credits and listing terms](../credits.md)
