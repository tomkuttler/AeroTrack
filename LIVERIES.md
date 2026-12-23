# Adding aircraft liveries

Use this guide when starting asset work in a new chat. Paths and commands are relative to the repository root. The runtime loader is [AircraftModelLibrary.swift](AeroTrack/Map/AircraftModelLibrary.swift), and airframe IDs and catalog validation are defined in [AircraftAppearance.swift](AeroTrack/Models/AircraftAppearance.swift).

## Files and IDs

Each aircraft has a white base USDZ in `AeroTrack/Runtime/`. A livery applies material overrides to that shared airframe and can add a decal USDZ. The catalog drives live 3D paint, the debug model picker, and the offline demo.

| Airframe ID | Live ICAO type |
| --- | --- |
| `A220-100` | `BCS1` |
| `A220-300` | `BCS3` |
| `A319-100` | `A319` |
| `A320-200` | `A320` |
| `A320neo` | `A20N` |
| `A321` | `A321` |
| `A321neo` | `A21N` |
| `A330-200` | `A332` |
| `A330-200F` | `A332` with a verified factory-freighter registration |
| `A330-300` | `A333` |
| `A330-800neo` | `A338` |
| `A330-900neo` | `A339` |
| `A340-300` | `A343` |
| `A350-900` | `A359` |
| `A350-1000` | `A35K` |
| `A380` | `A388` |
| `B737-800` | `B738` |
| `B737-900` | `B739` |
| `B737-MAX-8` | `B38M` |
| `B737-8200` | `B38M` with a Ryanair callsign |
| `B737-MAX-9` | `B39M` |
| `B747-400` | `B744` |
| `B747-8` | `B748` |
| `B767-300` | `B763` |
| `B777-200ER` | `B772` |
| `B777-300ER` | `B77W` |
| `B777F` | `B77L` |
| `B787-9` | `B789` |
| `E190` | `E190` |
| `E195` | `E195` |
| `E195-E2` | `E295` |

Use the airframe ID exactly, including capitalization, in filenames and the catalog. The base asset is `<airframe-id>.usdz`. Choose a livery ID using lowercase letters, digits, and single hyphens between words, such as `my-airline`. The combination of airframe ID and livery ID must be unique. White is the base appearance and reserves the ID `white`.

For an A340-300 example, create these files.

```text
AeroTrack/Runtime/Liveries/A340-300/my-airline/
    materials.json
    basecolor.jpg
```

Append this entry to [catalog.json](AeroTrack/Runtime/Liveries/catalog.json).

```json
{
  "airframe": "A340-300",
  "id": "my-airline",
  "displayName": "My Airline",
  "materials": "A340-300/my-airline/materials.json"
}
```

`materials` is relative to `AeroTrack/Runtime/Liveries/`. Texture paths and an optional catalog `decals` path are relative to the folder containing `materials.json`.

## Material overrides

`materials.json` maps exact SceneKit material names to properties. For the current A340-300, `M1` is the fuselage and tail paint slot.

```json
{
  "M1": {
    "baseColor": "basecolor.jpg"
  }
}
```

Material names and UV layouts vary by airframe. Inspect the target model's existing recipes and its USD material bindings before painting.

| Property | Value and behavior |
| --- | --- |
| `baseColor` | Relative filename of a color texture, usually RGB JPEG or RGB/RGBA PNG |
| `baseColorLinearP3` | Three linear Display P3 components for a solid color, for example `[0.02, 0.03, 0.08]` |
| `roughness` | Numeric surface roughness, conventionally 0–1 |
| `metalness` | Numeric metalness, conventionally 0–1 |
| `emissionUsesBaseColor` | `true` copies the base-color texture and its mapping settings into emission |

Specify either a texture or a solid color for a material's base color. The loader gives `baseColor` priority if both appear. Omitted properties inherit the base material. Set emission only when the target material and intended finish require it.

The loader preserves the material's texture transform, UV channel, and filtering when replacing its color. A new atlas must match that mapping. It validates every material name in the recipe. A missing texture or unmatched name causes that livery to fall back to White and logs an `AircraftAssets` error. A malformed catalog causes the app to use base paint throughout, so check the console as well as the preview.

## Painting from a reference image

1. Identify the exact airframe and collect the reference images or paths in the new chat. For the generic airline liveries established in this project, omit aircraft registrations, fleet identification codes, and individual aircraft names. Keep airline titles, aircraft-type labels, and the flags shown in the reference unless the request changes those details.
2. Inspect the base USDZ, existing paint recipes, and relevant converter. Extract its color atlases to understand which UV islands belong to the fuselage, tail, engines, wings, doors, and details.
3. Paint into the target airframe's existing UV layout. Use the white base textures as the starting point, preserving window glazing, door outlines, panel seams, mechanical detail, and the base finish. Compare reference proportions against the aligned mesh.
4. Check both physical sides. Titles should read in the correct direction on each side, and tail artwork should face the intended direction. Carry bands across material boundaries, doors, and the belly. Extend paint into UV gutters to avoid pale seams under filtering.
5. Save the textures, recipe, catalog entry, and reproducible authoring code. Record reference/artwork sources and applicable attribution in the repository and the app's credits when needed.

For inspection with Apple's USD tools, use a temporary output folder.

```sh
mkdir -p /tmp/aerotrack-livery-inspect
unzip -l AeroTrack/Runtime/A340-300.usdz
usdcat AeroTrack/Runtime/A340-300.usdz -o /tmp/aerotrack-livery-inspect/aircraft.usda
rg -n 'def Material|material:binding|inputs:file|primvars:st' /tmp/aerotrack-livery-inspect/aircraft.usda
```

The material bindings connect mesh parts to paint slots. Extract the texture filenames shown in the archive into the temporary folder for inspection.

