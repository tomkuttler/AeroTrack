# Lufthansa City artwork inputs

`crane.png` and `wordmark.png` reuse the project's existing A319 alpha masks,
originally rasterized by `Scripts/render_livery_artwork.swift` from the
[Lufthansa artwork on Wikimedia Commons](https://commons.wikimedia.org/wiki/File:Lufthansa_Logo_(Crane).svg).
The original project's artwork provenance and rights apply; airline trademarks
remain the property of their owners.

`alliance.png` is the small Star Alliance badge extracted from the supplied
`AssetSources/OpenSource/A321/A321_lufthansa.glb` nose atlas by the existing
`alliance_mark()` function in `paint_a321neo_lufthansa.py`. That source is the
Airbus A321 Lufthansa by Omni Studio 3D, already credited in the app. The mask
is stored here so rebuilding these liveries does not require the ignored GLB.

The City title and smaller labels are rasterized by the painter from macOS
Arial Bold / Helvetica Neue. Navy and blue colors and placement were authored
against the user's three supplied reference profiles. No reference image is
included in the app bundle. The app's About screen records these paint sources.
