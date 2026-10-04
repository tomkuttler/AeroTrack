# Aircraft assets

The app uses imported aircraft models and their liveries from the OpenSource folder.

| Folder | Contents |
| --- | --- |
| [OpenSource/A220/](OpenSource/A220/README.md) | Plain white A220-300, source GLB and conversion metadata |
| [OpenSource/A319/](OpenSource/A319/README.md) | Imported A319 source GLB, authored Lufthansa livery and conversion metadata |
| [OpenSource/A380/](OpenSource/A380/README.md) | Imported white and Lufthansa A380 source GLBs, conversion metadata and renders |
| [OpenSource/A320/](OpenSource/A320/README.md) | A320-200 and A320neo source GLBs, white and Lufthansa variants, and conversion metadata |
| [OpenSource/A321/](OpenSource/A321/README.md) | White and Lufthansa A321 variants, white A321neo, source GLBs and conversion metadata |
| [OpenSource/A330/](OpenSource/A330/README.md) | Imported A330-300 source GLB, white and Lufthansa variants, and conversion metadata |
| [OpenSource/A340/](OpenSource/A340/README.md) | Imported A340-600 source GLB, white and Lufthansa variants, and conversion metadata |
| [OpenSource/A350/](OpenSource/A350/README.md) | White and Lufthansa A350-900 and A350-1000 variants, source GLBs and conversion metadata |
| [OpenSource/B747/](OpenSource/B747/README.md) | White and Lufthansa 747-8 Intercontinental, source GLB and conversion metadata |
| [OpenSource/B787/](OpenSource/B787/README.md) | White and Lufthansa 787-9 Dreamliner, source GLB and conversion metadata |
| `OpenSource/Runtime/` | Bundled base airframe USDZs and livery assets |

The app uses dedicated models for `BCS3`, `A319`, `A320`, `A20N`, `A321`, `A21N`, `A333`, `A346`, `A359`, `A35K`, `A388`, `B748` and `B789`. Unsupported types use the procedural generic jet. Live flights use the White model for their aircraft type. **Try demo** shows one aircraft of each model and livery on the map. Select an aircraft on the map or in **Flights** to follow it. `ContentView.swift` provides named Xcode previews for the lineup and individual models.

## Adding a livery

Use `OpenSource/Runtime/Liveries/<airframe>/<livery-id>/`. Match the airframe folder to the catalog's airframe ID, such as `A320` or `A320neo`, and give each livery a lowercase ID such as `lufthansa`. Put `materials.json`, any textures, and the optional `decals.usdz` together in that folder. The recipe uses the existing airframe’s UV layout and material slot names.

Add one entry to the root [catalog.json](OpenSource/Runtime/Liveries/catalog.json). For example, the A320 Lufthansa entry uses this path relative to `Liveries/`.

```json
{ "airframe": "A320", "id": "lufthansa", "displayName": "Lufthansa", "materials": "A320/lufthansa/materials.json" }
```

Texture filenames in `materials.json` and the optional `decals` filename in the catalog are relative to the recipe’s folder. Add another livery for the A320 as a sibling of `Liveries/A320/lufthansa/`.

The demo picks up the new entry automatically. In debug builds, use `--demo --a320-<livery-id>` to focus on the new paint for an A320. Live flights continue to use White.

## Adding an airframe

For another model, create a folder under `OpenSource/` for its aircraft type and retain the original download. Prefer a self-contained GLB; keep any companion textures, source page, author and supplied license/credits with it. A new airframe requires inspection, conversion and an entry in `AircraftModelKind`. Do not feed an unrelated source into the A320 or A380 converters without adapting their input assumptions and output names.

`project.yml` bundles the base airframe USDZs and the complete `Liveries/` folder from `OpenSource/Runtime/`. Source GLBs, references, documentation and the archived AI assets are outside the app bundle. [Model attribution](OpenSource/credits.md) is also displayed in the app's About sheet.

See [NEW_CHAT_HANDOFF.md](NEW_CHAT_HANDOFF.md) for current state and continuation notes.
