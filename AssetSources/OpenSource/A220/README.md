# Plain white A220-300

`A220.glb` supplies **A220-300 · White** in the Demo, a named Xcode preview and the live `BCS3` model. Use `--demo --a220` to focus a Debug build on it.

The converter retains all 27,526 triangles, merges compatible mesh parts and aligns the model to +Y up and −Z nose at 38.70 m long. It creates a new white fuselage texture with cockpit and cabin windows and door outlines. The wings, tail and engine nacelles use plain white materials. The supplied Air France atlas stays in the source GLB. [Airbus A220-300 dimensions](https://www.aircraft.airbus.com/en/aircraft/a220/a220-300)

```sh
python3 Scripts/prepare_a220.py
xcodegen generate
```

`manifest.json` records the original hash, runtime bounds and mesh counts. [Model credits](../credits.md)
