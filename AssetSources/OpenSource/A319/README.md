# Imported A319

The supplied `A319.glb` provides the geometry for **A319 · Generic** and **A319 · Lufthansa**. Both models appear in **Try demo**, in **Flights** while the demo is active, and as named Xcode previews. Live `A319` flights default to Generic. **Display → Aircraft preview → Live A319 paint** applies the selected variant to all live A319 flights.

## Conversion

The conversion scales the model to 33.84 m, aligns the nose with −Z, and preserves the source UVs, normal map, cockpit, cabin windows and deployed landing gear. It reduces the shared mesh from 315,178 to 55,554 triangles and limits the packaged textures to 2,048 pixels per side. `../Runtime/A319.usdz` contains the shared mesh and Generic paint. [Lufthansa A319-100 dimensions](https://www.lufthansa.com/by/en/319)

`../Runtime/Liveries/A319-lufthansa/` contains the paint textures and material overrides. The forward and rear doors share texture coordinates in the source, so the shared mesh gives the rear doors their own material slot. Generic uses the same texture in both slots. Lufthansa applies a separate rear-door texture to carry the blue stripe across those doors.

The Lufthansa variant uses a white fuselage, dark-blue aft section and fin, white cranes, and readable titles on both sides. The paint is baked into the supplied atlas using the model's UVs. Reference photos guide the layout, and the crane and wordmark masks come from the existing A320 livery artwork. [D-AILK reference](https://www.flugzeug-bild.de/bild/passagierflugzeuge~airbus~a-319/161823/lufthansa-lh-dlh-d-ailk-aschaffenburg-airbus-a.html) · [D-AILD reference](https://www.flugzeug-bild.de/bild/passagierflugzeuge~airbus~a-319/178812/lufthansa-d-aild-airbus-a319-114-msn-623.html) · [Lufthansa artwork](https://commons.wikimedia.org/wiki/File:Lufthansa_Logo_(Crane).svg)

Run from the repository root with Python, NumPy, Node.js, ImageMagick and Apple's USD tools.

```sh
npm install --prefix /tmp/aerotrack-model-tools meshoptimizer@1.3.0
python3 Scripts/prepare_a319.py \
  --meshoptimizer /tmp/aerotrack-model-tools/node_modules/meshoptimizer/meshopt_simplifier.js
xcodegen generate
```

Use `--demo --a319-generic` or `--demo --a319-lufthansa` to launch a Debug build focused on that model. [Model credits](../credits.md)
