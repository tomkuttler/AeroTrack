# AeroTrack

An iOS 26+ proof of concept for spatial aircraft visualization over Apple Maps. Open `AeroTrack.xcodeproj`, choose the AeroTrack scheme, and run on an iPhone or simulator. The project is generated from `project.yml`; run `xcodegen generate` after adding files or changing targets.

## Creating or continuing aircraft assets

The app bundles base aircraft from `AeroTrack/Runtime/` and liveries from `AeroTrack/Runtime/Liveries/`. Source models and conversion notes can be kept locally in the gitignored `AssetSources/Models/` directory.

The Xcode build generates map variants for PNG and JPEG textures larger than 1,024 pixels on either edge, including textures in airframe and decal USDZ packages. The demo and live map use those variants. The standalone aircraft preview uses the original assets.

Follow [Adding aircraft liveries](LIVERIES.md) for the material format, reference-image workflow, authoring examples, verification steps, and a prompt for continuing in a new chat. This guide is tracked alongside the code.

In a debug build, open **Settings → Debug → Aircraft and Liveries**. You can also run **Aircraft and Liveries** in Xcode’s Live Preview from `AircraftPreview.swift`. Press and hold the canvas to choose an aircraft and livery or change the background color. Drag with one finger to orbit, drag with two fingers to pan, and pinch to zoom.

## Try the orientation test

1. Choose **Show all demo aircraft** in Settings, or open Flights and choose **Try offline orientation demo**. The demo makes no flight API requests.
2. Select an aircraft on the map or in **Flights** to follow it. Rotate the map, switch between 2D and 3D, and inspect its climb, heading and bank.
3. Open **Settings** to adjust aircraft magnification from **1×** to **40×**. Magnification affects the model geometry only.
4. Drag the map to stop following, or tap the overview button to return to the full lineup.
5. In **Settings → Live flight updates**, use the **1–60 second** slider or the 2s/5s/10s/60s presets. The default is **5 seconds**. This controls live requests.
6. In the demo grid, each row is one airframe, the left column is generic/White, and the next columns show Air Dolomiti, Austrian, Brussels Airlines, Discover Airlines, Edelweiss, Eurowings, ITA Airways, Lufthansa, Lufthansa Cargo, Lufthansa City, and SWISS. Missing liveries leave empty cells. Live flights use White paint on supported aircraft.
7. Choose **Use live flight data** in Settings to return to adsb.lol. After a pan or zoom settles, the app refreshes traffic for the new area.

On launch, the live map centers on your current location when available. Frankfurt is the fallback.

The Debug launch argument `--demo` opens the full lineup. Add `--<airframe-id-in-lowercase>-<livery-id>` to focus one variant, such as `--b747-400-lufthansa`. [Adding aircraft liveries](LIVERIES.md) lists the airframe IDs. `ContentView.swift` also provides named Xcode previews.

## Rendering and motion

- A transparent SceneKit layer shares a world coordinate system with an `MKMapView`: east +X, altitude +Y, north −Z. The jet's nose is −Z. Attitude is composed as yaw around world up, local pitch, then local roll. Positive heading turns east, positive pitch raises the nose, positive bank lowers the right wing.
- Four public MapKit coordinate conversions recover the ground homography every frame. Camera pitch and heading extend that mapping into altitude. The recovered transform is factored into a SceneKit camera pose and a camera-local projection. Keeping those separate preserves both map alignment and correct depth ordering through a full rotation; assigning the combined world-to-clip matrix as a camera projection caused upside-down-looking surface flicker at some headings. The factorization uses Double precision before the final renderer conversion, and camera/aircraft updates share one transaction with implicit animation disabled. No MapKit field of view is guessed.
- Standard uses flat elevation. Hybrid uses MapKit’s realistic elevation setting to allow camera tilt. The aircraft projection assumes a flat ground plane and does not implement terrain or building occlusion, terrain height, geoid separation, or pressure-altitude corrections. Geometric WGS84 altitude is preferred; barometric altitude is a fallback. Near-ground vertical accuracy is approximate.
- Live A320 flights use the imported white A320-200. Other supported types use their own assets, and unsupported types use the procedural jet. `AircraftModelLibrary.swift` caches each variant and shares its geometry and materials across flight nodes.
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

