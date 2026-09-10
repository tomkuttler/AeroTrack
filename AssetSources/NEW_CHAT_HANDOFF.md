# AI versus open-source aircraft comparison handoff

The user is trying open-source 3D models to compare their appearance with the existing AI-generated models. The asset folders have been separated; an open-source model has not been imported yet.

Read [README.md](README.md) for the folder map. Existing AI source files and runtime USDZs are under `AssetSources/AI/`; the first new source model belongs in `AssetSources/OpenSource/A320/`.

## Current state

- AI sources, reference images, authored liveries, manifests and previews: `AI/A320/`.
- Five AI runtime packages: `AI/Runtime/`. `project.yml` explicitly bundles this folder's files with their existing USDZ filenames. The app loader and manual A320 paint selector still use them.
- New model drop-off: `OpenSource/A320/`, preferably `model.glb`, with any companion textures and source/license information.
- No open-source model, conversion pipeline or in-app AI/open-source selector has been implemented yet. Preserve the AI assets as the baseline.
- The original AI mesh has 162,890 triangles and no UVs; Neutral uses it with 55,412 / 26,626 triangle LODs. Lufthansa/Airbus use the unwrapped 38,504-triangle mesh with 4K textures. Detailed-model paint remains outstanding.
- Existing scripts in `Scripts/` have been repointed to `AssetSources/AI/`; they remain AI A320-specific. Do not feed the open-source model into them or overwrite the AI outputs.

For detailed AI production history and rebuild instructions, see [AI/NEW_CHAT_HANDOFF.md](AI/NEW_CHAT_HANDOFF.md), [AI/AI_WORKFLOW.md](AI/AI_WORKFLOW.md) and [AI/A320/README.md](AI/A320/README.md). Existing source and app work may be uncommitted; preserve the current working tree.

Reorganization validation: a fresh simulator build succeeded and all 3 existing aircraft asset tests passed. All 60 moved non-document files retained their hashes, and the five bundled USDZs matched their new source paths.

## Continue after downloading the new model

```text
Continue AeroTrack's AI versus open-source model comparison. Read
AssetSources/NEW_CHAT_HANDOFF.md and AssetSources/README.md first.

Inspect the model and companion files in AssetSources/OpenSource/A320/. Keep the
original download and the existing AI assets unchanged. Check exact aircraft variant,
geometry, transforms, dimensions, UVs and materials before choosing a converter.
Produce a separate iOS runtime asset and add a selectable comparison with the AI
A320, using the same map position, attitude and model scale. Retain material/texture
bindings and avoid resource-name collisions. Validate the exported model and its
moving map appearance. Do not use the AI-specific scripts on the new source blindly.
```

Runtime convention: metres, +Y up, −Z nose, +X right wing. Keep the existing map projection, telemetry prediction and live polling behavior unchanged during asset integration. `--demo` provides a synthetic flight for visual checks without flight API requests.
