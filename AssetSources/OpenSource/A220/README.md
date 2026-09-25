# Plain white A220-300

`A220.glb` supplies **A220-300 · White** in the Demo, a named Xcode preview and the live `BCS3` model. Use `--demo --a220` to focus a Debug build on it.

The converter retains all 27,526 triangles, merges compatible mesh parts and aligns the model to +Y up and −Z nose at 38.70 m long. It creates a white fuselage texture with cabin windows and door outlines. A separate unbranded nose texture transfers the four cockpit panes using the source UVs. The wings, tail and engine nacelles use plain white materials. [Airbus A220-300 dimensions](https://www.aircraft.airbus.com/en/aircraft/a220/a220-300)

```sh
python3 Scripts/prepare_a220.py
xcodegen generate
```

`manifest.json` records the original hash, runtime bounds and mesh counts. [Model credits](../credits.md)
