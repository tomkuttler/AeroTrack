# Aircraft assets

Assets are separated by origin for comparing downloaded models with the AI-generated pilot.

| Folder | Contents |
| --- | --- |
| [AI/](AI/README.md) | AI A320 originals, references, authored liveries, previews, manifests and runtime packages |
| [OpenSource/A380/](OpenSource/A380/README.md) | Imported white and Lufthansa A380 source GLBs, conversion metadata and renders |
| [OpenSource/A320/](OpenSource/A320/README.md) | Drop-off folder for a future open-source A320 model |
| `OpenSource/Runtime/` | Final material-preserving A380 USDZ packages bundled by the app |

The app uses the AI A320 for `A320` and the imported A380 for `A388`; unsupported types retain the generic jet. **Display → A380 and model comparison** selects white/Lufthansa paint and a synthetic A380/AI A320 map demonstration. `ContentView.swift` includes named live Xcode previews for both A380 variants and the AI A320. Paint selection is manual, without airline identification.

For another model, create a folder under `OpenSource/` for its aircraft type and retain the original download. Prefer a self-contained GLB; keep any companion textures, source page, author and supplied license/credits with it. New files still require inspection, conversion and type/paint selection code before appearing in the app. Do not feed an unrelated source into the A320 or A380 converters without adapting their input assumptions and output names.

`project.yml` bundles only final files from `AI/Runtime/` and `OpenSource/Runtime/`. Source GLBs, references and documentation are not bundled. Runtime package names include distinct airframe/origin identifiers to avoid collisions. [Model attribution](OpenSource/credits.md) is also displayed in the app's About sheet.

See [NEW_CHAT_HANDOFF.md](NEW_CHAT_HANDOFF.md) for current state and continuation notes.
