# Boeing 747-8 Intercontinental

`boeing_747_830i_lufthansa.glb` supplies **747-8 · Lufthansa** and **747-8 · White** in the Demo and as named Xcode previews. White is the default for live `B748` flights. Choose the livery under **Display → Aircraft preview → Live 747-8 paint**. Use `--demo --b747-8-white` or `--demo --b747-8-lufthansa` to focus a Debug build on either variant.

The converter aligns the passenger 747-8 to +Y up and −Z nose at 76.30 m long. It merges compatible mesh parts, retains all 9,527 triangles and preserves the original livery textures. The interior surfaces use the app's lighting. [Lufthansa 747-8 dimensions](https://www.lufthansa.com/be/en/74q)

`../Runtime/B747-8.usdz` contains the shared mesh, UVs and white paint. The white exterior atlas preserves both rows of windows, doors, panel lines and engine artwork. `../Runtime/Liveries/B747-8-lufthansa/` contains the original exterior atlas and the override that applies it to the shared mesh. Both liveries share the interior atlas. Texture preparation uses ImageMagick.

```sh
python3 Scripts/prepare_b747.py
xcodegen generate
```

`manifest.json` records the source hash, runtime bounds, mesh counts and the livery path. [Model credits](../credits.md)
