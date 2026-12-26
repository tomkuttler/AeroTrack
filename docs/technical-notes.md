# How AeroTrack works

[Back to the README](../README.md)

## From a map pin to a 3D aircraft

At a camera distance of 70 km or more, the map draws icons pointing in the direction of each aircraft. Closer in, a transparent SceneKit view over `MKMapView` draws the aircraft at their estimated positions and altitudes. The **Model size** slider scales the geometry from 1× to 40× without changing the flight data.

[MapProjection.swift](../AeroTrack/Map/MapProjection.swift) uses four MapKit coordinate conversions per frame to recover the perspective mapping of the ground plane. Camera pitch and heading extend that mapping into the air. This approach avoids guessing MapKit’s field of view.

The renderer separates the SceneKit camera pose from its [projection matrix](https://developer.apple.com/documentation/scenekit/scncamera/projectiontransform). Putting the entire world-to-screen transform in the projection matrix caused aircraft surfaces to flicker at certain headings. Keeping the transforms separate preserves depth ordering through a full rotation. Calculations use double precision until the final conversion. Camera and aircraft updates share one transaction with implicit animation disabled.

SceneKit’s custom projection support is why this prototype uses it. Apple has deprecated SceneKit, which is a consideration for future renderer work.

### Orientation and altitude

The scene uses east as +X, up as +Y and north as −Z. The nose points along −Z before rotation. The renderer applies yaw around world up, then pitch and roll around the aircraft’s local axes.

| Rotation | Positive direction | Source |
| --- | --- | --- |
| Yaw | Nose turns east from north | True heading, falling back to ground track |
| Pitch | Nose rises | Flight-path angle from vertical rate and true airspeed, falling back to ground speed |
| Roll | Right wing drops | Reported bank, falling back to a coordinated-turn estimate from ground speed and turn rate |

**Pitch is an estimate.** The feed does not supply measured nose pitch. Wind and angle of attack can make it differ from the flight-path angle. Missing vertical rate or bank inputs can leave the model level. The inspector labels the source for each axis.

AeroTrack prefers geometric WGS84 altitude and falls back to barometric altitude. Standard maps use flat elevation. Hybrid maps use realistic elevation, but the aircraft projection still assumes a flat ground plane. There is no terrain or building occlusion, geoid adjustment or pressure correction. Vertical alignment near the ground is approximate.

## Motion between reports

[FlightTrack](../AeroTrack/Models/Flight.swift) predicts position from ground speed, track and vertical rate. It applies the reported turn rate for up to 15 seconds, limited to 3° per second in either direction, then continues straight. When a new observation arrives, the renderer blends the old and new predictions over 60% of the update interval, capped at 8 seconds.

A display link samples motion at up to 60 fps, including during map gestures. Networking runs in an actor. Scene and interface updates run on the main actor. Moving the app to the background suspends animation and cancels polling. If reports stop, prediction freezes 90 seconds after the last observation. Stale aircraft fade and disappear at 120 seconds.

**Settings → Live flight updates** accepts 3–60 seconds and defaults to 5. Try 3 seconds during turns or 10 seconds in steady cruise. At 450 kt an aircraft travels almost 14 km in a minute. A longer interval can produce large corrections, and faster polling helps only when the feed has fresh observations.

## Flight data and request limits

[ADSBService.swift](../AeroTrack/Services/ADSBService.swift) coordinates area scans, worldwide searches and trace downloads. Requests start at least 3 seconds apart. After HTTP 429 the service honors `Retry-After` and remembers the cooldown across launches. MapKit loads map tiles independently.

- **Area scans** use `/v2/lat/{lat}/lon/{lon}/dist/{radius}` on `api.adsb.lol`. The first scan waits for the map to lay out. A 15% buffer around the visible area and the followed aircraft determines the radius, limited to 10–250 nautical miles. The flight list reports partial coverage when the view exceeds that limit.
- **Map gestures** pause polling. Once the map settles, the next available request scans the latest viewport and restarts the interval. Automatic camera movement while following a plane uses regular polling.
- **Flight paths** start with `/1/trace/full/{icao_hex}` and use the recent trace when needed. The service caches traces for one minute. AeroTrack draws the current leg, preserves gaps in coverage and extends the tip to the smoothed aircraft position. The line thins as you zoom out.
- **Optional flight details** come from [AeroDataBoxService.swift](../AeroTrack/Services/AeroDataBoxService.swift). Selecting a live aircraft triggers a lookup when a key is available. Matches are cached for five minutes and misses for two. Times use the airport’s local time zone when available. Delays compare scheduled times with revised times, which may be estimates or actual times.

See the [adsb.lol API](https://api.adsb.lol/docs) and [readsb telemetry field definitions](https://github.com/wiedehopf/readsb/blob/dev/README-json.md).

## Models and liveries

[AircraftAppearance.swift](../AeroTrack/Models/AircraftAppearance.swift) matches an aircraft’s type, registration and callsign to the [livery catalog](../AeroTrack/Runtime/Liveries/catalog.json). A known airframe without matching paint uses its white model. Unsupported types use a generic jet.

[AircraftModelLibrary.swift](../AeroTrack/Map/AircraftModelLibrary.swift) caches variants and shares geometry and materials across flight nodes. The [build script](../Scripts/build_map_aircraft.py) creates map variants for PNG and JPEG textures larger than 1,024 pixels on either edge, including textures inside airframe and decal USDZ packages. The live map and demo use these variants. The standalone preview uses the originals.

In a Debug build, open **Settings → Debug → Aircraft and Liveries** or use the Xcode preview in [AircraftPreview.swift](../AeroTrack/Views/AircraftPreview.swift). Tap the title to choose an airline and use the arrows to browse models. Press and hold the canvas to pick a specific aircraft or background color. Drag with one finger to orbit, drag with two to pan and pinch to zoom.

For a repeatable map test, add `--demo` to the scheme’s launch arguments. Add a second argument such as `--b747-8-lufthansa-100` to follow one variant. Each row in the demo represents an airframe. The first column holds white or generic models and the remaining columns group liveries. Empty spaces indicate missing combinations.

See [Adding aircraft liveries](../LIVERIES.md) for asset preparation, material recipes, attribution and verification. Keep local source models in the ignored `AssetSources/Models/` directory.

## Refreshing the airport catalog

Download `airports.csv` and `runways.csv` from [OurAirports](https://ourairports.com/data/). From the repository root, rebuild the bundled snapshot with the following command.

```sh
python3 Scripts/build_airport_catalog.py /path/to/airports.csv /path/to/runways.csv
```

## Verification

Run the **AeroTrack** scheme’s tests with **⌘U** in Xcode. The [test suite](../AeroTrackTests) covers telemetry decoding, prediction, request spacing, search, trails, airport data, flight schedules, model selection, materials and camera projection. Rendering tests check alignment and surface visibility through a full camera rotation.

To inspect motion visually, follow a demo aircraft, rotate the map and switch between 2D and 3D. Vary the model size while watching its heading, climb and bank. Drag to stop following and use the overview control to return to the lineup.