Live area scans use `https://api.adsb.lol/v2/lat/{lat}/lon/{lon}/dist/{radius}`. At launch, the first scan waits for the map viewport. AeroTrack adds a 15% buffer to the visible map radius and clamps the scan to 10–250 nautical miles. The header shows partial coverage when the view extends beyond the 250 NM limit. The scan includes the followed aircraft even when the tilted camera looks ahead of it.

The service reserves each scan **before** starting network work and persists the attempt timestamp across relaunches, including failures and cancellations. Traffic polling pauses while the user moves or zooms the map. Once it settles, one scan uses the final viewport as soon as the current request finishes, and the regular interval starts again from that attempt. Follow-camera movements use regular polling. The live update slider ranges from 1 to 60 seconds (default 5 seconds) and persists across launches. Map tiles are supplied independently by MapKit.

Selecting a live aircraft loads its full trace from `https://api.adsb.lol/1/trace/full/{icao_hex}` and fills in newer positions from the recent trace when needed. AeroTrack draws the current leg, including any departure positions the feed recorded. The app caches trace responses for one minute and serializes trace requests with area scans. The recorded trail runs from blue at ground level through turquoise to gold at 40,000 ft and above. Gray marks missing altitude. The trail follows the aircraft’s smoothed position between reports and gets thinner as you zoom out. Tap **Fit path** to zoom out to the available trail in 2D.

- [adsb.lol API documentation](https://api.adsb.lol/docs)
- [readsb telemetry field definitions](https://github.com/wiedehopf/readsb/blob/dev/README-json.md)
- [Apple's camera projection API](https://developer.apple.com/documentation/scenekit/scncamera/projectiontransform)

## Enable flight schedules and delays

1. Sign in to [AeroDataBox on RapidAPI](https://rapid.aerodatabox.com/pricing) and subscribe to the Basic plan for personal testing.
2. Open an endpoint in RapidAPI's playground and copy the value of the `X-RapidAPI-Key` header.
3. In AeroTrack, open **Settings → Flight details**, paste the key into **RapidAPI key**, and tap **Save API key**. AeroTrack stores your key in the device’s Keychain.
4. Select a live aircraft and expand its inspector to see departure and arrival times and delays. When a schedule is found, the compact inspector also shows the airport pair.

AeroTrack asks for flight status on selection and reuses recent results for up to five minutes. Airport times use the local time zone when supplied. **Updated** is AeroDataBox’s revised time, which can be an estimate or an actual time. AeroTrack calculates the delay from the scheduled and revised times when both are available. Coverage varies by flight and the Basic plan has a request quota.

## Airport markers

Tap an airport marker to see its codes, elevation, and runway details. Larger airports appear at wider zoom levels, and tapping a group of markers zooms in. If an aircraft and an airport overlap, the tap selects the aircraft.

The airport catalog is bundled from the public-domain [OurAirports downloads](https://ourairports.com/data/). Markers and airport details use the local snapshot and require no API key. To refresh it, download `airports.csv` and `runways.csv` and run `python3 Scripts/build_airport_catalog.py /path/to/airports.csv /path/to/runways.csv` from the repository root.

SceneKit is deprecated by Apple but remains available on iOS 26+. It is used here because its public custom projection matrix supports this map-overlay experiment without an external rendering dependency. A production renderer should evaluate Metal or an appropriate supported 3D engine.

## Verification

Run the AeroTrack scheme's tests with ⌘U. The tests cover sparse/mixed JSON telemetry, timestamp units and observation age, request budgeting across restart and interval changes, invalid interval handling, adaptive correction timing, continuous prediction and stale freezing, heading wrap and correction, bounded turns, axis signs, projection at multiple headings/pitches/altitudes, initial map/scan alignment, aircraft-type selection, bundled model scale and shared LOD geometry, painted variant UVs/material isolation, imported A380 geometry/materials/axes, and synthetic live previews without flight polling, camera alignment through a full rotation and a Metal-rendered upper/lower surface occlusion sweep.

Verified with Xcode 27.2 on the iPhone 18 Pro simulator: **19 tests passed**. The live adsb.lol endpoint was also exercised successfully (85 aircraft in the scan), and the 3D demo was visually checked in the simulator.