Some parts share UVs or even the same texture swatch. The A319-100's rear doors and A321neo's dorsal antenna needed separate material bindings so the livery could paint them independently. When such a conflict exists, adapt the airframe converter and regenerate the shared asset with matching White paint. Verify its geometry and meter-scale bounds after conversion.

Optional `decals.usdz` is added as a child of the base airframe. Author decals in the same coordinate system and pivot as the base, using meters, +Y up, −Z nose, and +X right wing. Match their surface placement and check for flicker. The A350-900 and B787-9 catalog entries demonstrate this arrangement.

## Existing authoring code and inputs

| Example | What it demonstrates |
| --- | --- |
| [paint_a321neo_lufthansa.py](Scripts/paint_a321neo_lufthansa.py) | Projecting titles, tail paint, cranes, flags, and small badges into UV atlases |
| [paint_b747_400_lufthansa.py](Scripts/paint_b747_400_lufthansa.py) | Reading White textures from the bundled USDZ and adding Lufthansa paint across several materials |
| [prepare_a319.py](Scripts/prepare_a319.py) | UV triangle sampling and separate rear-door paint |
| [prepare_a340.py](Scripts/prepare_a340.py) | Replacing the fuselage/tail atlas while sharing wing and detail textures |

These scripts contain assumptions for their named model and livery. Adapt the model mapping, paint regions, output folder, and recipe for a new livery.

`Scripts/`, runtime assets, and this guide are tracked in Git. The entire `AssetSources/` folder is gitignored. The GLBs, model artwork, manifests, and model-specific notes in `AssetSources/Models/` are local inputs that a fresh checkout needs supplied separately. Save reproducibility notes in tracked files when adding a livery.

When the original GLB is unavailable, the bundled USDZ supplies the mesh, UVs, material bindings, and base textures needed to author another paint. Read those from the USD asset and adapt the painter to them. Artwork or reference images referenced only by an earlier chat must be supplied again or stored at an available path.

The A321neo painter reads `AssetSources/Models/A321/A321neo.glb`, A319-100 crane/wordmark PNGs from `AssetSources/Models/A319/artwork/`, and the alliance badge from `AssetSources/Models/A321/A321_lufthansa.glb`. The 747-400 painter uses that same artwork plus `AssetSources/Models/B747/boeing_747_400.glb` and the bundled White 747-400 USDZ. Confirm these inputs exist before running either script.

The Python painters use NumPy and ImageMagick. Converters also use Apple's `usdcat`, `usdzip`, and `usdchecker`. Some geometry converters require Node.js and meshoptimizer, with the module path supplied through `--meshoptimizer`. Inspect the converter's arguments for its specific requirements.

