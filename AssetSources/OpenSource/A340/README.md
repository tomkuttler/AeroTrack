# Imported A340-600

`A340_lufthansa.glb` supplies **A340-600 · Lufthansa** and **A340-600 · White** in **Try demo** and as named Xcode previews. White is the default for live flights with type code `A346`. Select the livery in **Display → Aircraft preview → Live A340-600 paint**. Use `--demo --a340-white` or `--demo --a340-lufthansa` to focus a Debug build on either livery.

The conversion aligns the airframe to +Y up and −Z nose at 75.27 m long. It simplifies the mesh from 43,827 to 26,369 triangles and downsamples the three opaque livery atlases from 4,096 to 2,048 pixels per side. It keeps the original UV mapping and paint. [Lufthansa A340-600 dimensions](https://www.lufthansa.com/de/en/346)

`../Runtime/A340.usdz` contains the shared mesh and white paint. Its fuselage and tail use the blank paint embedded in the source's wing atlas. `../Runtime/Liveries/A340-lufthansa/` contains the original Lufthansa atlas and the material override that applies it to the fuselage and tail. Both liveries share the wing and detail textures.

Run from the repository root with Python, NumPy, Node.js, ImageMagick and Apple's USD tools.

```sh
npm install --prefix /tmp/aerotrack-model-tools meshoptimizer@1.3.0
python3 Scripts/prepare_a340.py \
  --meshoptimizer /tmp/aerotrack-model-tools/node_modules/meshoptimizer/index.js
xcodegen generate
```

`manifest.json` records the source hash, mesh counts, runtime bounds and livery path. [Model credits](../credits.md)
