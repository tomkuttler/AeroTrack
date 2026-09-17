# AeroTrack

An iOS 26+ proof of concept for spatial aircraft visualization over Apple Maps. Open `AeroTrack.xcodeproj`, choose the AeroTrack scheme, and run on an iPhone or simulator. The project is generated from `project.yml`; run `xcodegen generate` after adding files or changing targets.

## Creating or continuing aircraft assets

Start with [the asset folder guide](AssetSources/README.md) and [the current comparison handoff](AssetSources/NEW_CHAT_HANDOFF.md). AI assets are under `AssetSources/AI/`. The downloaded white and Lufthansa A380s are integrated from `AssetSources/OpenSource/A380/`; see [their conversion guide](AssetSources/OpenSource/A380/README.md). `AssetSources/OpenSource/A320/` remains ready for a future same-airframe comparison.

[The AI production workflow](AssetSources/AI/AI_WORKFLOW.md) covers AI references, Meshy upload/export, geometry, UVs, authored liveries, iOS integration and validation. [The A320 inventory](AssetSources/AI/A320/README.md) records the actual pilot files and limitations. `project.yml` bundles final USDZ files from `AssetSources/AI/Runtime/` and `AssetSources/OpenSource/Runtime/`; source downloads and documentation stay out of the app bundle.

**The authored AI A320 liveries use the unwrapped 38,504-triangle copy, not the original 162,890-triangle model.** The original has neutral materials and no UVs. Painting it requires a UV-equipped copy and a texture bake/transfer, which is still outstanding. The AI scripts retain fixed A320 assumptions/output paths. The downloaded A380 has its own converter, `Scripts/prepare_a380.py`; adapt the relevant importer before adding another source.

## Try the orientation test

1. Tap **Try demo**, or open Flights and choose **Try offline orientation demo**. The demo makes no flight API requests.
2. The first synthetic aircraft is followed automatically. Rotate the map, switch between 2D and 3D, and inspect its climb, true heading and right bank. The synthetic heading includes a four-degree crab angle relative to ground track.
3. Open Display to adjust aircraft magnification from **1×** (37.57 m for the A320) to **40×**. The live-map default is 20×; starting the A380 demo uses 10× to fit the larger model. Magnification changes geometry only, never position or altitude.
4. Drag the map to stop following. The overview button zooms out to icons. Select another aircraft from the map or Flights list to follow it.
5. In **Display → Live flight updates**, use the **1–60 second** slider or the 2s/5s/10s/60s presets. The saved default is **5 seconds**. This controls live requests; the synthetic demo is unaffected.
6. In **Display → A320 livery preview**, switch between **Lufthansa**, **Airbus house style** and **Neutral**. Selection is saved and applies to all A320s for inspection; it does not identify the real airline.
7. In **Display → A380 and model comparison**, switch **A380 paint** between White and Lufthansa, select A380 or AI A320 as **Demo aircraft**, and choose **Preview aircraft on map**. A380 paint is a manual preview for live A388 flights too.
8. Choose **Use live flight data** in Display to return to adsb.lol. The initial area is Frankfurt; panning changes the center for the next scheduled 100 NM scan.

A Debug launch argument, `--demo`, starts directly in the A380 synthetic scenario; add `--a380-white` or `--a380-lufthansa` to force either paint for inspection. `ContentView.swift` also has interactive Xcode previews for A380 · Lufthansa, A380 · White and AI A320. Each starts in synthetic follow mode without flight API polling.

## Rendering and motion