Run `python3 Scripts/prepare_a220_100.py` to rebuild the white A220-100 from the bundled A220-300. It shortens the cabin ahead of and behind the wing, adjusts the span outside the nacelles, and redraws the cabin windows and doors. The original BlueMesh model is credited in the app. [Airbus A220 dimensions](https://mediaassets.airbus.com/pm_38_914_914151-otwj0mvcnm.pdf)

Run `python3 Scripts/prepare_a330_200.py` to rebuild the white A330-200 from the bundled white A330-300. The converter shortens the cabin ahead of and behind the wing, adapts the window rows, and raises the fin. The derived airframe is 58.82 m long with a 60.30 m wingspan. The source mesh is by Craig Ritchie, with a paint kit by Kyle Meeks and Juergen Baumbusch. [Airbus A330-200 specifications](https://www.aircraft.airbus.com/en/aircraft/a330/a330-200?v=1.0.23), [Airbus A330-300 specifications](https://www.aircraft.airbus.com/en/aircraft/a330/a330-300)

Run `python3 Scripts/prepare_a330_200f.py` to build the white A330-200F from the bundled white A330-200. The converter removes the passenger windows and exits, adds the forward port cargo door and starboard bulk door, and reshapes the belly around the retracted nose gear. The model is 58.82 m long with a 60.30 m wingspan. Use `--demo --a330-200f-white` to preview it. [Airbus dimensions](https://www.aircraft.airbus.com/sites/default/files/2025-12/AC_A330_20251201.pdf#page=70), [Airbus door locations](https://www.aircraft.airbus.com/sites/default/files/2025-12/AC_A330_20251201.pdf#page=121)

The passenger A330-200 and the A330-200F share the `A332` designator. Live selection uses the freighter model for the known factory-built registrations in `a330FreighterRegistrations` and defaults to the passenger model for other `A332` flights. [EUROCONTROL designator](https://learningzone.eurocontrol.int/Ilp/Customs/ATCPFDB/details.aspx?ICAO=A332), [Turkish Cargo fleet](https://airlinefleet.info/images/air/tc/tc-turkishcargo.pdf), [HA-LHU aircraft record](https://www.planespotters.net/airframe/airbus-a330-200-ha-lhu-government-of-hungary/rqp0z2), [F-HMRI aircraft record](https://www.planespotters.net/airframe/airbus-a330-200-f-hmri-cma-cgm-air-cargo/e226qd)

Run `python3 Scripts/prepare_a330_800neo.py` to rebuild the white A330-800neo from the bundled white A330-900neo. The converter shortens the cabin on both sides of the wing, repaints the window rows, and adjusts the fin and wingspan. The derived airframe measures 58.36 m long with a 64.00 m wingspan and a 22.18 m wheelbase. [Airbus A330-800 specifications](https://www.aircraft.airbus.com/en/aircraft/a330/a330-800)

Run `python3 Scripts/prepare_a330_900neo.py` to rebuild the white A330-900neo from `AssetSources/Models/A330/A330-900neo.glb`. The converter removes the STARLUX titles, fin artwork and colored paint from the texture while retaining the source mesh and mechanical details. It scales the airframe to 63.69 m long. [Airbus A330-900 specifications](https://www.aircraft.airbus.com/en/aircraft/a330/a330-900)

The [777-300ER converter](Scripts/prepare_b777_300er.py) uses the supplied `AssetSources/Models/B777/Boeing_777-300ER.glb`. It keeps the white paint and the source bind pose and scales the model to Boeing's published 73.9 m length. The bundled albedo maps are up to 2048 px across, and the normal and metallic-roughness maps are up to 1024 px across. [Boeing 777 specifications](https://www.boeing.com/commercial/777)

Run `python3 Scripts/prepare_b737_800.py` to build the white 737-800 and the Ryanair livery from `AssetSources/Models/B737/B737-800_Ryanair.glb`. The converter uses a single gear-up mesh at 39.50 m long and 35.80 m wide, repaints the base atlas white, and saves the supplied Ryanair artwork as a material override with the individual registration removed. The source model is by BlueMesh. [BlueMesh’s B737-800 Ryanair model](https://sketchfab.com/3d-models/b737-800-ryanair-fe277589841f414dabff03badb25bfbb), [Boeing 737-800 dimensions](https://www.boeing.com/commercial/737ng)

Run `python3 Scripts/prepare_b737_900.py` to build the generic white 737-900 from `AssetSources/Models/B737/B737-900.glb`. The converter removes the demonstrator markings and fits blended winglets to the existing wings using the 737-800 as a visual reference. The bundled model is 42.11 m long with a 35.80 m wingspan. Use `--demo --b737-900-white` to preview it. [Boeing dimensions](https://www.boeing.com/content/dam/boeing/v2/airports/acaps/737NG_REV_C.pdf#page=36), [Boeing winglet spans](https://www.boeing.com/content/dam/boeing/v2/airports/faq/wingletspans.pdf)

Run `python3 Scripts/prepare_b737_8200.py --meshoptimizer /path/to/meshopt_simplifier.js` to build the white 737-8200 and its Ryanair livery from `AssetSources/Models/B737/Boeing_737-8200_MAX_Ryanair.glb`. Both variants share a simplified gear-up mesh with the extra exits. The Ryanair paint uses the Irish flags from the supplied atlas and omits individual aircraft markings. The offline demo flag is `--demo --b737-8200-ryanair`. [Boeing 737 MAX dimensions](https://www.boeing.com/content/dam/boeing/v2/airports/acaps/737MAX_RevK.pdf#page=26)

Run `python3 Scripts/prepare_b737_max_9.py` to build the generic white 737 MAX 9 from the bundled white 737-8200. The converter lengthens the cabin ahead of and behind the wing while retaining the MAX engines, split-tip winglets, and extra exit pair. The gear-up model is 42.11 m long with a 35.92 m wingspan. Use `--demo --b737-max-9-white` to preview it. [Boeing 737 MAX 9 dimensions](https://www.boeing.com/content/dam/boeing/v2/airports/acaps/737MAX_RevK.pdf#page=27)

The [767-300 converter](Scripts/prepare_b767_300.py) uses `AssetSources/Models/B767/icelandair_boeing_767-319.glb`. Supply `--meshoptimizer` with the path to `meshopt_simplifier.js`. The converter repaints the livery geometry white, lightens the upper wings, removes line primitives and overlapping inner faces, and simplifies the static mesh. The source winglets and extended landing gear are retained at a model length of 54.94 m. [Boeing 767-300 airport planning dimensions](https://www.boeing.com/content/dam/boeing/v2/airports/acaps/767_REV_K.pdf)

The original is by car66254 under Creative Commons Attribution 4.0. [Icelandair Boeing 767-319 source](https://sketchfab.com/3d-models/icelandair-boeing-767-319-123b5a5c3337487d9187cf3f026f61e2), [CC BY 4.0 license](https://creativecommons.org/licenses/by/4.0/)

Run `python3 Scripts/prepare_e190.py` to rebuild the white first-generation E190 from the bundled E195-E2. The converter shortens the fuselage to 36.24 m, reshapes the wings to a 28.72 m span with upright winglets, approximates the slimmer CF34 nacelles, and repaints the cabin windows and exits. [Embraer E190 airport planning dimensions](https://embraer.com/media/jwsj1u1u/e190apm_apm_190-1.pdf)

Run `python3 Scripts/prepare_e195.py` to rebuild the white first-generation E195 from the bundled E195-E2. It uses the E190 converter's wing and nacelle geometry with the E195's longer 38.66 m fuselage and a 28.72 m wingspan. [EASA type certificate](https://www.easa.europa.eu/en/downloads/7382/en)

The [E195-E2 converter](Scripts/prepare_e195_e2.py) reads `AssetSources/Models/Embraer195/Embraer_E195_E-2_Luxair.glb`. Supply `--meshoptimizer` with the path to `meshopt_simplifier.js`. It flattens the source’s gear-up pose to a static mesh, omits the enclosed landing gear, and repaints the exterior atlas white. The model is scaled to Embraer’s published 41.60 m length. [Embraer E195-E2 airport planning dimensions](https://www.embraer.com/media/vmsjxvk5/e-jets-e2_apm_e-jetse2.pdf)

Run `python3 Scripts/prepare_b777_200er.py` to rebuild the white 777-200ER from the bundled 777-300ER. It removes cabin sections ahead of and behind the wing, reshapes the wingtips, and repaints the extra overwing door as a row of windows. The nacelles reuse the source geometry. The derived model is 63.73 m long with a 60.93 m wingspan and a 25.88 m wheelbase. [Boeing 777-200 airport planning dimensions](https://www.boeing.com/content/dam/boeing/v2/airports/acaps/777-200-200ER-300_Rev_E.pdf)

Run `python3 Scripts/prepare_b777f.py` to rebuild the white 777 Freighter from the bundled 777-200ER fuselage and 777-300ER wings. It removes the passenger window rows and doors and adds the port main-deck cargo door and starboard lower-deck doors. The model is 63.73 m long with a 64.80 m wingspan. Live flights with the shared `B77L` designator use this model. [Boeing 777F airport planning dimensions](https://www.boeing.com/content/dam/boeing/v2/airports/acaps/777-200LR-300ER-F_Rev_G.pdf), [ICAO designators](https://cfapps.icao.int/doc8643/reports/Part3-By%20Model%20Number_Name.pdf)

The A340-300 converter applies a longitudinal correction to 63.69 m. Use its final aligned runtime coordinates when positioning paint. The 747-400's base includes the lighter upper wings. Reading paint from the bundled base carries those existing edits into the new livery.

The existing Lufthansa paints can be rebuilt on a computer with those local inputs.

```sh
python3 Scripts/paint_a321neo_lufthansa.py
python3 Scripts/paint_b747_400_lufthansa.py
```

## Integration and verification

Live tracks use the [ICAO operator designator](https://www.faa.gov/air_traffic/publications/atpubs/cnt_html/chap3_section_1.html) in the ADS-B callsign and require an exact airframe match in the livery catalog. The confirmed registrations below take priority. Review them if an aircraft changes operator or paint.

| Registration | Bundled paint | Source |
| --- | --- | --- |
| `D-ABPU` | Lufthansa 100 Years 787-9 | [Lufthansa anniversary fleet](https://newsroom.lufthansagroup.com/en/an-anniversary-fleet-for-lufthansa/) |
| `D-ABYN` | Lufthansa 100 Years 747-8 | [Lufthansa 747-8 announcement](https://newsroom.lufthansagroup.com/en/queen-of-the-skies-now-also-features-xxl-crane-for-100th-founding-anniversary/) |
| `D-AIFA` | Lufthansa 100 Years A350-1000 | [Lufthansa A350-1000 delivery](https://newsroom.lufthansagroup.com/en/lufthansas-first-airbus-a350-1000-welcome-to-munich/) |
| `D-AIJP` | Lufthansa City Airlines A320neo | [Lufthansa Group delivery announcement](https://newsroom.lufthansagroup.com/en/lufthansa-city-airlines-takes-delivery-of-its-first-all-new-airbus-a320neo/) |
| `D-AIMH` | Lufthansa 100 Years A380 | [Lufthansa A380 announcement](https://newsroom.lufthansagroup.com/en/lufthansa-a380-now-with-xxl-crane/) |
| `D-AIND`, `D-AING` | Lufthansa 100 Years A320neo | [Flightradar24 anniversary fleet](https://www.flightradar24.com/blog/flight-tracking-news/special-aircraft-tracking/lufthansa-100th-anniversary-fleet/), [Lufthansa A320neo announcement](https://newsroom.lufthansagroup.com/en/lufthansa-anniversary-fleet-grows-now-also-includes-a320-and-a350-with-xxl-crane/) |
| `D-AIUR` | Discover Airlines A320-200 | [Discover Airlines paint announcement](https://newsroom-en.discover-airlines.com/pressreleases/on-course-for-growth-with-new-brand-identity-eurowings-discover-is-now-discover-airlines-3270821) |
| `D-AIXL` | Lufthansa 100 Years A350-900 | [Lufthansa A350-900 announcement](https://newsroom.lufthansagroup.com/en/lufthansa-anniversary-fleet-grows-now-also-includes-a320-and-a350-with-xxl-crane/) |
| `HB-IFB` | SWISS A350-900 | [SWISS delivery announcement](https://newsroom.swiss.com/en/swiss-takes-delivery-of-its-second-airbus-a350/) |
| `HB-IHD` | Edelweiss A350-900 | [Edelweiss fifth A350 delivery](https://newsroom.flyedelweiss.com/en/edelweiss-adds-fifth-airbus-a350-to-its-fleet/) |
| `HB-IHF` | Edelweiss A350-900 | [Edelweiss first A350 delivery](https://newsroom.flyedelweiss.com/en/edelweiss-welcomes-first-airbus-a350-in-zurich/) |

### Lufthansa 100 Years

The A380 and 747-8 `lufthansa-100` liveries use the separate anniversary JPEGs in
`AssetSources/Airlines/Lufthansa`. The GLBs contain the standard Lufthansa paint.
After the existing converters' alignment, fan selection and mesh merging, the
anniversary models match the bundled A380 (6,658 triangles) and 747-8 (9,527
triangles) in geometry, material assignments and UVs. Both use the existing USDZs.

To rebuild the textures from the repository root, use `jpegtran` for lossless
vertical flips. The A380 uses atlas A for M0 and M2. Its tail and belly (M1)
and wings (M3) use opposite orientations of atlas B. The 747-8 replaces only
the exterior (M0). Each paint retains the aircraft's registration.

```sh
src=AssetSources/Airlines/Lufthansa
airbus=$src/airbus-a380-841-lufthansa-100th-year/textures
boeing=$src/boeing-747-830i-lufthansa-100th-year/textures
out=AeroTrack/Runtime/Liveries
jpegtran -perfect -flip vertical -optimize "$airbus/TFS_A380_RR_A_T.jpg" > "$out/A380/lufthansa-100/texture-0.jpg"
jpegtran -perfect -flip vertical -optimize "$airbus/TFS_A380_RR_B_T.jpg" > "$out/A380/lufthansa-100/texture-1.jpg"
cp "$airbus/TFS_A380_RR_B_T.jpg" "$out/A380/lufthansa-100/texture-3.jpg"
jpegtran -perfect -flip vertical -optimize "$boeing/FAIB_B7478_T.jpg" > "$out/B747-8/lufthansa-100/basecolor.jpg"
```

Run `python3 Scripts/paint_lufthansa_100.py` to rebuild the 787-9, A350-900,
A350-1000 and A320neo paints. Pass individual airframe IDs to rebuild
a subset. The painter uses the bundled airframes, NumPy, ImageMagick, librsvg,
Apple USD tools and the [existing Lufthansa artwork](Scripts/Artwork/lufthansa-city/README.md).

The large crane and silver 100 are drawn from the 747-8 side profile and A380
belly artwork. The left side carries the 100 with the crane at the upper left.
The right side carries the dates. Each model projects the underside logo
separately. The A350-1000 uses its original UVs, the A320neo uses its side
profiles and the A350-900 and 787-9 use surface decals over solid colors.
The A320neo paint omits a registration because two aircraft share it.
Live anniversary selection requires the exact registrations and types listed above.

### Lufthansa mainline blue

All mainline `lufthansa` paints except **B747-8 and A380** use **LH Deep Blue,
sRGB `#05164D` (5, 22, 77)** for the navy paint and Lufthansa lettering.
The older schemes on those two excluded models and all `lufthansa-city` paints
retain their own colors. The A340-300 retains its existing yellow crane and
layout; only its navy ink is standardized.

[Lufthansa's brand announcement](https://newsroom.lufthansagroup.com/en/heritage-meets-the-future-lufthansa-presents-a-new-brand-design/)
describes the darker blue introduced with the modern identity;
[the digital brand palette](https://brandfetch.com/lufthansa.com) supplies the
sRGB reference. This is a digital albedo reference, not a physical paint formula.

`Scripts/lufthansa_colors.py` is the shared color definition. The A319-100,
A321neo, A350-1000 and 747-400 painters inherit its `NAVY`; imported A320-200,
A321, A330-300 and A340 atlases are normalized in their converters using inspected
UV paint regions. Neutral shading, panel seams, antialiasing and other artwork
are preserved. Apply `normalize_texture` only to freshly exported source paint.
The A320neo, A350-900 and 787-9 solid materials use the same color converted to
**linear Display P3**, as required by `baseColorLinearP3`. The A350-900's
separate title decal uses the sRGB value while retaining its original alpha.

Rebuilding with the existing painters/converters keeps this palette. The
desktop renderer also loads livery decals and finish overrides for inspection.

### Lufthansa City (A220-300, A320neo and A319-100)

The `lufthansa-city` paints use the three user-supplied side profiles from
17 November 2026, in A220-300, A320neo, A319-100 order. Local reference copies
are kept in the gitignored `AssetSources/LufthansaCity/references/`. The tracked
authoring code and artwork rebuild all three paints without those copies or
the original GLBs:

```sh
python3 Scripts/paint_lufthansa_city.py
xcodegen generate
```

The painter retains the two-tone Lufthansa City titles, navy tail bands, crane
logos, Star Alliance badges, German/EU flags, aircraft-type labels, and the
group membership titles shown on the A319-100/A320neo references. Registrations,
fleet codes and aircraft names are omitted, including identifiers inherited
from the A319-100 White texture. City and small labels are rasterized from local
system fonts; this is a generic repaint rather than an individual registration.

`Scripts/Artwork/lufthansa-city/` contains the project's existing Lufthansa
title/crane masks and alliance badge, with provenance in its README. The
reference profiles are appearance guides, not textures projected onto the mesh.

`prepare_profile_paint_uvs.py` prepares independent port/starboard UVs for the
A220's fuselage/fin and the A320neo's white paint slots. It also gives the
A220 rudder and winglets a separate `M6` paint binding. Both base converters
invoke this preparation, and the painter can prepare an older bundled base.
Existing material names, geometry, dimensions and triangle counts are retained;
White keeps its glazing/seams and the existing A320neo Lufthansa solid-color
overrides still work. A root `paintUVLayout` marker makes preparation idempotent.
The A319-100 uses its existing `M0` body and `M1` rear-door UVs.

Horizontal stabilizers and elevators are excluded as complete mesh components,
including their inboard roots. The A319-100 painter preserves their White atlas
islands; the A320neo UV preparation maps them to the white swatch. A separate
`stabilizerPaintUVLayout` marker upgrades older A320neo profile UVs once, so
rebuilding does not reintroduce blue paint on these surfaces.

For desktop inspection with the same material recipe, render an asset with:

```sh
swiftc Scripts/render_aircraft.swift -o /tmp/render-aircraft
/tmp/render-aircraft AeroTrack/Runtime/A220-300.usdz /tmp/city-a220 \
  --keep-materials --livery AeroTrack/Runtime/Liveries/A220-300/lufthansa-city
```

The renderer writes port/starboard, front, top, underside and perspective views.
The app discovers all three paints in **Aircraft and Liveries** and the offline
demo. Focus arguments are `--a220-300-lufthansa-city`, `--a320neo-lufthansa-city`
and `--a319-100-lufthansa-city`, paired with `--demo`.

### Eurowings

The five Airbus `eurowings` liveries use the supplied side profiles in
`AssetSources/Airlines/Eurowings/`. The painter extracts the titles and nose
emblems, traces the tail paint, and recreates the flags and Lufthansa Group
marking. The profiles guide the placement of each element. The paints use
generic airframes without individual registrations. Airline marks remain the
property of their owners.

The 737 MAX 8 adapts the existing A320neo artwork and tail pattern to the
Boeing fuselage and fin. Its converter gives the two sides independent paint
UVs for readable titles on both sides. The generic adaptation uses the same
colors and markings as the Airbus liveries.

```sh
python3 Scripts/paint_eurowings.py
```

The painter starts from the bundled White USDZs. Pass an airframe ID such as
`A321neo` to rebuild just that livery. The A320neo paint also includes a small
interior liner that covers the colored crown through openings in the source
mesh's aft belly. The variants appear in **Aircraft and Liveries** and in the
Eurowings column of the offline demo. Use a launch argument such as
`--demo --b737-max-8-eurowings` to focus on the Boeing livery.

### SWISS

The ten `swiss` liveries use the side profiles in `AssetSources/Airlines/Swiss/`.
They include the SWISS titles, red fin and white cross, Star Alliance badge,
and Lufthansa Group marking. The generic paints omit individual registrations
and aircraft names. Winglet flags follow the references and the available
wing geometry. The A321's wingtip fences use their original plain finish.
Airline marks remain the property of their owners.

```sh
python3 Scripts/paint_swiss.py
```

Pass an airframe ID such as `A321` to rebuild one paint. The A350-900 uses
surface decals on its solid-color airframe. The ten paints appear in
**Aircraft and Liveries** and the offline demo's **SWISS** column.

### Austrian

The seven `austrian` liveries use the profiles in `AssetSources/Airlines/Austrian/`.
They carry the Austrian titles, tail arrow, Austrian and EU flags, and the
alliance and Lufthansa Group marks shown in each reference. The generic paints
omit registrations and aircraft names. The E195 paint follows the reference's
red winglets, tail arrow and fuselage titles. The 767-300ER artwork uses the app's B767-300 airframe.
Airline marks remain the property of their owners.

```sh
python3 Scripts/paint_austrian.py
```

Pass an airframe ID to rebuild one paint. The painter uses the shared White
USDZs and writes the textures and decals consumed by **Aircraft and Liveries**
and the offline demo's **Austrian** column.

### Brussels Airlines

The four `brussels-airlines` liveries use the A319-100, A320-200, A320neo and A330-300
profiles in `AssetSources/Airlines/Brussels/`. The painter extracts the two-line
wordmark, traces the fuselage and fin dots, and reproduces the winglet marks,
Belgian and EU flags, Star Alliance badge, and Lufthansa Group marking. The
generic paints omit registrations and fleet codes. Airline marks remain the
property of their owners.

```sh
python3 Scripts/paint_brussels.py
```

Pass an airframe ID to rebuild a single livery.
All four are available in **Aircraft and Liveries** and the offline demo's
**Brussels Airlines** column.

### ITA Airways

The nine `ita-airways` liveries use the supplied profiles in
`AssetSources/Airlines/ITA/`. The painter derives the fuselage titles,
Lufthansa Group marking, alliance badge, aircraft-type labels where shown,
and nacelle emblems from those images. It fits the Italian tricolor to each
tail and redraws the repeating aft pattern. The generic paints omit individual
registrations, fleet codes, and aircraft names. Airline marks remain the
property of their owners.

```sh
python3 Scripts/paint_ita.py
```

Pass an airframe ID to rebuild one livery. The painter uses the bundled White
USDZs and the nine local reference profiles. The paints are available in
**Aircraft and Liveries** and the offline demo's **ITA Airways** column.
To focus on the A350, launch with `--demo --a350-900-ita-airways`.

### Air Dolomiti

The E190 and E195 `air-dolomiti` liveries use the supplied profiles in
`AssetSources/Airlines/AirDolomiti/`. The painter fits the turquoise diagonal
to each tail, extracts the airline titles and emblems, and reproduces the
Lufthansa Group marking and the EU and Italian flags. The generic paints omit
individual registrations. Airline marks remain the property of their owners.

```sh
python3 Scripts/paint_air_dolomiti.py
```

Pass `E190` or `E195` to rebuild one livery. Both are available in **Aircraft
and Liveries** and in the offline demo's **Air Dolomiti** column.

### Edelweiss

The four `edelweiss` liveries use the supplied profiles in
`AssetSources/Airlines/Edelweiss/`. The painter traces the wordmark and nose
paint, fits the flower artwork to each fin, and reproduces the Swiss flags
and Lufthansa Group markings shown in the profiles. The A340-300 uses the
brighter red, blue titles, red Switzerland lettering, and flower winglets
from its profile. The generic paints omit aircraft names and registrations.
Airline marks remain the property of their owners.

```sh
python3 Scripts/paint_edelweiss.py
```

Pass an airframe ID to rebuild one livery. The A350-900 uses projected surface
decals on its solid-color airframe. All four are available in **Aircraft and
Liveries** and in the offline demo's **Edelweiss** column.

### Condor

The `condor` liveries follow the five references supplied in
`AssetSources/Airlines/Condor/`. The A320-200 uses Sunshine, the A320neo
uses Passion, the A321 uses Sea, the A321neo uses Island, and the A330-900neo
uses Beach. The painter wraps the rings around each fuselage and projects
the Condor artwork onto the skin, fin, nacelles, and winglets. It uses
separate paint geometry where the A321 UVs share space with the wings and
nacelles. Each paint represents its reference colorway without an individual
aircraft registration. [Condor fleet photography](https://condor-newsroom.condor.com/en/us/downloads/), [Condor stripe colors](https://www.condor.com/en-gb/company/our-striped-livery/)

The wordmark and circular emblem come from Condor Flugdienst GmbH. The
local A320neo and A321neo photographs credit Andre Gerwing, and the
A330-900neo photograph credits Thilo Darmstadt. [Condor logo source](https://condor-newsroom.condor.com/static/images/airline_header/condor_logo.svg)

```sh
python3 Scripts/paint_condor.py
```

Pass an airframe ID to rebuild one paint. The script uses the bundled white
USDZs and `rsvg-convert` for the bundled vector artwork. Run
`--demo --a330-900neo-condor` to focus the reference Beach livery.

Each airframe has one catalog entry. The painter exports a stripe mask next
to each recolorable albedo texture. Its value combines stripe coverage and
local shading. `decal-materials.json` supplies the same albedo and mask
pairs for belly and split-shell geometry in `decals.usdz`. The app uses
these masks to apply the difference between the reference and selected
colors, then caches the resulting aircraft template by airframe and color.

Live aircraft with a verified Condor registration use the corresponding
standard color even when the callsign is missing. Other `CFG` flights use the
reference color for their supported aircraft type, including special paints
such as FlyPink and Eintracht Frankfurt. [Condor fleet color table](https://www.condor.com/de/blog/condor-streifen-unser-ikonisches-design-und-seine-geschichte/), [FAA operator designators](https://www.faa.gov/air_traffic/publications/atpubs/cnt_html/chap3_section_3.html)

The registration table also includes later deliveries documented in flight
and in delivery photographs. [A320neo fleet photos](https://www.planespottr.de/aircraft/airbus-a320neo), [A320neo and A321neo delivery records](https://xfw-spotter.blogspot.com/search/label/Condor), [D-ANCT](https://xfw-spotter.blogspot.com/search?q=DANCT), [D-ANCU](https://groups.io/g/IRLSpotters/topics?after=1794818722368613287&index=119863217&page=2), [D-ANLI](https://www.jetphotos.com/photo/12210892), [D-AIAH](https://www.jetphotos.com/photo/12261848), [D-ANRR](https://www.flickr.com/photos/tags/anrr/)

The newer Match the Stripes list includes D-AICT in Sea. The older page
lists D-ANRH in both Island and Beach. Beach agrees with Condor’s delivery
announcement and subsequent photos of the aircraft. [Newer registration list](https://www.condor.com/de-de/entdecken/aktionen-specials/match-the-stripes/), [Older registration list](https://www.condor.com/de/entdecken/specials/match-the-stripes.jsp), [D-AICT photo](https://www.airhistory.net/photo/837383/D-AICT), [D-ANRH delivery announcement](https://condor-newsroom.condor.com/en/de/news-article/second-condor-a330neo-lands-in-frankfurt/), [D-ANRH photo](https://www.flickr.com/photos/igor_santorsula/55551869662/in/album-72177720335824270)

### Discover Airlines

The A320-200 and A330-300 `discover` liveries use the side profiles in
`AssetSources/Airlines/Discover/`. The painter traces the blue wordmark and
its yellow dot, fits the reference tail bands and circle to each fin, and
carries the blue diagonal around the aft fuselage. Surface decals carry the
German and EU flags and the Lufthansa Group marking. The generic paints omit
individual registrations. Airline marks remain the property of their owners.

```sh
python3 Scripts/paint_discover.py
```

Pass an airframe ID to rebuild one livery. Both are available in **Aircraft and
Liveries** and in the offline demo's **Discover Airlines** column.

### Lufthansa Cargo

The `B777F` livery uses the supplied profile in
`AssetSources/Airlines/LufthansaCargo/B777F.png`. The painter traces the tail
diagonal and extracts the Lufthansa Cargo wordmark. It uses the tracked
Lufthansa crane artwork for the fin and nose emblems, plus the shared LH Deep
Blue palette. The generic paint includes the Boeing 777 Freighter label and
German flag and omits the individual aircraft name and registration. Airline
marks remain the property of their owners.

```sh
python3 Scripts/paint_lufthansa_cargo.py
```

The paint is available in **Aircraft and Liveries** and the offline demo's
**Lufthansa Cargo** column. Focus the freighter with
`--demo --b777f-lufthansa-cargo`.

### SunExpress

The `B737-800` and `B737-MAX-8` paints follow the standard SunExpress scheme
in `AssetSources/Airlines/Sunexpress/`. Both carry the blue belly, orange
tail sweeps, sunburst, engine titles, and Turkish flags. The generic paints
omit individual registrations. Both use surface decals on the engines.
The MAX 8 also uses the shared profile UVs for the fuselage and surface
decals for the belly fairing and winglets. [SunExpress fleet](https://www.sunexpress.com/en-gb/company/world-of-sunexpress/fleet), [SunExpress logo artwork](https://commons.wikimedia.org/wiki/File:SunExpress_Logo.svg)

```sh
python3 Scripts/paint_sunexpress.py
```

The script uses the bundled white USDZs and `rsvg-convert` for the vector
artwork. Live `SXS` callsigns use the paint for the reported airframe. Use
`--demo --b737-800-sunexpress` or `--demo --b737-max-8-sunexpress` to preview
either aircraft. [IATA operator designators](https://www.iata.org/en/about/members/airline-list/sunexpress/407/)

### TUIfly

The `B737-800` and `B737-MAX-8` paints follow the two photos in
`AssetSources/Airlines/TUIfly/`, credited to Jan Seler and Florian Resech.
Both have the blue wave, navy aft band, red TUI titles and tail smile, German
flag, and TUI.COM engine lettering. The 737-800 keeps the silver winglets
shown in its photo. The MAX 8 carries pale blue winglets with the smile
emblem. The paints omit individual aircraft names and registrations.
[TUI logo artwork](https://commons.wikimedia.org/wiki/File:TUI_Logo_2016.svg)

```sh
python3 Scripts/paint_tuifly.py
```

The script uses the bundled airframes and `rsvg-convert`. Live `TUI`
callsigns select the paint for the reported airframe. Use
`--demo --b737-800-tuifly` or `--demo --b737-max-8-tuifly` to preview either
aircraft. [IATA operator designator](https://www.iata.org/en/about/members/airline-list/tuifly/279/)

### Wizz Air

The `A320-200`, `A320neo`, `A321`, and `A321neo` paints follow the
four photographs in `AssetSources/Airlines/WizzAir/`. They include the
outlined Wizz logo, diagonal magenta and blue fields, nacelle titles,
wingtip paint, and Hungarian flags. The generic paints omit individual
registrations. The A321 paint fits the short wingtip fences on the bundled
model. The supplied photos credit Donato Bolelli, Raoul Andries,
Rafał Kukowski, and Jost Gruchel, respectively. [Wizz Air logo artwork](https://commons.wikimedia.org/wiki/File:Wizz_Air_logo_2015.svg)

```sh
python3 Scripts/paint_wizz_air.py
```

The script uses the bundled white USDZs and `rsvg-convert` for the vector
artwork. It uses surface decals where the wing and fuselage share texture
coordinates. The catalog matches live Wizz Air Hungary `WZZ` callsigns and
supports preview flags such as `--demo --a321neo-wizz-air`. [Wizz Air Hungary operator code](https://www.iata.org/en/iata-repository/publications/economic-reports/one-size-does-not-fit-all---airline-business-models/#page=22)

### easyJet

The `A319-100`, `A320-200`, `A320neo`, and `A321neo` paints follow the
four photos in `AssetSources/Airlines/EasyJet/`. The orange ribbon wraps
from the crown toward the belly, and the orange fin carries the angled
white wordmark. Both neo aircraft carry their grey NEO markings with
type-specific numerals. The generic paints omit individual registrations
and operator-specific flags. The A320-200 paint fits the short wingtip
fences on the bundled model. [easyJet logo artwork](https://commons.wikimedia.org/wiki/File:EasyJet_logo.svg), [Airbus A320neo launch livery](https://www.airbus.com/en/newsroom/press-releases/2017-06-easyjet-receives-first-of-130-a320neo-aircraft)

```sh
python3 Scripts/paint_easyjet.py
```

The script uses the bundled white USDZs and `rsvg-convert` for the vector
artwork. The catalog matches live `EJU`, `EZS`, and `EZY` callsigns and
supports preview flags such as `--demo --a321neo-easyjet`. [FAA operator designators](https://www.faa.gov/air_traffic/publications/atpubs/cnt_html/chap3_section_3.html)

### Pegasus Airlines

The `A320-200`, `A320neo`, `A321neo`, and `B737-800` paints follow the
four photos in `AssetSources/Airlines/PegasusAirlines/`. The A320-200
reproduces the white-tail reference, and the other three carry the yellow
fin and winglets, Turkish flags, and red door outlines. The generic paints
omit individual registrations. The fuselage wordmark comes from the
airline's 2Q24 investor presentation, and the winglet emblem follows the
supplied A320neo photograph. The 737 uses surface decals for the fin and
fuselage markings where the donor atlas shares pixels with other parts.
[Pegasus investor presentation](https://www.pegasusinvestorrelations.com/medium/image/2024-q2-investor-presentation_1447/view.aspx#page=1), [Pegasus tail wordmark](https://commons.wikimedia.org/wiki/File:Pegasus_Airlines_logo.svg)

```sh
python3 Scripts/paint_pegasus_airlines.py
```

The script uses the bundled white USDZs and `rsvg-convert` for the vector
artwork. The catalog matches live `PGT` callsigns and supports preview
flags such as `--demo --b737-800-pegasus-airlines`. [IATA operator designator](https://www.iata.org/en/about/members/airline-list/pegasus-airlines/378/)

### Turkish Airlines and Turkish Cargo

The 15 paints use the photographs in `AssetSources/Airlines/TurkishAirlines/`.
The 13 passenger aircraft have navy Turkish Airlines titles. The A330-200F
and 777 Freighter have Turkish Cargo titles. The painter places the red
fin, white tail emblem, Turkish flags, and wingtip paint on each model.
It adds the Star Alliance badge where it appears in the references and
omits individual names and registrations. The tracked vector logos supply
the lettering and emblem; the photographs guide their placement.
[Turkish Airlines logo](https://commons.wikimedia.org/wiki/File:Turkish_Airlines_logo_2019.svg), [Turkish Cargo logo](https://commons.wikimedia.org/wiki/File:Turkish_Cargo_logo.svg)

```sh
python3 Scripts/paint_turkish_airlines.py
```

The script uses the bundled airframes and `rsvg-convert`. Pass an airframe ID
to rebuild a single paint. Live `THY` callsigns use the paint for the reported
airframe, including Turkish Cargo on recognized freighters. `TKC` selects
the Turkish Cargo paint for supported freighters. For `A332` the registration
still identifies the factory freighter variant. Example previews are
`--demo --b737-max-9-turkish-airlines` and `--demo --a330-200f-turkish-cargo`.
[FAA operator designators](https://www.faa.gov/documentLibrary/media/Order/JO_7340.2P_CHG_1_dtd_11_27_25_Final.pdf#page=242)

## Prompt for a new chat

Attach the reference image or include its available file path with this prompt.

> Read README.md and LIVERIES.md. Add a [airline] livery for the existing [exact airframe ID] using the attached reference. Use livery ID [lowercase-id]. Keep it generic, omitting registration codes, fleet codes, and individual aircraft names. Include the reference's airline artwork and flags. Inspect the current material slots and UV layout, add the runtime paint files and catalog entry, retain reproducible authoring code and source notes, and verify both sides and the top in the app's Aircraft and Liveries preview. Check which local AssetSources inputs are available before using the model converters.
