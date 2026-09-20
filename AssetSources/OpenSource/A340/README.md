# Imported A340-600

`A340_lufthansa.glb` supplies **A340-600 · Lufthansa** and **A340-600 · White** in **Try demo** and as named Xcode previews. White is the default for live flights with type code `A346`. Select the livery in **Display → Aircraft preview → Live A340-600 paint**. Use `--demo --a340-white` or `--demo --a340-lufthansa` to focus a Debug build on either livery.

The conversion aligns the airframe to +Y up and −Z nose at 75.27 m long. It simplifies the mesh from 43,827 to 26,369 triangles and downsamples the three opaque livery atlases from 4,096 to 2,048 pixels per side. It keeps the original UV mapping and paint. [Lufthansa A340-600 dimensions](https://www.lufthansa.com/de/en/346)

The white variant shares the mesh and uses the blank fuselage and tail paint embedded in the source's wing atlas. The windows, doors, engines and landing gear use the original detail textures.

Run from the repository root with Python, NumPy, Node.js, ImageMagick and Apple's USD tools.

```sh
npm install --prefix /tmp/aerotrack-model-tools meshoptimizer@1.3.0
python3 Scripts/prepare_a340.py \
  --meshoptimizer /tmp/aerotrack-model-tools/node_modules/meshoptimizer/index.js
xcodegen generate
```

`manifest.json` records the source hash, mesh counts and runtime bounds. The app bundles both packages from `../Runtime/`. [Model credits](../credits.md)
