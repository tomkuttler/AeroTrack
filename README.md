<div align="center">

# AeroTrack

<a href="https://www.swift.org">
    <img alt="Swift" src="https://img.shields.io/badge/swift-F54A2A?style=for-the-badge&logo=swift&logoColor=white" /></a>
<br>
<br>

![AeroTrack on iPhone showing live traffic around Frankfurt, a simulated Lufthansa A380 in 3D and Frankfurt Airport’s runways](docs/images/aerotrack.jpg)

</div>

AeroTrack is a 3D flight tracker for iPhone and iPad. Find a plane overhead, follow it on Apple Maps and see how its altitude changes along the way.

> ✈️ **Explore the fleet**<br>
> Open **Settings → Show all demo aircraft** to compare models and liveries side by side. The demo uses simulated flights and makes no flight data requests.

<details>
<summary>Table of Contents</summary>

- [Highlights](#highlights)
- [Features](#features)
- [Frameworks](#frameworks)
- [Requirements](#requirements)
- [Run Locally](#run-locally)
- [Data and Credits](#data-and-credits)

</details>

## Highlights

- Live ADS-B traffic and worldwide flight search without an API key
- 31 aircraft models and 105 [livery variants](AeroTrack/Runtime/Liveries/catalog.json)
- Flight paths color-coded by altitude
- Airport search by name, city, IATA or ICAO code
- Optional schedules, delays and aircraft photos from AeroDataBox

## Features

### Follow a Flight in 3D

Tap a plane to see its callsign, registration, altitude and ground speed. Tap the viewfinder to follow it as it climbs and banks. Rotate the map for a different angle or switch to **Hybrid** for satellite imagery.

AeroTrack predicts motion between reports. Expand the flight details to see which values are estimated. For example, pitch comes from the angle of the flight path and can differ from the angle of the aircraft’s nose.

<p align="center">
  <img src="docs/images/follow-flight.webp" width="260" alt="A simulated Condor A330neo banks over the map as its altitude, heading and pitch update">
</p>

### Explore Flight Paths

Tap **Fit path** in the expanded flight details to see the recorded portion of the current flight in 2D. The trail changes from blue near the ground through turquoise at 20,000 ft to gold at 40,000 ft and above. Gray indicates missing altitude data.

### Find Flights and Airports

Search nearby traffic or enter a full callsign, registration or ICAO hex code and tap **Search flights worldwide**. To explore an airport, search for `FRA` or `EDDF` and select Frankfurt Airport to see its elevation, runway lengths and surfaces.

### Aircraft and Liveries

Zoom in and aircraft icons give way to 3D models. AeroTrack uses the aircraft type and callsign to choose a model and livery. For some flights, the registration identifies the exact paint scheme, down to the color of Condor’s stripes.

<p align="center">
  <img src="docs/images/swiss-a220-100.png" width="32%" alt="SWISS Airbus A220-100">
  <img src="docs/images/lufthansa-747-8.png" width="32%" alt="Lufthansa Boeing 747-8 in the 100 Years livery">
  <img src="docs/images/condor-a330-900neo.png" width="32%" alt="Condor Airbus A330-900neo in the striped Beach livery">
</p>

In a Debug build, open **Settings → Debug → Aircraft and Liveries** to rotate a model, switch airlines and compare aircraft up close. To see the anniversary 747 above on the map, launch with `--demo --b747-8-lufthansa-100`.

## Frameworks

- Swift 6, SwiftUI and UIKit for the app and its controls
- MapKit and Core Location for the map and your position
- SceneKit for 3D aircraft and camera alignment
- Foundation and Security for networking and Keychain storage

## Requirements

- Xcode with the iOS 26 SDK or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) to generate the Xcode project
- An iPhone or iPad running iOS or iPadOS 26.0+, or a compatible simulator
- An internet connection for live traffic and map tiles

## Run Locally

1. Clone the repository and generate the project.

   ```sh
   git clone https://github.com/tomkuttler/AeroTrack.git
   cd AeroTrack
   xcodegen generate
   open AeroTrack.xcodeproj
   ```

2. Select the **AeroTrack** scheme and a simulator or device. For a physical device, choose your development team under **Signing & Capabilities**.
3. Press **⌘R**. The map opens near your location when available and defaults to Frankfurt otherwise. Tap the person icon beside the search bar to open **Settings**.

Run `xcodegen generate` again after adding source files or changing [project.yml](project.yml). Press **⌘U** in Xcode to run the tests.

<details>
<summary>Enable schedules, delays and aircraft photos</summary>

1. Subscribe to [AeroDataBox on RapidAPI](https://rapid.aerodatabox.com/pricing) and copy the `X-RapidAPI-Key` value from the API playground.
2. Open **Settings → Flight details**, paste it into **RapidAPI key** and tap **Save API key**. AeroTrack stores the key in the device’s Keychain.
3. Select a live flight to see its route and expand the details for scheduled and updated times. Availability varies by flight. Settings shows the remaining quota when the provider reports it.

</details>

## Data and Credits

[adsb.lol](https://api.adsb.lol/docs) provides live positions and flight history. The bundled airport and runway data comes from [OurAirports](https://ourairports.com/data/). [AeroDataBox](https://aerodatabox.com) supplies optional flight details.

<details>
<summary>Aircraft shown in the screenshots and gallery</summary>

- SWISS A220-100, adapted from the [Airbus A220 by BlueMesh](https://sketchfab.com/3d-models/airbus-a220-ce4fbb839e6b4bb989422426bfc8fd1c) under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).
- Lufthansa 100 Years [747-8](https://sketchfab.com/3d-models/boeing-747-830i-lufthansa-934101c4f36b4ecab6242a13507954a8) and [A380](https://sketchfab.com/3d-models/airbus-a380-800-cfd1092a207b4085a32fbb89c6b32f25), adapted from models by Nobilis 2 under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- Condor A330-900neo, converted from the supplied STARLUX model and repainted in [Condor’s stripes](LIVERIES.md#condor).

</details>

[Model credits and licenses](AeroTrack/Views/AboutAeroTrack.swift) · [Adding aircraft liveries](LIVERIES.md) · [How AeroTrack works](docs/technical-notes.md)
