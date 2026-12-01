# 3D employee ("موظف الـ3D") — plan

Status (2026-11-29): phases 0 and 1 are built on the server. Phases 2–5 need app builds.

Built:
- `/opt/stagiaire-agents/anatomy3d/`: Blender 4.5.17 LTS, `library/z-anatomy/` (Startup.blend, TA2.csv, INDEX.json: 197 bones, 2692 other objects), `pipeline/`, `packs/`, `viewer_src/` + `viewer/index.html`, `worker.py`, `out/<job>/`.
- Worker `worker.py`: jobs `draft` (bone from INDEX, LLM names, fallback to Z-Anatomy/TA2 names), `revise` (owner note), `build` (saved pack). Unit file `stagiaire-anatomy3d.service` sits in the same folder and must be installed by hand.
- Routes `/opt/stagiaire-agents/services/anatomy3d.js`, mounted in `server.js` after the formatter.
- Office: character "موظف الـ3D" at [34,-27], floor dashboard, window from `/var/www/stagiaire.site/agents/anatomy3d-office.js`, preview with `/agents/anatomy-viewer.html`.
- A server build of `humerus-left` is byte-identical to the local v3 GLB.

Goal: the owner picks a PDF that already has 3D boxes, asks the employee for a model ("humerus", "left femur"), previews it, then says "put it in box 2". The employee builds the GLB and its parts from the Z-Anatomy library on the Stagiaire server, uploads it, and links it to the box. Each box enables only the viewer tools the owner turns on.

Hard rule kept: additive only. Old app versions and students' downloaded files must keep working.

## 1. What exists today

- Server `ns1.stagiaire.site`: 2 CPU, 7.7 GB RAM, 15 GB free disk (86 % used). No Blender installed. Python 3.12, Node 22.
- Office page: `/var/www/stagiaire.site/agents/review-team-3d-a7x9k2m4p8q1w5z.html` (3D office, one character and one window per employee, e.g. `#dl` for the PDF downloader, `#fmt` for the formatter).
- Employee services: `/opt/stagiaire-agents/services/*.js`, mounted in `server.js` under `/api/agents/<name>/*` behind `requireOwner`. The platform service may write only in `/opt/stagiaire-agents/jobs` (ProtectSystem=strict).
- Runner: `stagiaire-agents-runner` (`tools/runner.py`) runs LLM batch jobs by `kind`.
- Local pipeline in the app repo: `tools/anatomy_pipeline/export_pack.py` + `surface_detail.py` + `landmarks/<slug>.json` (pack). Viewer source `tools/anatomy_viewer_src/`, built into `assets/anatomy_viewer/index.html` (bundled in the app).
- Supabase: `anatomy_models` (one row per slug, `version` + `glb_path` updated in place), `pdf_3d_widgets` (box: `pdf_id`, `page_number`, `x/y/w/h`, `model_id`, `config` jsonb, `sort_order`, `is_active`). Bucket `anatomy-models` (public).

## 2. Server setup (phase 0)

Folder `/opt/stagiaire-agents/anatomy3d/`:

- `blender/` — Blender 4.5 LTS Linux portable (~1 GB unpacked). Always run `--background --factory-startup --disable-autoexec`.
- `library/z-anatomy/Startup.blend` (307 MB, CC BY-SA 4.0) + `LICENSE.txt` + `INDEX.json`.
- `INDEX.json` is built once by a Blender script: every object with its name, collection path, parent, vertex count, bounding box, and side (.l / .r). Label objects and the "2: Muscular insertions" patches are indexed with their parent bone. The employee searches this file, never the .blend.
- `pipeline/` — copy of `export_pack.py`, `surface_detail.py`, plus new `export_layer.py` (section 5).
- `packs/<slug>.json` — the pack files (same format as `landmarks/humerus-left.json`).
- `out/<slug>/v<n>/` — build output: `model.glb`, `meta.json`, `report.txt`, `layers/*.glb`. Keep the last 2 versions per slug; older ones are deleted on the server only (the bucket keeps every published version).

Disk budget: about 1.5 GB plus builds. That fits in the 15 GB free.

