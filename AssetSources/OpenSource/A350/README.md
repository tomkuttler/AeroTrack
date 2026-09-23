# Imported A350 models

## A350-1000

`A350-1000.glb` supplies **A350-1000 · White** and **A350-1000 · Lufthansa** in **Try demo** and as named Xcode previews. White is the default for live `A35K` flights. Choose Lufthansa under **Display → Aircraft preview → Live A350-1000 paint**. Use `--demo --a350` or `--demo --a350-lufthansa` to focus a Debug build on either variant.

The converter aligns the model to +Y up and −Z nose, scales it to 73.78 m long and simplifies the mesh from 362,242 to 60,343 triangles. [Airbus A350-1000 dimensions](https://www.aircraft.airbus.com/en/aircraft/a350/a350-1000)

The separate `A350_1000_XWB_Texture_0.png` supplies the original cabin windows, doors, cockpit glass and other surface details. The converter preserves the source UV mapping and embeds the full-resolution atlas in the USDZ.

The Lufthansa variant shares the optimized mesh and uses the white atlas as its base. It adds the standard navy tail, forward-sloping rear stripe, crane and titles, using the artwork from the A319 conversion. [Lufthansa A350-1000 fleet illustration](https://www.lufthansa.com/xx/en/discover-lufthansa/lufthansa-fleet/351)

Run from the repository root with Python, NumPy, Node.js and Apple's USD tools.

```sh
npm install --prefix /tmp/aerotrack-model-tools meshoptimizer@1.3.0
python3 Scripts/prepare_a350.py \
  --meshoptimizer /tmp/aerotrack-model-tools/node_modules/meshoptimizer/index.js
xcodegen generate
```

`manifest.json` records the source and texture hashes, mesh counts, runtime bounds and both bundled USDZs. The supplied GLB has no embedded author or license metadata.

## A350-900

`a350-900_lufthansa.glb` supplies **A350-900 · Lufthansa** and **A350-900 · White** in the Demo and as named Xcode previews. White is the default for live `A359` flights. Choose the livery under **Display → Aircraft preview → Live A350-900 paint**. Use `--demo --a350-900-white` or `--demo --a350-900-lufthansa` to focus a Debug build on either variant.

The converter scales the airframe to 66.80 m long and simplifies the engine fans, bringing the mesh from 216,576 to 60,882 triangles. It brightens the white airframe paint for the map lighting, retains the navy livery and titles, and restores the glass and white tail decal materials. [Airbus A350-900 dimensions](https://www.aircraft.airbus.com/en/aircraft/a350/a350-900)

The white variant uses the same airframe and the brighter white fuselage material on the navy tail and rear fuselage panels. It omits the airline decals and yellow door placard, leaving 58,982 triangles and retaining the windows, door outlines and engine details.

```sh
python3 Scripts/prepare_a350_900.py \
  --meshoptimizer /tmp/aerotrack-model-tools/node_modules/meshoptimizer/index.js
xcodegen generate
```

`manifest-a350-900.json` records the conversion. [Model credits](../credits.md)
