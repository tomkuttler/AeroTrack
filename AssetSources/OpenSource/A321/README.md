# Imported A321 models

| Source | Runtime model | Source triangles | Runtime triangles |
| --- | --- | ---: | ---: |
| `A321.glb` | A321 · Generic | 297,566 | 55,574 |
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

The converter aligns each source to +Y up and −Z nose, then scales it uniformly to 44.51 m. It merges parts with compatible materials and vertex attributes, simplifies their geometry, and caps textures at 1,024 pixels per side. The Lufthansa conversion carries over base color, transparency, emission and normal maps. The generic source's fuselage UVs extend into the millions and its window artwork does not display reliably. The imported generic model retains the plain white appearance seen in the full-detail render. [Airbus A321ceo dimensions](https://www.aircraft.airbus.com/en/aircraft/a320-family/a321ceo)

`manifest.json` records the original hashes, mesh counts, transforms and runtime bounds. The source GLBs stay alongside the manifest. The app bundles the USDZs from `../Runtime/`. [Model credits and listing terms](../credits.md)