Worker: a new systemd service `stagiaire-anatomy3d` (Python). It takes one job at a time from `jobs/anatomy3d/queue/`, with `Nice=10`, `CPUQuota=150%` and `MemoryMax=4G`, so the platform and the review runner stay responsive. A separate service is better than a new `kind` in `runner.py`: a Blender build takes minutes of CPU and must not hold up the LLM batches. The worker reads the Supabase service key from its own env file, never from the job file.

## 3. Owner flow in the office

New character "موظف الـ3D" 🦴 with its own window `#a3d`. Routes in `services/anatomy3d.js` at `/api/agents/anatomy3d/*` (owner only).

1. Pick the PDF. Same college → stage → subject → station tree as the PDF downloader, but only PDFs that have rows in `pdf_3d_widgets`. The window renders the pages with pdf.js and draws the boxes with their numbers (box 1, 2, 3, 4 = `sort_order` + 1) and what each box holds now.
2. Ask for a model. Free text, e.g. "left femur". The employee searches `INDEX.json` and shows the candidates (object name, side, number of labels, number of attachment patches). The owner confirms one.
3. Build. The employee (LLM, `default` model) writes the pack draft:
   - landmarks from the Z-Anatomy label objects of that bone,
   - English names, Latin names and short definitions (English only in the viewer),
   - region type per landmark (geo / cartilage / border / band),
   - muscle attachments found in the library.
   The LLM writes JSON only. A validator script rejects unknown object names, bad region types and missing fields. Then Blender builds the GLB (subdivision, baked shading, regions, attachments), and `gltf-transform` compresses it.
4. Report. Size, triangles, landmarks found or missing, muscles with no patch in Z-Anatomy (e.g. latissimus dorsi on the humerus), and the build time.
5. Preview. The window embeds the same viewer (`index.html`, copied to the server on each app viewer release) with the draft GLB. The owner tries every tool here before anything goes to Supabase.
6. Corrections. The owner can write notes ("rename X", "remove landmark Y", "bigger region for Z"). The employee edits the pack and rebuilds. Each rebuild is a new draft; nothing is published yet.
7. Put in a box. The owner chooses "box 2" and the tools for it (section 4), then presses approve. Only then does the service:
   - upload `model.glb` to `anatomy-models/<slug>/v<n>/model.glb` (and the layer files),
   - insert the `anatomy_models` row, or raise its `version` and `glb_path`,
   - update that `pdf_3d_widgets` row: `model_id` and `config`.
   The previous box values are saved in `jobs/anatomy3d/history/<box-id>.jsonl`, so "undo" puts them back.
8. Change later. The same window can move a model to another box, swap a box to another model, or change only its tools. No rebuild is needed for these.

Old versions in the bucket are never deleted, so a student who has v3 on the device keeps it until the app downloads the new version.

## 4. Per-box tools (`pdf_3d_widgets.config.tools`)

```json
{
  "tools": {
    "labels": true,
    "regions": true,
    "attachments": true,
    "cut": true,
    "xray": true,
    "quiz": false,
    "layers": ["muscles", "arteries"],
    "muscle_ends": true,
    "motion": ["abduction", "adduction"]
  }
}
```

- Missing `tools` means today's behaviour (every tool the model supports). This keeps the boxes that exist now unchanged.
- The app shows a tool only when the box enables it **and** the model has the data for it (`meta.layers`, `meta.attachments`, `meta.motion`).
- Old app versions do not read `tools`. They keep showing their current tools and ignore new data. That is safe.

## 5. New viewer tools

New viewer tools need a new app build, because the viewer is bundled in the app (offline use). Each step raises `VIEWER_VERSION`.

### 5.1 Layers (muscles, fascia, veins, arteries, nerves, ligaments)

- Source: Z-Anatomy system collections (muscular, cardiovascular, nervous, joints). The employee selects the objects near the bone: inside the bone's bounding box grown by a margin, plus every muscle that has an attachment patch on the bone.
- Each layer is a **separate file** `layers/<layer>.glb`, decimated and compressed, about 3 MB at most. The main `model.glb` stays the same format, so old viewers never see layer meshes.
- `meta.layers`: `[{id, file, size, objects:[{id, name, kind}]}]`.
- A layer downloads on first use, the same way as the main model (download button, kept on the device).
- In the viewer: a layer switch, opacity, and tap on an object to see its name and info.

