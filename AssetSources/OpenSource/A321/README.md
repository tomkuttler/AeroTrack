# Imported A321 models

| Source | Runtime model | Source triangles | Runtime triangles |
| --- | --- | ---: | ---: |
| `A321_lufthansa.glb` | A321 · White | 78,824 | 49,982 |
| `A321_lufthansa.glb` | A321 · Lufthansa | 78,824 | 49,982 |
| `A321neo.glb` | A321neo · White | 75,166 | 75,158 |
| `A321neo.glb` | A321neo · Lufthansa | 75,166 | 75,158 |

All variants appear in **Try demo** and have named Xcode previews. Live `A321` and `A21N` flights use their respective white airframes. Use `--demo --a321-white`, `--demo --a321-lufthansa`, `--demo --a321neo-white`, or `--demo --a321neo-lufthansa` to focus the debug demo on a variant.

## A321 conversion

Run from the repository root with Python, NumPy, Node.js, ImageMagick and Apple's USD command-line tools available.

```sh
npm install --prefix /tmp/aerotrack-model-tools meshoptimizer@1.3.0
python3 Scripts/prepare_a321.py \
  --meshoptimizer /tmp/aerotrack-model-tools/node_modules/meshoptimizer/meshopt_simplifier.js
xcodegen generate
```

The converter aligns the source to +Y up and −Z nose, then scales it uniformly to 44.51 m. `../Runtime/A321.usdz` contains the shared mesh, UVs, and White paint. The White livery removes airline markings, sets paint roughness to `0.48`, and turns off emission on the painted surfaces. Textures are capped at 1,024 pixels per side. [Airbus A321ceo dimensions](https://www.aircraft.airbus.com/en/aircraft/a320-family/a321ceo)

`../Runtime/Liveries/A321/lufthansa/` contains seven original paint textures and a `materials.json` file that restores the original roughness and emission on the named materials. The emissive materials reuse their base-color texture. Both liveries share the normal maps and mechanical details. Use `--reference-directory` to export full-detail reference USDZs for visual comparison.

`manifest.json` records the source hash, mesh counts, transforms, runtime bounds and material override path. [Model credits and listing terms](../credits.md)

## A321neo conversion

Run from the repository root with Python, NumPy, ImageMagick and Apple's USD tools.

```sh
python3 Scripts/prepare_a321neo.py
python3 Scripts/paint_a321neo_lufthansa.py
xcodegen generate
```

The converter repaints the Delta belly, titles, logos and registration, removes the nose gear door lettering layer, and preserves the windows, normal maps and mechanical details. It caps textures at 1,024 pixels per side and aligns the 44.51 m airframe to +Y up and −Z nose. The app bundles `../Runtime/A321neo.usdz`. `manifest-neo.json` records the source and conversion. [Airbus A321neo dimensions](https://www.aircraft.airbus.com/en/aircraft/a320-family/a321neo)

The Lufthansa converter uses the supplied D-AIEF profile to position artwork on the shared airframe's UVs. It uses the existing A319 crane and wordmark artwork and the A321 alliance badge. The navy tail band, titles, registration, flags, and small badges are bundled as base-color overrides in `../Runtime/Liveries/A321neo/lufthansa/`.
