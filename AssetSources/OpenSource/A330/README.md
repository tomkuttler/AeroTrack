# Imported A330-300

`A330_lufthansa.glb` supplies **A330-300 · Lufthansa** and **A330-300 · White**. Both appear in **Try demo** and as named Xcode previews. Live `A333` flights default to white. **Display → Aircraft preview → Live A330-300 paint** selects the variant. Use `--demo --a330-white` or `--demo --a330-lufthansa` to focus a Debug build on either variant.

The conversion flattens the scene, compacts unused vertices, merges the 57 parts into one mesh and retains all 2,040 triangles and the original 1K livery. It scales the model to 63.66 m long and 60.39 m wide using the source proportions. The original texture is fully opaque. USD Preview Surface uses the source's core metallic and roughness values for specular shading. [Lufthansa A330-300 specifications](https://www.lufthansa.com/de/en/333)

`../Runtime/A330.usdz` contains the shared mesh, original UVs, and white paint. The white texture replaces the blue tail and aft stripe and removes the airline branding and registration. It keeps the cockpit, windows, wing details and engine artwork. `../Runtime/Liveries/A330-lufthansa/` contains the original texture and the material override that applies it to the shared airframe. The conversion uses Python with NumPy, ImageMagick and Apple USD tools.

```sh
python3 Scripts/prepare_a330.py
xcodegen generate
```

`manifest.json` records the source hash, bounds and mesh counts. The original texture credits Craig Ritchie, Kyle Meeks and Juergen Baumbusch. [Model credits](../credits.md)