### 5.2 Muscle ends (origin / insertion with + and −)

- Tap a muscle (from the muscles layer or the label list). The muscle is highlighted and the others fade.
- Two small buttons sit at the two ends of the muscle, projected on screen every frame like labels:
  - "+" at the proximal end shows the origin patch (blue) and its label; "−" hides it.
  - "+" at the distal end shows the insertion patch (red) and its label; "−" hides it.
  - Colours: origin blue, insertion red (lecture figures).
- End points come from the centroids of the `.o` and `.e` patches in Z-Anatomy. They are computed at build time and stored in `meta.layers[].objects[].ends`.
- Problem: an origin often lies on another bone (deltoid origin on the clavicle and scapula). The plan adds a "neighbour bones" layer (ghost, transparent) so the origin patch is not floating in the air.

### 5.3 Motion (abduction, adduction, flexion, rotation…) — experimental

- Z-Anatomy has no rig and no animation. Motion must be built.
- Plan: per joint, a pivot and axes (e.g. the shoulder: centre of the humeral head). The bone rotates about the axis inside the normal range of movement. The muscles of the layer are skinned to two bones, with weights from their position between origin and insertion, so they stretch with the bone.
- The result is for teaching only, not exact biomechanics. Build it last, for one joint first (shoulder), and judge it in the preview before any box uses it.

## 6. Phases

| Phase | Work | Needs a new app build |
|---|---|---|
| 0 | Blender + Z-Anatomy on the server, `INDEX.json`, worker service | no |
| 1 | Office window: PDF/boxes view, request, build, report, preview, approve, put in a box, undo | no (current tools only) |
| 2 | `config.tools` read by the app and viewer | yes |
| 3 | Layers (muscles first, then vessels, nerves, fascia) | yes |
| 4 | Muscle ends + / − | yes |
| 5 | Motion, shoulder first | yes |

Phase 1 already works with the current app: a new bone (e.g. femur) uses only the tools the app has today.

## 7. Safety

- Nothing is written to Supabase before the owner presses approve. The LLM never writes to Supabase and never touches geometry.
- The service key stays on the server (worker env file, platform env).
- Every publish is a new version path; the old files stay in the bucket.
- Licence: CC BY-SA 4.0 attribution is copied into every model's `attribution` and `meta`. The employee refuses the Z-Anatomy parts that are NC-licensed (inner ear, kidney).
- Arabic text in packs is not shown in the 3D viewer (English-only labels).

## 8. Open points

- Done: humerus v3 published through the employee (2026-11-29).
- The first new bone to build as a test (femur is the candidate).
- Which layers matter first for the lectures.

## 9. Round 2 (owner requests, 2026-11-29)

### 9.1 What the owner asked

1. One model with several bones (e.g. shoulder girdle: clavicle + scapula + humerus).
2. Layers: muscles, arteries, veins, nerves, ligaments, chosen by the owner per model.
3. Steps that add things one after another (bone → muscle → artery), next to the view steps that exist now. Steps are a box tool (on/off).
4. Inline 3D: the 2D figure under the box is covered by the page colour while 3D is on, and only the model shows on top.
5. Labels stay inside the box and do not shrink the model. When the page is zoomed, the model and the labels grow with the box, smoothly, also when the box is bigger than the screen.
6. Lecture sync: the lecturer's 3D moves (rotation, zoom, steps, layers, selection) replay for students like the pointer and scroll sync.
7. Drawing on the 3D model: a stroke on the model paints the bone surface itself (smooth, follows the shape). A stroke outside the model stays on the PDF drawing layer.
8. Floating stays: the owner can still drag the model out of its box (2026-11-29: keep it).
9. A list of more tools that the employee can switch on per box.

### 9.2 Facts found

