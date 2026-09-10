# Open-source A320 model drop-off

Put the new model in this folder. Preferred filename and format:

```text
AssetSources/OpenSource/A320/model.glb
```

A self-contained GLB is convenient because it can include geometry, UVs, materials and textures. You can keep the downloaded filename instead. If the download is a glTF folder or supplies separate texture files, keep the files together with their relative paths. Keep the original download unchanged; conversion can create a separate runtime copy later.

Also retain any provided license/credits and source information (model page URL, author, exact aircraft/engine/wingtip variant) alongside the model, so another chat can identify it without this conversation.

No model has been added here yet. This source folder is not bundled in the app. The next step after download is inspection and iOS conversion, followed by a selectable comparison against the preserved AI A320. Do not run `prepare_a320.py` or `paint_a320.py` on this file: those scripts target the AI model and write AI outputs.

The existing AI baseline is under [../../AI/](../../AI/README.md). Read [the comparison handoff](../../NEW_CHAT_HANDOFF.md) before integrating the new model. Use a separate folder under `OpenSource/` for another aircraft type.
