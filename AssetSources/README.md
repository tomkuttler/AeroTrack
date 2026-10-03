# Aircraft assets

The app uses imported aircraft models and their liveries from the OpenSource folder.

| Folder | Contents |
| --- | --- |
| [OpenSource/A220/](OpenSource/A220/README.md) | Plain white A220-300, source GLB and conversion metadata |
| [OpenSource/A319/](OpenSource/A319/README.md) | Imported A319 source GLB, authored Lufthansa livery and conversion metadata |
| [OpenSource/A380/](OpenSource/A380/README.md) | Imported white and Lufthansa A380 source GLBs, conversion metadata and renders |
| [OpenSource/A320/](OpenSource/A320/README.md) | A320-200 and A320neo source GLBs, white and Lufthansa variants, and conversion metadata |
| [OpenSource/A321/](OpenSource/A321/README.md) | White and Lufthansa A321 variants, source GLB and conversion metadata |
| [OpenSource/A330/](OpenSource/A330/README.md) | Imported A330-300 source GLB, white and Lufthansa variants, and conversion metadata |
| [OpenSource/A340/](OpenSource/A340/README.md) | Imported A340-600 source GLB, white and Lufthansa variants, and conversion metadata |
| [OpenSource/A350/](OpenSource/A350/README.md) | White and Lufthansa A350-900 and A350-1000 variants, source GLBs and conversion metadata |
| [OpenSource/B747/](OpenSource/B747/README.md) | White and Lufthansa 747-8 Intercontinental, source GLB and conversion metadata |
| [OpenSource/B787/](OpenSource/B787/README.md) | White and Lufthansa 787-9 Dreamliner, source GLB and conversion metadata |
| `OpenSource/Runtime/` | Final Airbus and Boeing USDZ packages bundled by the app |

The app uses dedicated models for `BCS3`, `A319`, `A320`, `A20N`, `A321`, `A333`, `A346`, `A359`, `A35K`, `A388`, `B748` and `B789`. Unsupported types use the procedural generic jet. Live flights use the White model for their aircraft type. **Try demo** shows one aircraft of each model and livery on the map. Select an aircraft on the map or in **Flights** to follow it. `ContentView.swift` provides named Xcode previews for the lineup and individual models.

## Adding a livery

Put the material recipe and textures in a folder under [OpenSource/Runtime/Liveries/](OpenSource/Runtime/Liveries/). The recipe uses the existing airframe’s UV layout and material slot names. Add an entry to [catalog.json](OpenSource/Runtime/Liveries/catalog.json) with the airframe ID, a lowercase livery ID, its display name, and the path to the material recipe relative to `Liveries/`. The optional `decals` filename and any texture filenames are relative to the recipe’s folder.

The demo picks up the new entry automatically. In debug builds, use `--demo --a320-<livery-id>` to focus on the new paint for an A320. Live flights continue to use White.

## Adding an airframe

For another model, create a folder under `OpenSource/` for its aircraft type and retain the original download. Prefer a self-contained GLB; keep any companion textures, source page, author and supplied license/credits with it. A new airframe requires inspection, conversion and an entry in `AircraftModelKind`. Do not feed an unrelated source into the A320 or A380 converters without adapting their input assumptions and output names.

`project.yml` bundles the final USDZ files from `OpenSource/Runtime/`. Source GLBs, references, documentation and the archived AI assets are outside the app bundle. [Model attribution](OpenSource/credits.md) is also displayed in the app's About sheet.

See [NEW_CHAT_HANDOFF.md](NEW_CHAT_HANDOFF.md) for current state and continuation notes.
