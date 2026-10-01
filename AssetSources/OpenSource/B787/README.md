# Boeing 787-9 Dreamliner

`lufthansa_boeing_787-9_dreamliner.glb` supplies **787-9 · Lufthansa** and **787-9 · White** in the Demo and as named Xcode previews. White is the default for live `B789` flights. Choose the livery under **Display → Aircraft preview → Live 787-9 paint**. Use `--demo --b787-9-white` or `--demo --b787-9-lufthansa` to focus a Debug build on either variant.

The converter aligns the 787-9 to +Y up and −Z nose at 62.8 m long, removes 111,381 CAD edge lines and simplifies selected meshes. `../Runtime/B787-9.usdz` contains the white airframe with 164,153 triangles and retains the original glazing, door outlines and engine texture. [Lufthansa 787-9 dimensions](https://www.lufthansa.com/by/en/boeing787)

`../Runtime/Liveries/B787-9-lufthansa/` contains the color overrides for the fuselage, tail and airline markings. Its `decals.usdz` contains the original welcome placards and adds 17 triangles when the Lufthansa livery is selected.

Run from the repository root with Python, NumPy, Node.js and Apple's USD tools.

```sh
npm install --prefix /tmp/aerotrack-model-tools meshoptimizer@1.3.0
python3 Scripts/prepare_b787.py \
  --meshoptimizer /tmp/aerotrack-model-tools/node_modules/meshoptimizer/index.js
xcodegen generate
```

`manifest.json` records the source hash, runtime bounds, mesh counts and livery paths. [Model credits](../credits.md)
