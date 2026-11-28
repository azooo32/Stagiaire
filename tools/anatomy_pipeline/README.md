# Anatomy model pipeline

Runs on the development machine only; nothing here ships in the app.

## 1. Export a pack from Z-Anatomy

Source: `Startup.blend` inside `Z-Anatomy.zip` from
https://github.com/Z-Anatomy/Models-of-human-anatomy (branch `master`).
Always run Blender with `--disable-autoexec`: the .blend embeds Python scripts.

```
blender -b --disable-autoexec --factory-startup Startup.blend \
  -P tools/anatomy_pipeline/export_pack.py -- \
  --pack tools/anatomy_pipeline/landmarks/humerus-left.json \
  --out build/humerus-left
```

Output: `model_raw.glb`, `meta.json`, `export_report.txt` (landmark snap distances;
anything above ~1 mm means the label line or the mirror is wrong).

The pack file lists the source object, the label names (Z-Anatomy label lines
`<label>.j`), the Arabic/English/Latin names and the short definitions.

Muscle attachments: the optional `attachments` block exports the patches of
Z-Anatomy's `2: Muscular insertions` collection that are parented to the bone
(`<muscle>.o<side>` = origin, `<muscle>.e<side>` = insertion). Each patch becomes its
own GLB node named after its id (e.g. `deltoid_i`) and an entry in
`meta.attachments` (kind, label point, English/Latin name, short note). The viewer
colours origins blue and insertions red (override per box with
`config.attachment_colors`) and shows them with `config.layers.attachments` or the
toolbar button. Labels and quiz items can mix landmark ids and attachment ids.

## 2. Compress

```
npx --prefix tools/anatomy_viewer_src gltf-transform meshopt build/humerus-left/model_raw.glb build/humerus-left/model.glb --level medium
```

## 3. Publish

- Copy `model.glb` and `meta.json` to `out/<slug>/v<version>/`.
- Either bundle it in the app (`assets/anatomy_models/<slug>/v<version>.glb`, add the
  folder to `pubspec.yaml`) or upload it to the `anatomy-models` bucket at
  `<slug>/v<version>/model.glb`. The app tries the bundled asset first, then the
  disk cache, then Storage.
- Insert/update the `anatomy_models` row (`meta` = meta.json). A changed model always
  gets a new `version` so cached copies never go stale.

## Viewer

`tools/anatomy_viewer_src`: `npm install` then `npm run build` writes
`assets/anatomy_viewer/index.html` (single file, three.js inlined).
