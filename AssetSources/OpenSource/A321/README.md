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

The converter aligns the source to +Y up and −Z nose, then scales it uniformly to 44.51 m. Both liveries use the same simplified mesh and UVs. The Lufthansa conversion retains base color, transparency, emission and normal maps, with textures capped at 1,024 pixels per side. [Airbus A321ceo dimensions](https://www.aircraft.airbus.com/en/aircraft/a320-family/a321ceo)

The generic conversion repaints the blue tail and fuselage, removes the airline titles, emblems, registration and flag, and gives the fuselage a consistent white finish. It preserves the source windows, doors and mechanical details. Pass `--variant generic` to regenerate this package alone.

`manifest.json` records the original hashes, mesh counts, transforms and runtime bounds. The source GLBs stay alongside the manifest. The app bundles the USDZs from `../Runtime/`. [Model credits and listing terms](../credits.md)