- A transparent SceneKit layer shares a world coordinate system with an `MKMapView`: east +X, altitude +Y, north −Z. The jet's nose is −Z. Attitude is composed as yaw around world up, local pitch, then local roll. Positive heading turns east, positive pitch raises the nose, positive bank lowers the right wing.
- Four public MapKit coordinate conversions recover the ground homography every frame. Camera pitch and heading extend that mapping into altitude. The recovered transform is factored into a SceneKit camera pose and a camera-local projection. Keeping those separate preserves both map alignment and correct depth ordering through a full rotation; assigning the combined world-to-clip matrix as a camera projection caused upside-down-looking surface flicker at some headings. The factorization uses Double precision before the final renderer conversion, and camera/aircraft updates share one transaction with implicit animation disabled. No MapKit field of view is guessed.
- The map uses flat elevation; this prototype does not implement terrain/building occlusion, terrain height, geoid separation, or pressure-altitude corrections. Geometric WGS84 altitude is preferred; barometric altitude is a fallback. Near-ground vertical accuracy is approximate.
- A320 flights use the bundled Meshy-generated A320 mesh. Display offers a manual Lufthansa/Airbus/neutral paint preview, defaulting to Lufthansa. Painted variants share the supplied unwrapped 38,504-triangle mesh and use authored 4K base-color textures; the original neutral mesh retains three screen-size LODs: 162,890 / 55,412 / 26,626 triangles. A388 flights use the imported white/Lufthansa A380 (6,658 triangles, eight mesh parts, preserved source materials). Other types retain the procedural jet. `AircraftModelLibrary.swift` caches each variant separately and shares immutable geometry/materials across flight nodes. See `AssetSources/AI/A320/liveries/README.md` and `Scripts/paint_a320.py` for the reproducible vector-to-UV paint pipeline. The original geometry-only conversion remains in `Scripts/prepare_a320.py`.
- The imported A320 is uniformly scaled to 37.57 m length and aligned to the existing motion axes. Its generated span is 30.296 m, narrower than a real sharklet A320; this is an approximate AI mesh for the first integration test. See `AssetSources/AI/A320/processed/README.md`. The first two demo flights use the selected A380/AI A320 demo type and the third exercises the generic fallback.
- Below **70 km camera distance**, icons become 3D models. At greater distances only heading-oriented icons are drawn. Model magnification is explicit in the inspector.
- A main-thread display link samples motion at up to 60 fps, including during gestures. Networking runs through an actor; scene and UI mutations stay on the main actor. Backgrounding suspends animation and cancels the polling task.
- Position prediction uses groundspeed, track, vertical rate, and up to 15 seconds of reported turn rate. New data is reconciled over 60% of the selected update interval, capped at eight seconds, so corrections finish before the next scheduled update. Prediction freezes at 90 seconds from observation; stale aircraft fade and are removed at 120 seconds.

## What orientation means

| Axis | Preferred data | Fallback |
| --- | --- | --- |
| Yaw | `true_heading` | Ground `track` (estimated nose direction) |
| Roll | Reported `roll` | Coordinated-turn estimate from `gs` and `track_rate`; level if unavailable |
| Pitch | Not supplied as measured attitude by this feed | Flight-path angle from vertical rate and `tas`, falling back to `gs` |

**Flight-path angle is not actual nose pitch.** Angle of attack and wind are not resolved. Polling cannot reveal maneuvers between source observations; faster requests help only when fresher telemetry is available. The inspector identifies estimates; this prototype tests rendering and prediction, not exact live six-degree-of-freedom reconstruction.

## Choosing an update interval

As an engineering starting point, use **5 seconds** for live tracking, compare **1–2 seconds** during turns, and try **5–10 seconds** during steady cruise. At 450 kt an aircraft travels about 14 km in a minute; unobserved changes in course or speed can produce large corrections after 60 seconds. Rendering still runs independently at up to 60 fps. Source freshness, network latency and prediction quality also affect the result, so no polling interval guarantees perfect motion.

## API budget

The only live flight endpoint is `https://api.adsb.lol/v2/lat/{lat}/lon/{lon}/dist/100`. One shared actor reserves a request slot **before** starting network work. It counts failures and cancellation, checks both a monotonic interval and wall time, and persists the attempt timestamp across relaunches. Region changes, selecting aircraft, switching modes and returning from the background do not bypass the selected interval. The live update slider ranges from 1 to 60 seconds (default 5 seconds), persists across launches, and reuses the last attempt timestamp when changed. Requests never overlap. There is no manual refresh or automatic immediate retry. Map tiles are supplied independently by MapKit.

- [adsb.lol API documentation](https://api.adsb.lol/docs)
- [readsb telemetry field definitions](https://github.com/wiedehopf/readsb/blob/dev/README-json.md)
- [Apple's camera projection API](https://developer.apple.com/documentation/scenekit/scncamera/projectiontransform)

SceneKit is deprecated by Apple but remains available on iOS 26+. It is used here because its public custom projection matrix supports this map-overlay experiment without an external rendering dependency. A production renderer should evaluate Metal or an appropriate supported 3D engine.

## Verification

Run the AeroTrack scheme's tests with ⌘U. The tests cover sparse/mixed JSON telemetry, timestamp units and observation age, request budgeting across restart and interval changes, invalid interval handling, adaptive correction timing, continuous prediction and stale freezing, heading wrap and correction, bounded turns, axis signs, projection at multiple headings/pitches/altitudes, initial map/scan alignment, aircraft-type selection, bundled model scale and shared LOD geometry, painted variant UVs/material isolation, imported A380 geometry/materials/axes, and synthetic live previews without flight polling, camera alignment through a full rotation and a Metal-rendered upper/lower surface occlusion sweep.

Verified with Xcode 27.2 on the iPhone 18 Pro simulator: **19 tests passed**. The live adsb.lol endpoint was also exercised successfully (85 aircraft in the scan), and the 3D demo was visually checked in the simulator.