- Z-Anatomy already holds the layers in the same `Startup.blend`: 789 muscle meshes, 714 vessels (654 are curves), 709 nerves (249 curves), 480 joint/ligament meshes. Every muscle part has `.l` / `.r` objects (e.g. `Clavicular part of deltoid muscle.l`). Curves must be turned into tube meshes in Blender (bevel → mesh) before export.
- Z-Anatomy add-ons (`github.com/Z-Anatomy/blender-addons`, GPL-3.0): Z-Label, Z-Cross (cutting planes), Z-Def (definitions from text files), Z-Translate, Z-Wiki. These are Blender UI tools. They give no new anatomy data. Z-Def's text files may hold definitions we can reuse.
- Other open data: Open3DModel (Dutch anatomy departments, CC BY-SA, built on Z-Anatomy, upper-limb models with muscles); BodyParts3D (current licence CC BY 4.0, Z-Anatomy's origin); NIH 3D Print Exchange (some Visible Human models CC BY, check each one). Z-Anatomy stays the main source; others only to fill gaps.
- Viewer today: it already handles several meshes in one GLB (`S.meshes`, `config.visible_parts`, tap a part → its name). Labels shown in columns enlarge the camera margin from 1.1 to 1.35 (`main.js:275`), so labels shrink the model now. A box bigger than the screen is cut to the visible part (`_limitInline` in `anatomy_overlay_layer.dart`), so the model jumps when zooming.
- Old apps parse `pdf_lecture_recordings.pointer_events` with `PdfPointerEvent.fromJson`, which turns an unknown `type` into a `dot`. 3D events must therefore never go into `pointer_events`.

### 9.3 Design

Multi-bone and layers (server only):
- A pack gets `parts: [{source_object, part_id, label_parent, ...}]` instead of one `source_object` (old packs still work). Each bone is its own mesh in `model.glb`, with its own regions and attachments.
- Layers (muscles, arteries, veins, nerves, ligaments) are parts of the same `model.glb` (changed during the build: one file, one download). Each layer part has `kind` and `layer` in `meta.parts`, and `meta.layers` groups them. The owner picks the objects in the office (search + "muscles attached to these bones" + "near these bones"). Old apps never see these models: they skip `meta.format` 2 (`fetchWidgets`).
- The office window gets: multi-select of bones, a layer picker, and a steps editor.

Steps:
- `config.steps[]` keeps `view`, `title`, `labels`, `attachments` and adds `parts` (bones shown), `layers` (`{"muscles": ["Deltoid..."]}`) and `highlight`. Old viewers ignore the new keys and still show the view steps.

Viewer + app (needs an APK):
- Inline: an opaque page-colour cover under the WebView, the size of the box, while 3D is on (the "بدون خلفية" toggle then applies only to floating).
- The WebView keeps the full box size logic: when the box is bigger than the screen, the viewer gets the full box size and the visible window, and uses `camera.setViewOffset`. The model does not jump, and labels keep their place.
- Labels: font size from the box size, not the screen. The camera margin no longer grows for labels. Labels are placed in the free space of the box and hidden when they do not fit.
- Layers: download on first use (like the model), opacity slider per layer, tap → name.

3D drawing:
- A paint layer = a copy of each bone mesh with an RGBA vertex colour (same idea as the region patches), so a stroke colours the surface smoothly with a soft brush. Eraser and colour from the PDF pen.
- Strokes are stored as `{part, points (model space), radius, colour}`. When the pen touches the model, the stroke goes to the 3D layer. Elsewhere it goes to the PDF layer as now.

Lecture sync:
- New table `pdf_3d_lecture_tracks` (`recording_id`, `widget_id`, `events` jsonb). Nothing is added to `pdf_lecture_recordings`.
- Events with the recording time: open/close 3D, camera pose (throttled, about 10/s), step, layer on/off, selection, paint strokes. The viewer already emits `camera` / `event` messages when `recording` is on.
- Playback: the app applies the events at the audio time, the same way as the pointer track. A student who touches the model leaves sync until they press "follow lecturer".

### 9.4 Tools the employee can switch on per box

Existing: labels, coloured bone parts, origin/insertion, cut, x-ray, quiz.
Proposed (each one off by default, small, in the 3D toolbar only when on):
- Steps (guided build-up).
- Layers with opacity.
- 3D pen (paint on the model) + eraser.
- Isolate / hide a part (tap → "show only this" / "hide").
- Explode (bones of a multi-bone model move apart, slider).
- Neighbour bones as ghosts (context, e.g. scapula around the humeral head).
- Body map: small body outline that shows where the model sits.
- Anatomical planes cut (sagittal / coronal / transverse) instead of the free cut.
- Measure (distance in mm between two taps; Z-Anatomy is in real scale).
- Auto-rotate (turntable) for presentation.
- Snapshot to notes (current 3D view saved as an image on the page).
- Motion (section 5.3, last).

### 9.5 Order

| Step | Work | APK |
|---|---|---|
| A | Server: multi-bone packs, layer files, office pickers, steps editor; preview in the office viewer | no |
| B | Viewer + app: page-colour cover, full-box rendering, labels in the box, layers, new steps, `config.tools` | yes (1) |
| C | 3D pen + lecture 3D track (record and play) | yes (2) |
| D | Extra tools from 9.4, motion | yes |

### 9.6 Status (2026-11-30)

- A (server): done and tested (`t-girdle`: clavicle + scapula + humerus, deltoid, axillary artery/vein/nerve).
- B, C, D (viewer v4 + app): in the source, not in an APK yet.
  - Viewer `VIEWER_VERSION = 4` (`tools/anatomy_viewer_src`): commands `viewport`, `layers`, `parts`, `pen`, `paint`, `paintErase`, `paintClear`, `isolate`, `hide`, `showAll`, `ghost`, `explode`, `autorotate`, `measure`; events `mask`, `paint`, `paintErase`, `measure`; `state` adds `layers`, `selPart`, `hidden`, `ghost`, `explode`, `autoRotate`, `measure`, `parts`; `snapshot` adds `vp`.
  - Camera margin fixed at 1.1. Labels use the whole box (`viewport`), font from the box size, columns only when there is room beside the model.
  - 3D pen: paint skins with RGBA vertex colours; coarse meshes are split to about 0.8 mm. Strokes stay on the mesh they start on. The hit mask lets touches outside the model reach the PDF pen.
  - App: page-colour cover always under inline 3D; `config.tools` hides tools; layers row; extra tools in a "⋯" menu (`isolate`, `ghost`, `explode`, `autorotate`, `measure` are off unless the owner switches them on); pen strokes saved per device (`anatomy_paint_v1.json`).
  - Lecture 3D track: recorded with the lecture and saved to `pdf_3d_lecture_tracks` plus `lecture_<id>_3d.json`. Played with the audio. The table comes from `sql/2026-11-30_pdf_3d_lecture_tracks.sql` (applied 2026-11-30; the REST endpoint answers 200). If the table is missing, saving the track fails quietly and the lecture itself is saved as before.
- Office (2026-11-30, done on the server with `tools/anatomy_pipeline/office_patch_v4.py`): preview uses `agents/anatomy-viewer.html?v=4` (same bytes as `assets/anatomy_viewer/index.html`, old copy `.bak-v3`); `layers`/`pen` (on by default) and `isolate`/`ghost`/`explode`/`measure`/`autorotate` (off by default) are listed as "new"; each checkbox uses `TOOL_DEFAULT`; office script tag `?v=5` (backups `.bak-v4`).
- Viewer v5 + app (2026-12-01, owner feedback after the first device test; in the source, not in an APK yet):
  - No floating window and no fullscreen: the model opens only inside its box (`Anatomy3DSession.floatingAllowed = false`; old lecture tracks with `floating` replay inline). The window buttons are hidden.
  - 3D pen: the whole open box belongs to the viewer (the hit mask that let the PDF pen draw around the model is removed), so nothing is written on the PDF under the box. A gesture paints only where it touches the model, also when it starts on the empty part of the box; leaving the model or moving onto another part starts a new stroke, so writing is not cut.
  - The paint follows the finger: every touch sample (`getCoalescedEvents`), queued points kept across slow frames, a triangle grid per mesh for picking (`src/pick.js`, instead of testing every triangle), and only the changed part of the colour buffer is uploaded.
  - Strokes carry `d` (ms of each point). The lecture track dates a stroke at its start, and the replay writes it at the speed it was drawn (`paintGrow` command). Strokes without `d` still show whole.
  - Phone: the "3D" badge is at least 26 px on screen with a 44 px touch area. The "⋯" menu lists every extra tool the owner switched on; one that cannot work yet is greyed with the reason (for example "اضغط على جزء أولاً").
- Still to do: copy the v4 sources to `/opt/stagiaire-agents/anatomy3d/viewer_src`, check the office tool list in a browser, body map, snapshot to notes, motion, muscle ends, anatomical planes.

