# AI versus downloaded aircraft comparison handoff

The project now includes the original AI A320 and two imported A380s (white and Lufthansa). Both A380s are integrated into the app and named Xcode live previews. Read [README.md](README.md) for the folder map and [OpenSource/A380/README.md](OpenSource/A380/README.md) for conversion and verification details.

## Current state

- AI source assets and detailed history: `AI/A320/`, [AI/AI_WORKFLOW.md](AI/AI_WORKFLOW.md), [AI/NEW_CHAT_HANDOFF.md](AI/NEW_CHAT_HANDOFF.md).
- Five AI runtime packages: `AI/Runtime/`. Original neutral A320: 162,890 triangles, no UVs, with 55,412 / 26,626 triangle LODs. Authored Lufthansa/Airbus paint: separate 38,504-triangle unwrapped copy with 4K textures. Painting the original detailed AI mesh remains outstanding.
- Downloaded originals: `OpenSource/A380/A380.glb` and `A380_lufthansa.glb`. Author Nobilis 2, CC BY 4.0, with full provenance in GLB metadata, [credits](OpenSource/credits.md), the conversion manifest and the app's About sheet.
- A380 converter: `Scripts/prepare_a380.py`. Flattens scene transforms, preserves referenced materials/UVs/textures, removes eight duplicate alternate fan-state meshes, aligns to the app axes and scales uniformly to 72.7 m length. The retained model span is 79.027 m. Each runtime variant has 6,658 triangles in eight parts and four materials.
- Two new runtime packages: `OpenSource/Runtime/OpenSource-A380-white.usdz` and `OpenSource-A380-lufthansa.usdz`. `project.yml` explicitly bundles both AI and downloaded runtime folders; originals/intermediates stay outside the bundle.
- Live type selection: ICAO `A320` → AI A320, `A388` → downloaded A380. Unsupported types use the procedural generic jet. A380 material assignments are retained and cached separately for each paint.
- Display settings: independent A320 and A380 paint choices; **Demo aircraft** switches between A380 and AI A320 on the same synthetic path. White/Lufthansa selection is saved and applies manually to all live A388 flights. Automatic airline matching is not implemented.
- Named `#Preview`s in `ContentView.swift`: A380 · Lufthansa, A380 · White, AI A320. They use explicitly initialized preview stores, synthetic telemetry and active rendering, with live flight API polling disabled. A380 preview scale is 10×; AI A320 preview is 20×. Adjust the common magnification control for a true-scale comparison.
- `--demo` starts the app's synthetic A380 follow scenario. `--demo --a380-white` and `--demo --a380-lufthansa` force the corresponding variant for inspection. First two demo flights use the selected demo type; the third remains B738/generic.

The AI A320 and downloaded A380 are different aircraft. For a same-airframe geometry comparison, add a downloaded A320 under `OpenSource/A320/` (currently a drop-off folder) or create an AI A380. Preserve both origins and keep source-specific conversion outputs distinct.

Validation for the A380 integration: **17 app tests passed**, including A380 mesh/material/scale/orientation and offline preview checks. Both runtime packages passed `usdchecker` and were rendered with their imported materials. Both paints were also visually checked over the moving simulator map. The source downloads retain their original hashes.

## Continue with another model

```text
Continue AeroTrack's aircraft model comparison. Read AssetSources/NEW_CHAT_HANDOFF.md,
AssetSources/README.md and the current A380 and AI A320 READMEs first.

Inspect the newly downloaded model and companion textures before choosing a converter.
Keep all source downloads and existing AI/A380 runtime outputs unchanged. Check the
exact variant, geometry, transforms, dimensions, UVs and materials. Create separate
runtime outputs and integrate the correct ICAO type and paint selection, including
the synthetic demo and named Xcode previews where useful. Validate the packaged
materials, axes, scale and moving map appearance. Do not run a source-specific
converter on a different model blindly or claim unsupported airline matching.
```

Runtime convention: metres, +Y up, −Z nose, +X right wing. Preserve the existing map projection, telemetry prediction, flight API budgets and app lifecycle behavior during asset work. Existing source/app work may be uncommitted; keep the working tree intact.

Shared renderer fix: `MapProjection` now exposes a real camera pose and camera-local projection, factored from the recovered map homography in Double precision. `AircraftMapContainer` applies both in the same no-animation transaction as aircraft poses. Do not assign the combined world-to-clip `matrix` to `SCNCamera.projectionTransform`; that produced heading-dependent inverted depth/underside flicker across all models. Regression coverage includes full-heading alignment and Metal surface-occlusion checks (19 tests in the full suite).
