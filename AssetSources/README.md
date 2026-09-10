# Aircraft assets

Assets are separated by origin so open-source models can be compared with the AI-generated pilot.

| Folder | Contents |
| --- | --- |
| [AI/](AI/README.md) | Existing AI source models, reference images, artwork, liveries, previews, manifests and runtime packages |
| [OpenSource/A320/](OpenSource/A320/README.md) | Drop-off folder for the first open-source A320 model |

For the next model, put the original download in **`AssetSources/OpenSource/A320/`**. Prefer a self-contained GLB named `model.glb`; an existing filename is fine. Keep any companion textures, source information and supplied license/credits beside it. A glTF folder or other available source format can be inspected before conversion too.

The current app still displays the AI A320. Dropping a new file here does not import or display it automatically. Once the new model is present, inspect its geometry, transforms, materials and dimensions, convert it for iOS, then add an explicit AI/open-source comparison selection.

Only `AI/Runtime/*.usdz` is currently added to the app's resource build phase through `project.yml`. Source GLBs, documentation and reference images are not bundled. Keep future open-source runtime files separate from AI outputs and use distinct resource names when adding them to the build.

See [NEW_CHAT_HANDOFF.md](NEW_CHAT_HANDOFF.md) to continue the comparison in another chat.
