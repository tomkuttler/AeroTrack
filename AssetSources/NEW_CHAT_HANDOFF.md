# Aircraft model handoff

See [the asset folder guide](README.md) for the current fleet and the conversion instructions in each model's folder. The app bundles only the USDZ packages in `OpenSource/Runtime/`.

When adding an aircraft, inspect the source and companion textures, identify its ICAO type, and document its source and license. Prepare a meter-scale USDZ, register the model for live flights and the Demo, and add a named Xcode preview. Run `xcodegen generate` and verify the final asset in the app.

Runtime convention: metres, +Y up, −Z nose, +X right wing. Preserve the existing map projection, telemetry prediction, flight API budgets and app lifecycle behavior during asset work. Existing source/app work may be uncommitted; keep the working tree intact.

Shared renderer fix: `MapProjection` now exposes a real camera pose and camera-local projection, factored from the recovered map homography in Double precision. `AircraftMapContainer` applies both in the same no-animation transaction as aircraft poses. Do not assign the combined world-to-clip `matrix` to `SCNCamera.projectionTransform`; that produced heading-dependent inverted depth/underside flicker across all models. Regression coverage includes full-heading alignment and Metal surface-occlusion checks.
