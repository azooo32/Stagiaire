# خطة: مربعات 3D تفاعلية داخل نظام الـPDF

> الحالة: مسودة 1، بتاريخ 2026-11-28.
> أول نموذج: العضد (Humerus). ملف الاختبار: [humerus_test/humerus_test.pdf](humerus_test/humerus_test.pdf).
> مستطيلات المربعات في الملف: [humerus_test/widgets.json](humerus_test/widgets.json).

---

## 0. الخلاصة

- الأستاذ يضع **مربعاً** فوق أي منطقة في صفحة PDF، وغالباً تكون صورة موجودة أصلاً في الملف. للمربع وضعان: **2D** و **3D**.
- **وضع 2D هو الـPDF نفسه.** لا نرسم فوق الصفحة شيئاً غير شارة صغيرة "3D". النتيجة:
  - الطباعة لا تتأثر.
  - النسخ القديمة من التطبيق تعرض الملف كما هو.
  - لا نحتاج صورة إضافية.
- **وضع 3D** يعرض نموذجاً حقيقياً يمكن تدويره وتكبيره. عليه تسميات عربية وإنجليزية ولاتينية، وأدوات قص، وعزل، وشفافية، وكتابة على سطح النموذج، ووضع اختبار.
- **مصدر النماذج:** بيانات Z-Anatomy، وأصلها BodyParts3D. Z-Anatomy ليست مكتبة برمجية. نأخذ منها الـmeshes فقط، ونبني أدواتها من جديد داخل عارضنا.
- **العارض:** three.js داخل WebView **واحد مشترك** لكل الشاشة، عبر `flutter_inappwebview`. يُعرض في طبقة فوق الشاشة **خارج** `InteractiveViewer`، ولا يوضع داخل الصفحات.
- **البيانات:** جدولان جديدان هما `anatomy_models` و `pdf_3d_widgets`، وعمودان جديدان هما `widget_events` و `widget_states`. لا نعدّل `slides`.

---

## 1. التجربة المستهدفة

### الطالب
1. يفتح الـPDF، فيرى الصورة كما هي، وفي زاويتها شارة صغيرة **3D** يمكن الضغط عليها.
2. يضغط على الشارة، فتتحول الصورة إلى نموذج 3D بانتقال تدريجي مدته حوالي 150ms، دون شاشة سوداء.
   - على الجوال، إذا كان عرض المربع على الشاشة أقل من 220px، يفتح النموذج مباشرة في **نافذة عائمة**.
3. يتعامل مع النموذج بالإيماءات:
   - إصبع واحد: تدوير.
   - إصبعان: تكبير وتحريك.
   - ضغطة: تحديد جزء أو معلم، فيظهر اسمه بثلاث لغات مع تعريف قصير.
   - ضغطتان: تقريب الكاميرا إلى النقطة.
4. أزرار سريعة:
   - **عائم**: النموذج يبقى معه أثناء التنقل بين الصفحات.
   - **ملء الشاشة**: فيه كل الأدوات.
   - **إعادة الوضع**.
5. يكتب ملاحظة على سطح العظم بالقلم أو الإصبع، فتدور الكتابة مع النموذج وتُحفظ له.
6. **وضع الاختبار:** تختفي التسميات ويظهر سؤال مثل "أين الحدبة الكبرى؟". يضغط الطالب على المكان، فيرى الجواب صح أو خطأ ودرجته.
7. أثناء تشغيل محاضرة مسجلة، يتحرك النموذج كما حرّكه الأستاذ، متزامناً مع الصوت. إذا لمس الطالب النموذج، يتوقف التزامن 5 ثوانٍ، بنفس منطق `_autoRecenterTimer` الموجود.

### الأستاذ (admin / owner / manager)
1. ضغطة مطوّلة على الصفحة تفتح قائمة: **تسجيل محاضرة هنا** أو **إضافة مربع 3D هنا**. اليوم الضغطة المطوّلة تبدأ التسجيل مباشرة.
2. يسحب مستطيلاً فوق الصورة ويضبط حوافه.
3. يختار نموذجاً من المكتبة، مثل `humerus-left`.
4. في المحرر يحدد:
   - الأجزاء الظاهرة.
   - منظر البداية.
   - التسميات التي تظهر.
   - **خطوات** الشرح.
   - القص الافتراضي.
   - أسئلة الاختبار.
5. يحفظ، فيظهر المربع فوراً لكل الطلاب.
6. ضغطة مطوّلة على مربع موجود تفتح: تعديل، أو نقل وتغيير الحجم، أو حذف.

---

## 2. القرارات المعمارية

| القرار | الاختيار | السبب |
|---|---|---|
| محرك العرض | three.js (نسخة مثبتة، مثلاً r170) داخل WebView | الوحيد الذي يعطي قصاً حقيقياً (clipping planes)، وتحديداً بالضغط (raycast)، وتسميات HTML تدعم العربية تلقائياً، وكتابة على السطح، وعزلاً وشفافية. `model_viewer_plus` لا يدعم القص ولا التحكم بكل جزء. `flutter_scene` و Filament غير ناضجين لهذا الاستخدام. |
| حزمة WebView | `flutter_inappwebview` ^6 | تدعم `InAppWebViewKeepAlive`، وتحميل الموارد بـ custom scheme أو `WebViewAssetLoader`، وخلفية شفافة، و`takeScreenshot()`. |
| عدد الـWebViews | **واحد فقط** لكل شاشة PDF | كل WebView يأخذ ذاكرة وسياق WebGL مستقلاً، والصفحات المركّبة حوالي 11 صفحة. |
| مكان العارض | طبقة فوق الشاشة في الـ`Stack` الخارجي لـ `PdfWorkspaceScreen` | الـplatform view داخل `InteractiveViewer` مع `FittedBox` وتكبير 12x يسبب تقطعاً ومشاكل في التحويلات. |
| وضع 2D | محتوى الـPDF نفسه، و`image_url` اختياري | توافق مع النسخ القديمة والطباعة، ولا رفع إضافي. |
| صيغة النموذج | GLB مضغوط بـ meshopt عبر `gltf-transform` | فك ضغط أسرع من Draco، وأداة الفك أصغر. |
| إحداثيات المربع | نقاط PDF، الأصل أعلى-يسار | نفس إحداثيات `_pageCanvasKeys`، ونفس `position_x/y` في التسجيلات. انتبه: الأصوات تستخدم أصل PDF الأصلي (أسفل-يسار). |
| أحداث المحاضرة | عمود جديد `widget_events` | `PdfPointerEvent.fromJson` يحوّل أي نوع غير معروف إلى `dot` ([slide_workspace_models.dart:488](../../lib/features/slide_workspace/domain/entities/slide_workspace_models.dart#L488)). لو وضعناها في `pointer_events` ستعرض النسخ القديمة نقاط ليزر عشوائية. |
| بيانات الطالب | عمود جديد `widget_states` | يمنع تعارض الكتابة (read-modify-write) مع `annotations` الذي يُحفظ لكل صفحة. |

---

## 3. مصدر النماذج والترخيص

**ما نأخذه من Z-Anatomy:**
- meshes العظام والعضلات والأعصاب والأوعية من ملف `.blend` أو من FBX ([LluisV/Z-Anatomy](https://github.com/LluisV/Z-Anatomy)، و [Models-of-human-anatomy](https://github.com/Z-Anatomy/Models-of-human-anatomy)).
- أسماء الأجزاء، وملف `TA2.csv` للمصطلحات.
- مواقع التسميات من كائنات `Z-Label` إن وُجدت.

**ما نبنيه بأنفسنا (لا يوجد كمكتبة):**
- القص (بديل `Z-Cross`).
- التسميات وخطوطها (بديل `Z-Label`).
- الترجمة العربية (لا يوجد عربي في `Z-Translate`).
- العزل، والإخفاء، والجانبين (بديل `Z-Mirror`).

**قائمة الترخيص (إلزامية قبل النشر):**
- [ ] كل المحتوى CC BY-SA 4.0، وBodyParts3D تحت CC BY-SA 2.1 JP، والتعريفات من Wikipedia تحت CC BY-SA 3.0.
- [ ] **ممنوع** استخدام أجزاء الأذن الداخلية (Dundee، CC-BY-NC-SA) والكلية (Lissie Cowley، CC-BY-NC)، لأن التطبيق فيه اشتراكات مدفوعة.
- [ ] **لا تشفير ولا DRM على ملفات GLB.** البند 2.a.5.C من CC BY-SA 4.0 يمنع ذلك. الملفات تبقى في bucket عام للقراءة.
- [ ] أي نموذج نعدّله (تقليل مضلعات، تقسيم مناطق) يُنشر تحت CC BY-SA 4.0.
- [ ] صفحة "المصادر والتراخيص" داخل التطبيق، مع سطر نسب داخل كل نموذج في `anatomy_models.attribution`.
- [ ] صور الـPDF لها تراخيصها الخاصة، وهي مذكورة في الصفحة 3 من ملف الاختبار.

---

## 4. خط إنتاج النماذج (Pipeline)

يُنفَّذ على جهاز التطوير، ولا يدخل في التطبيق.

1. **المصدر:** ملف Z-Anatomy `.blend`، أو FBX للعظم المطلوب.
2. **التصدير:** نشغّل Blender بدون واجهة:
   `blender -b Z-Anatomy.blend -P tools/anatomy_pipeline/export_pack.py -- --pack humerus-left`
   - السكربت يأخذ قائمة كائنات من ملف تعريف الحزمة، ويطبق الـmodifiers.
   - يقلل المضلعات حتى الميزانية (Decimate).
   - يوحّد الإحداثيات: متر، ومحور Y للأعلى، والأصل في مركز الحزمة، والسطح الأمامي (anterior) باتجاه +Z.
   - يصدّر GLB مع **الحفاظ على أسماء الـmeshes**، لأنها معرّفات الأجزاء.
3. **المعالم (landmarks):** ملف `tools/anatomy_pipeline/landmarks/humerus-left.json`.
   - المعالم ليست meshes منفصلة. الحدبة الكبرى جزء من mesh العضد نفسه.
   - كل معلم يُعرَّف بنقطة على السطح، واتجاه (normal)، ونصف قطر للإصابة، وأسماء بثلاث لغات.
   - المصدر: مواقع `Z-Label` إن وُجدت، وإلا نضعها يدوياً مرة واحدة في Blender بسكربت مساعد.
4. **(لاحقاً) مناطق ملوّنة:** نرسم مناطق المعالم في Blender كـvertex attribute باسم `_REGION`. الـshader يضيء المنطقة كاملة عند التحديد، بدل نقطة فقط.
5. **الضغط:**
   `gltf-transform optimize in.glb out.glb --compress meshopt --texture-compress webp`
6. **ملف الوصف `meta`:** الأجزاء، والمعالم، والمحاور التشريحية، والمناظر الجاهزة. يُكتب في `anatomy_models.meta`.
7. **الرفع:** المسار `anatomy-models/<slug>/v<version>/model.glb`.
   - المسارات ثابتة لا تتغير (immutable)، و`Cache-Control` لمدة سنة.
   - أي تعديل يعني رفع `version` جديد، فلا يحتاج أحد لإبطال الكاش.

**الميزانية لكل نموذج:** ملف GLB لا يتجاوز 3 MB، والأفضل 1–2 MB. عدد المثلثات لا يتجاوز 150 ألفاً. مادة (material) واحدة لكل جهاز.

---

## 5. قاعدة البيانات والتخزين

مسودة migration بنفس أنماط [20260905_pdf_lecture_recordings.sql](../../supabase/migrations/20260905_pdf_lecture_recordings.sql):

```sql
-- مكتبة النماذج
create table if not exists public.anatomy_models (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,                       -- 'humerus-left'
  title jsonb not null default '{}'::jsonb,        -- {"ar":"عظم العضد الأيسر","en":"Left humerus"}
  version int not null default 1,
  glb_path text not null,                          -- 'anatomy-models/humerus-left/v1/model.glb'
  size_bytes int,
  triangles int,
  meta jsonb not null default '{}'::jsonb,         -- parts, landmarks, axes, views
  poster_path text,
  attribution text not null,
  is_active boolean not null default true,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);

-- المربعات داخل ملفات الـPDF
create table if not exists public.pdf_3d_widgets (
  id uuid primary key default gen_random_uuid(),
  pdf_id uuid not null references public.slides(id) on delete cascade,
  station_id uuid not null references public.slide_stations(id) on delete cascade,
  page_number int not null check (page_number >= 1),
  x double precision not null,                     -- نقاط PDF، الأصل أعلى-يسار
  y double precision not null,
  w double precision not null check (w > 0),
  h double precision not null check (h > 0),
  model_id uuid not null references public.anatomy_models(id),
  image_url text,                                  -- null = صورة الـ2D هي الـPDF نفسه
  default_mode text not null default '2d' check (default_mode in ('2d','3d')),
  title jsonb not null default '{}'::jsonb,
  config jsonb not null default '{}'::jsonb,       -- انظر §5.1
  sort_order int not null default 0,
  created_by uuid references public.users(id) on delete set null,
  created_at timestamptz not null default timezone('utc', now()),
  updated_at timestamptz not null default timezone('utc', now())
);
create index if not exists idx_pdf_3d_widgets_pdf_id on public.pdf_3d_widgets(pdf_id);

-- مزامنة المحاضرة (منفصلة عن pointer_events حتى لا تتأثر النسخ القديمة)
alter table public.pdf_lecture_recordings
  add column if not exists widget_events jsonb not null default '[]'::jsonb;

-- حالة الطالب لكل مربع (ملاحظات، دبابيس، آخر كاميرا، نتائج الاختبار)
alter table public.user_pdf_workspaces
  add column if not exists widget_states jsonb not null default '{}'::jsonb;
```

**صلاحيات RLS:**
- `anatomy_models` و `pdf_3d_widgets`: القراءة `to authenticated using (true)`.
- الكتابة بشرط `exists (select 1 from users where users.id = (select auth.uid()) and lower(trim(role)) in ('admin','owner','manager'))`.
- نستخدم `(select auth.uid())` كما في [20260921_fix_rls_initplan.sql](../../supabase/migrations/20260921_fix_rls_initplan.sql).
- نضيف trigger `set_updated_at` للجدولين.

**التخزين:** bucket باسم `anatomy-models`، القراءة عامة (مطلوب للترخيص أصلاً)، والرفع للمدراء فقط.

### 5.1 شكل `config` (مثال للعضد)

```json
{
  "start_view": "anterior",
  "camera": null,
  "visible_parts": ["humerus_l"],
  "colors": {},
  "xray": false,
  "clip": null,
  "labels": ["head", "greater_tubercle", "lesser_tubercle", "intertubercular_groove", "surgical_neck"],
  "custom_labels": [
    {"id": "c1", "part": "humerus_l", "p": [0.012, 0.141, 0.018],
     "text": {"ar": "هنا يمر العصب الإبطي", "en": "Axillary nerve here"}}
  ],
  "steps": [
    {"title": {"ar": "المنظر الأمامي", "en": "Anterior view"}, "view": "anterior",
     "labels": ["head", "greater_tubercle", "lesser_tubercle"]},
    {"title": {"ar": "المنظر الخلفي", "en": "Posterior view"}, "view": "posterior",
     "labels": ["radial_groove", "olecranon_fossa"]}
  ],
  "quiz": {"enabled": true, "items": ["greater_tubercle", "lesser_tubercle", "deltoid_tuberosity", "capitulum", "trochlea"]}
}
```

- `camera` له قيمة فقط إذا ضبط الأستاذ منظراً حراً. شكله `{"pos":[..],"target":[..],"fov":30}`.
- المناظر الجاهزة (`anterior`, `posterior`, `medial`, `lateral`, `superior`, `inferior`) تُحسب من `meta.axes` للنموذج. هي تختلف بين الأيمن والأيسر.

### 5.2 شكل `meta.landmarks`

```json
{"id": "greater_tubercle", "part": "humerus_l", "p": [0.021, 0.152, 0.004],
 "n": [0.9, 0.2, 0.1], "r": 0.012,
 "name": {"ar": "الحدبة الكبرى", "en": "Greater tubercle", "la": "Tuberculum majus"}}
```

---

## 6. بنية الكود

```
lib/features/anatomy_3d/
  domain/
    anatomy_model.dart           AnatomyModel, Landmark, PartInfo
    pdf_3d_widget.dart           Pdf3DWidget, WidgetConfig, CameraPose, ViewStep
    widget_event.dart            WidgetEvent (مزامنة المحاضرة)
  data/
    anatomy_3d_repository.dart   قراءة/كتابة Supabase
    model_cache_service.dart     تنزيل وكاش على القرص حسب النسخة + prefetch
  viewer/
    viewer_bridge.dart           أوامر وأحداث typed + طابور حتى ready
    viewer_host.dart             الـInAppWebView الوحيد (keepAlive) ودورة حياته
    viewer_capabilities.dart     فحص WebGL2 + مستوى الجودة
  presentation/
    anatomy_3d_session.dart      ChangeNotifier: المربع النشط، الوضع، المستطيل
    pdf_widget_box.dart          طبقة داخل الصفحة: شارة 3D + لقطة
    anatomy_overlay_layer.dart   طبقة فوق الشاشة: inline-live / floating / fullscreen
    floating_window.dart
    viewer_toolbar.dart
    editor/
      widget_editor_screen.dart
      rect_placement_layer.dart
assets/anatomy_viewer/
  index.html                     ملف واحد مبني (JS/CSS مضمّن)
  fonts/cairo-subset.woff2
tools/anatomy_viewer_src/        مصدر JS + esbuild (لا يُشحن)
  src/main.js  controls.js  labels.js  clipping.js  draw.js  quiz.js  replay.js
tools/anatomy_pipeline/
  export_pack.py  compress.sh  landmarks/*.json
```

**قاعدة:** [pdf_workspace_screen.dart](../../lib/features/slide_workspace/presentation/screens/pdf_workspace_screen.dart) طوله 4954 سطراً. لا نضيف له منطقاً، فقط **5 نقاط ربط**:
1. تحميل مربعات الـPDF مع بقية البيانات عند الفتح، مع كاش JSON بجانب `lecture_recordings.json`.
2. طبقة رقم 7 في `_buildPdfPageCanvas`، وهي `PdfWidgetBox` لكل مربع في الصفحة.
3. `Anatomy3DOverlayLayer` داخل الـ`Stack` الخارجي، بعد الـ`LayoutBuilder` الخاص بـ`InteractiveViewer`.
4. قائمة الضغطة المطوّلة للمدير، مكان `_promptStartLectureRecording` المباشر.
5. ربط مسجّل أحداث المربع بالتسجيل والتشغيل.

**مفتاح تشغيل عن بعد** (`anatomy_3d_enabled`): يسمح بإطفاء الميزة دون إصدار جديد.

---

## 7. العارض three.js وبروتوكول الجسر

**التحميل:**
- `index.html` ملف واحد مبني بـ esbuild كـscript عادي، وليس ES module، لتجنب قيود `file://` على الـmodules.
- يُحمَّل مرة واحدة عند فتح شاشة PDF فيها مربعات، ويبقى حياً بـ`InAppWebViewKeepAlive`.
- **ملف GLB** يُقرأ من كاش التطبيق. نقرر الطريقة في المرحلة 0:
  1. الطريقة الأولى: custom scheme، فيطلب الـJS `anat://models/humerus-left/v1.glb`، ويرد Dart بالـbytes عبر `onLoadResourceWithCustomScheme`.
  2. البديل إذا فشلت: `WebViewAssetLoader` مع `InternalStoragePathHandler` على أندرويد، و`allowingReadAccessTo` على iOS.
  3. الحل الأخير: إرسال الـbytes على دفعات base64 عبر الجسر.

**الرسم:**
- **عند الطلب فقط (render-on-demand):** لا حلقة 60fps دائمة. نرسم فقط عند تغيّر الكاميرا أو أثناء حركة.
- `pixelRatio = min(devicePixelRatio, 2)`.
- مستويات جودة حسب الجهاز: antialias، والظلال، ودقة الـpixel ratio.
- **خلفية شفافة** في الوضع المثبّت، فيبدو العظم مرسوماً على الصفحة.

**التحكم:**
- نجرّب `ArcballControls` (تدوير حر في كل الاتجاهات) مقابل `OrbitControls` بدون حدود زاوية، ونختار في المرحلة 0.
- الكاميرا تتحرك بانتقالات ease-out مدتها حوالي 400ms.

**التسميات:**
- `CSS2DRenderer`: نص HTML واضح، والعربية RTL تعمل تلقائياً، وخط Cairo مضمّن.
- كل تسمية لها خط يصل إلى المعلم.
- تخفت التسمية إذا كان المعلم خلف العظم (raycast من الكاميرا).
- توزيع "أطلس": التسميات في عمودين يمين ويسار، مرتبة حسب الارتفاع على الشاشة.

**القص:** `renderer.localClippingEnabled`، مع مستوى سهمي أو جبهي أو أفقي، وشريط إزاحة، وزر قلب الاتجاه، وغطاء ملوّن لسطح القطع (stencil cap).

**الكتابة على السطح:**
- كل حركة قلم تمر بـraycast على الـmesh.
- النقاط تُخزّن بإحداثيات النموذج المحلية، وتُرسم كخط سميك مرفوع قليلاً باتجاه الـnormal.

### الأوامر (Dart → JS): `viewer.cmd({...})`
| الأمر | البيانات |
|---|---|
| `init` | `theme, lang, quality` |
| `load` | `modelUrl, meta, config` |
| `view` | `name` أو `camera`، `ms` |
| `interactive` | `on` |
| `labels` | `visible, ids?` |
| `select` | `part? landmark?` |
| `isolate` / `hide` / `showAll` | `parts` |
| `xray` | `on, opacity` |
| `clip` | `axis, offset, flip` أو `null` |
| `explode` | `factor` |
| `draw` | `on, color, width` |
| `quiz` | `start` / `stop` |
| `step` | `index` |
| `snapshot` | (يرد بصورة) |
| `replay` | `event` |
| `pause` / `resume` | — |

### الأحداث (JS → Dart): `callHandler('viewer', {...})`
`ready`, `loaded {ms, tris}`, `tap {part, landmark, p}`, `camera {pos, target, fov}` (تُرسل أثناء التسجيل أو التحرير فقط)، `stroke {...}`, `quizAnswer {landmark, correct}`, `error {code, msg}`, `perf {fps, mem}` (في وضع التطوير).

---

## 8. الدمج مع شاشة الـPDF (أساس السلاسة)

### حالات المربع
```
poster ──tap 3D──▶ inline-live ──تمرير الصفحة/لمس خارج المربع──▶ inline-snapshot
   ▲                   │  ▲                                          │
   └──── 2D ───────────┤  └────────────── tap ───────────────────────┘
                       ├──زر عائم──▶ floating (يبقى عبر الصفحات، قابل للسحب والتصغير)
                       └──زر توسيع──▶ fullscreen (كل الأدوات)
```

- **poster:** الصفحة كما هي مع شارة **3D**، داخل `PdfWidgetBox` في الطبقة 7.
- **inline-live:** الـWebView يظهر فوق مستطيل المربع تماماً.
  - موقعه على الشاشة يُحسب من `_pageCanvasKeys[page]` مع `localToGlobal` للزاويتين.
  - يتحدّث مع `_transformationController` والتمرير.
- **تبديل اللقطة (Snapshot swap)، وهو السر في السلاسة:**
  - عند بداية أي تمرير أو تكبير للـPDF (`onInteractionStart`)، نأخذ `takeScreenshot()` للعارض.
  - نعرض اللقطة كـ`Image` **داخل الصفحة** في مكان المربع، فتتحرك وتتكبر مع الصفحة دون أي تأخير.
  - نخفي الـWebView حتى `onInteractionEnd`، ثم نعيده في الموقع الجديد.
- **التفعيل باللمس:** المربع في وضع 3D لا يحجز التمرير إلا بعد ضغطة تفعيل، وتظهر حافة مضيئة. مثل خرائط Google المضمّنة. هكذا لا "يعلق" تمرير الصفحة على الجوال.
- **قاعدة الجوال:** إذا كان عرض المربع على الشاشة أقل من 220px، يفتح 3D مباشرة كـ **floating** بنسبة 45% من العرض، أو كورقة سفلية.
- **floating:** سحب، وتغيير الحجم من الزاوية، والتصاق بالحواف، وتصغير إلى فقاعة. يعرض عنوان المربع وزر "اذهب إلى الصفحة".

### الإيماءات والقلم
- WebView ظاهر ومفعّل يأخذ كل اللمسات (`EagerGestureRecognizer`)، فلا تعارض مع `InteractiveViewer` لأنه خارجه.
- إذا كانت أداة رسم مفعّلة في الـPDF ووصل القلم إلى المربع المفعّل، يكتب على **النموذج** وليس على الصفحة.
- رفض راحة اليد يبقى كما في `capacitive_stylus_service`.

### التحميل المسبق
- عندما تقترب صفحة فيها مربع من نافذة العرض (الصفحة الحالية ±1)، ننزّل الـGLB إلى القرص.
- عند الوصول للصفحة نفسها، نرسل `load` للعارض في الخلفية، فيكون الفتح شبه فوري.

### التوافق
- النسخ القديمة لا تعرف الجداول الجديدة، فترى الـPDF كاملاً بصوره.
- إذا لم يتوفر WebGL2 (iOS أقل من 15، أو System WebView قديم)، تختفي شارة 3D ويبقى الـPDF عادياً. لهذا **لا نرفع** الحد الأدنى في الـPodfile (`12.0`).

---

## 9. الميزات حسب الأولوية

### MVP
1. تبديل 2D/3D، وتدوير وتكبير، وإعادة الوضع، والأوضاع الثلاثة (مثبّت، عائم، ملء الشاشة).
2. تحديد معلم أو جزء بالضغط، مع اسمه بثلاث لغات وتعريف قصير.
3. التسميات بخطوطها، مع زر إظهار وإخفاء.
4. المناظر الجاهزة (أمامي، خلفي، إنسي، وحشي، علوي، سفلي).
5. خطوات الأستاذ.
6. صفحة المصادر والتراخيص.

### المرحلة الثانية
7. القص بثلاثة مستويات وشريط إزاحة.
8. الشفافية (X-ray)، والعزل، والإخفاء.
9. وضع الاختبار مع حفظ النتيجة.
10. الكتابة على السطح، ودبابيس الملاحظات للأستاذ والطالب.
11. المزامنة مع تسجيل المحاضرة.

### لاحقاً
12. الأجهزة (عظام، عضلات، أعصاب، أوعية) مع زر لكل جهاز.
13. المناطق الملوّنة (`_REGION`) بدل النقاط.
14. تفكيك الأجزاء (explode)، مثل عظام اليد.
15. منشأ العضلات ومغرزها على العظم (origin/insertion)، تُرسم كمناطق ملونة كما في الشكلين 3 و4 من ملف الاختبار.
16. توليد صورة 2D تلقائياً من لقطة، للمربعات التي ليس تحتها صورة.
17. "التصاق بالصورة": اكتشاف حدود الصور داخل صفحة الـPDF لوضع المربع بدقة.

---

## 10. محرر الأستاذ

- الدخول من الضغطة المطوّلة (§1).
- **وضع المستطيل** (`rect_placement_layer`): مستطيل بحواف قابلة للسحب، بإحداثيات نقاط PDF، مرسوم داخل الصفحة.
- **اختيار النموذج:** شبكة صور مصغّرة من `anatomy_models`، مع بحث بالعربي والإنجليزي.
- **المحرر** (عارض بملء الشاشة مع لوحة جانبية):
  - الأجزاء الظاهرة وألوانها.
  - "حفظ هذا المنظر كبداية".
  - التسميات: اختيار من قائمة معالم النموذج، أو تسمية حرة بضغطة مطوّلة على السطح مع نص عربي وإنجليزي.
  - الخطوات: كل خطوة = كاميرا + تسميات + ظهور الأجزاء + قص.
  - القص والشفافية الافتراضيان.
  - أسئلة الاختبار.
  - الوضع الافتراضي (2D أو 3D).
  - صورة 2D: الـPDF نفسه (افتراضي)، أو رفع صورة، أو لقطة.
- **معاينة كطالب**، ثم الحفظ: `upsert` في `pdf_3d_widgets`، و`updated_at` يُبطل الكاش عند الطلاب.

---

## 11. بيانات الطالب

- عمود `user_pdf_workspaces.widget_states` بالشكل:
  `{"<widget_id>": {"strokes": [...], "pins": [...], "camera": {...}, "quiz": {"best": 4, "attempts": 3}, "mode": "3d", "updated_at": "..."}}`
- الحفظ بعد ثانيتين من آخر تعديل (debounce)، ويُرسل العمود وحده في `upsert` حتى لا يلمس `annotations`.
- نسخة محلية `widget_states.json` في نفس مجلد كاش الـPDF.

---

## 12. المزامنة مع تسجيل المحاضرة

- أثناء التسجيل: إذا كان مربع مفتوحاً، نسجّل أحداثه في `_recordingWidgetEvents`، ثم تُحفظ في `widget_events`.
- شكل الحدث:
  `{"t": 12345, "w": "<widget_id>", "k": "cam", "v": [px,py,pz,tx,ty,tz,fov]}`
- قيم `k`: `open | close | mode | cam | view | sel | iso | xray | clip | lbl | step | stroke`.
- الكاميرا تُسجَّل كل 100ms تقريباً، بثلاث خانات عشرية.
- عند التشغيل: الكاميرا تنتقل بين النقاط بسلاسة (slerp/lerp). المربع يُفتح تلقائياً عائماً عند حدث `open` إذا لم يكن مفتوحاً.
- لمس الطالب يوقف التزامن 5 ثوانٍ، مثل منطق إعادة التمركز الحالي.

---

## 13. ميزانيات الأداء وقواعد السلاسة

| المقياس | الهدف |
|---|---|
| أول فتح 3D (النموذج في الكاش، العارض بارد) | ≤ 1.2s حتى أول إطار |
| فتح 3D والعارض حي (بعد prefetch) | ≤ 300ms |
| معدل الإطارات أثناء التدوير | 60fps على الأجهزة المتوسطة، و≥ 30fps على الضعيفة (2–3GB RAM) |
| تمرير الـPDF ومربع ظاهر | 60fps، بلا انخفاض (بفضل تبديل اللقطة) |
| ذاكرة الـWebView | ≤ 200MB، ويُحرَّر عند الخروج من الشاشة |
| استهلاك المعالج والرسوميات وقت الخمول | صفر (render-on-demand) |
| حجم GLB | ≤ 3MB لكل نموذج |

**تفاصيل السلاسة:**
- انتقال تدريجي 150ms من الصورة إلى 3D، وتظهر طبقة 3D فقط بعد حدث `loaded`.
- shimmer خفيف أثناء التحميل.
- اهتزاز خفيف (haptic) عند تحديد معلم.
- عند أول فتح، يهتز النموذج 15° مرة واحدة ليفهم الطالب أنه قابل للتدوير.
- يُحفظ آخر وضع لكل مربع.
- ألوان العارض تتبع الوضع الداكن.

---

## 14. المخاطر

| الخطر | الأثر | التخفيف |
|---|---|---|
| أسماء أو جودة meshes في Z-Anatomy غير متسقة | تأخير خط الإنتاج | فحص يدوي لكل حزمة، وملف تعريف لكل حزمة |
| انهيار الذاكرة على الأجهزة الضعيفة | تعطل التطبيق | WebView واحد، وحد أقصى للـpixel ratio، ومستويات جودة، والرجوع لـ2D |
| WebGL2 غير متوفر | لا يوجد 3D | فحص عند التشغيل وإخفاء الشارة |
| فشل طريقة تحميل GLB | لا يعمل العرض | قرار في المرحلة 0، مع بديلين جاهزين |
| تعارض الإيماءات | تجربة مزعجة | التفعيل باللمس، وقاعدة الجوال |
| تقطع الـplatform view أثناء التمرير | ضعف السلاسة | تبديل اللقطة |
| الترخيص (أجزاء NC، أو DRM) | خطر قانوني | قائمة §3، وصفحة المصادر |
| النسخ القديمة من التطبيق | عرض خاطئ | 2D = الـPDF، وأعمدة منفصلة، و`widget_events` منفصل |
| دقة المصطلحات العربية | أخطاء علمية | مراجعة أستاذ تشريح قبل النشر |
| تكلفة الـegress | تكلفة شهرية | ضغط الملفات، وكاش ثابت حسب النسخة، وprefetch للصفحة ±1 فقط |

---

## 15. المراحل ومعايير القبول

### المرحلة 0: تجربة أولية (Spike)، حوالي أسبوع
- نموذج `humerus-left` من Z-Anatomy إلى GLB، مضغوط.
- عارض three.js مبني، وشاشة اختبار مخفية (debug route) فيها `InAppWebView` بملء الشاشة.
- تدوير، وتحديد بالضغط مع الاسم، ومستوى قص واحد، و3 تسميات عربية.
- **القبول:** نقيس زمن الفتح، ومعدل الإطارات، والذاكرة على جهاز أندرويد ضعيف وعلى iPhone، وتكون ضمن §13. ونحسم: طريقة تحميل GLB، ونوع الـcontrols.

### المرحلة 1: خط الإنتاج وقاعدة البيانات
- الـmigration، والـbucket، وسطر `anatomy_models` للعضد مع 15 معلماً (§16).
- **القبول:** النموذج ينزل من Storage، وmeta يُقرأ في التطبيق.

### المرحلة 2: العرض داخل الـPDF (قراءة فقط)
- `pdf_3d_widgets`، والطبقة 7، والعارض المشترك، والأوضاع الثلاثة، وتبديل اللقطة، وprefetch، والكاش.
- **القبول:** ملف الاختبار مع 4 مربعات من `widgets.json`، والتمرير 60fps، وصفر أخطاء عند فتح وإغلاق 20 مرة.

### المرحلة 3: محرر الأستاذ
- **القبول:** الأستاذ ينشئ ويعدّل ويحذف مربعاً من داخل التطبيق دون SQL.

### المرحلة 4: أدوات الطالب
- الاختبار، والقص، والشفافية، والعزل، والكتابة على السطح، و`widget_states`.

### المرحلة 5: مزامنة المحاضرة
- **القبول:** تسجيل محاضرة مع تدوير العضد، ثم التشغيل على جهاز آخر يطابق الحركة بفرق أقل من 150ms.

### المرحلة 6: التوسع
- نماذج إضافية، والأجهزة، والمناطق الملوّنة، ومنشأ العضلات ومغرزها.

---

## 16. حزمة اختبار العضد

**الملفات:**
- [humerus_test/humerus_test.pdf](humerus_test/humerus_test.pdf): ثلاث صفحات A4 بحجم 595.28 × 841.89 نقطة، ونص قابل للتحديد.
  1. الصفحة 1: نظرة عامة والطرف العلوي، مع الشكل 1 (أمامي، Gray 207)، و"أين يقع العظم؟" و"كيف تعرف الجانب؟".
  2. الصفحة 2: الجسم والطرف السفلي، مع الشكل 2 (خلفي، Gray 208)، وجدول الأعصاب الملاصقة للعضد.
  3. الصفحة 3: منشأ العضلات ومغرزها (الشكلان 3 و4 كرسوم vector)، واختبار ذاتي، والمصادر والتراخيص.
- [humerus_test/widgets.json](humerus_test/widgets.json): مستطيلات المربعات الأربعة (نقاط PDF، أعلى-يسار).
- [humerus_test/build_pdf.py](humerus_test/build_pdf.py): يعيد بناء الملف (`python build_pdf.py`)، والصور في `assets/`.

**المربعات:**

| المربع | الصفحة | x | y | w | h | منظر البداية |
|---|---|---|---|---|---|---|
| الشكل 1 | 1 | 350 | 88 | 205 | 392 | anterior |
| الشكل 2 | 2 | 40 | 78 | 150 | 476 | posterior |
| الشكل 3 | 3 | 40 | 78 | 150 | 344 | anterior |
| الشكل 4 | 3 | 200 | 78 | 150 | 344 | posterior |

**معالم العضد (أول 15):**

| id | English | Latin | العربية |
|---|---|---|---|
| head | Head | Caput humeri | رأس العضد |
| anatomical_neck | Anatomical neck | Collum anatomicum | العنق التشريحي |
| surgical_neck | Surgical neck | Collum chirurgicum | العنق الجراحي |
| greater_tubercle | Greater tubercle | Tuberculum majus | الحدبة الكبرى |
| lesser_tubercle | Lesser tubercle | Tuberculum minus | الحدبة الصغرى |
| intertubercular_groove | Intertubercular groove | Sulcus intertubercularis | الأخدود بين الحدبتين |
| deltoid_tuberosity | Deltoid tuberosity | Tuberositas deltoidea | الحدبة الدالية |
| radial_groove | Radial groove | Sulcus nervi radialis | الأخدود الكعبري |
| capitulum | Capitulum | Capitulum humeri | الرُّؤيس |
| trochlea | Trochlea | Trochlea humeri | البكرة |
| coronoid_fossa | Coronoid fossa | Fossa coronoidea | الحفرة الإكليلية |
| radial_fossa | Radial fossa | Fossa radialis | الحفرة الكعبرية |
| olecranon_fossa | Olecranon fossa | Fossa olecrani | حفرة الزُّج |
| medial_epicondyle | Medial epicondyle | Epicondylus medialis | اللُّقيمة الإنسية |
| lateral_epicondyle | Lateral epicondyle | Epicondylus lateralis | اللُّقيمة الوحشية |

> المصطلحات العربية تحتاج مراجعة أستاذ التشريح، لأن التسمية تختلف بين الجامعات.

---

## 17. حالة التنفيذ (2026-11-28)

**تم:**
- خط الإنتاج: [tools/anatomy_pipeline/export_pack.py](../../tools/anatomy_pipeline/export_pack.py) يصدّر العضد الأيسر من `Startup.blend` (Z-Anatomy). النتيجة 25,680 مثلثاً، و154 KB بعد ضغط meshopt. المعالم الـ15 مأخوذة من خطوط تسميات Z-Anatomy (`<label>.j`)، معكوسة من اليمين إلى اليسار، والفرق بعد الالتصاق بالسطح أقل من 0.3 mm.
- العارض: [tools/anatomy_viewer_src](../../tools/anatomy_viewer_src) يُبنى إلى [assets/anatomy_viewer/index.html](../../assets/anatomy_viewer/index.html). فيه: تدوير، وضغطة لاختيار معلم مع بطاقة تعريف، وضغطتان للتقريب، وتسميات أطلس أو شارات صغيرة حسب العرض، والمناظر الستة، وخطوات الأستاذ، والقص بثلاثة مستويات، والشفافية، ووضع الاختبار، واللقطات (snapshot).
- Flutter: [lib/features/anatomy_3d/](../../lib/features/anatomy_3d/) مع 5 نقاط ربط فقط في `pdf_workspace_screen.dart`.
- قاعدة البيانات: [20261128_anatomy_3d_widgets.sql](../../supabase/migrations/20261128_anatomy_3d_widgets.sql) و [20261128_anatomy_3d_seed_humerus.sql](../../supabase/migrations/20261128_anatomy_3d_seed_humerus.sql).

**قرارات تغيّرت عن المسودة:**
- `webview_flutter` (الرسمية، 4.14) بدل `flutter_inappwebview`، لأن آخر إصدار من الثانية من 2024. اللقطة تؤخذ من الـcanvas داخل JS، فلا نحتاج `takeScreenshot()`.
- نقل ملف GLB: الطريقة الثالثة (base64 على دفعات عبر الجسر). تعمل على أندرويد وiOS بلا إعدادات ملفات أو شبكة محلية. الـJS يحتفظ بآخر 3 نماذج، فلا يُعاد الإرسال.
- نموذج العضد **مضمّن في التطبيق** (`assets/anatomy_models/humerus-left/v1.glb`)، والتطبيق يبحث عنه أولاً قبل Storage. لا استهلاك egress، ويعمل بلا إنترنت.
- `OrbitControls` (يدور حول المحور الطولي للعظم) بدل Arcball.
- مفتاح الإطفاء عن بعد: عمود `is_active` في الجدولين، بدل مفتاح عام.
- تبديل اللقطة: أي تغيّر في تحويل الصفحة يخفي الـWebView، وتظهر آخر لقطة داخل الصفحة، ثم يعود العارض بعد 180ms من التوقف.
- `widget_states` و `widget_events` **لم تُضف بعد**، وتُضاف مع المرحلتين 4 و5.

**المتبقي:**
- قياسات المرحلة 0 على أجهزة حقيقية (أندرويد ضعيف وiPhone).
- المرحلة 3 (محرر الأستاذ)، والمرحلة 4 (حفظ حالة الطالب والكتابة على السطح)، والمرحلة 5 (المزامنة مع المحاضرة).
- مراجعة المصطلحات والتعريفات العربية من أستاذ تشريح.

**خطوات الرفع والاختبار:**
1. ادخل التطبيق بحساب admin، وافتح محطة PDF **للاختبار** لا يراها الطلاب.
2. أضف الملف من واجهة "إضافة PDF". الواجهة تستدعي `createPdfSlide`، فيرفع الملف إلى `pdf-documents/stations/` ويضيف سطراً في `slides`.
3. خذ `slides.id` و `station_id` للسطر الجديد.
4. بعد تنفيذ migration المرحلة 1، أضف المربعات الأربعة بهذا القالب:
   ```sql
   insert into public.pdf_3d_widgets (pdf_id, station_id, page_number, x, y, w, h, model_id, config)
   select :pdf_id, :station_id, v.page, v.x, v.y, v.w, v.h, m.id, jsonb_build_object('start_view', v.view)
   from (values (1,350,88,205,392,'anterior'), (2,40,78,150,476,'posterior'),
                (3,40,78,150,344,'anterior'), (3,200,78,150,344,'posterior'))
        as v(page,x,y,w,h,view)
   cross join (select id from public.anatomy_models where slug = 'humerus-left') m;
   ```
5. افتح الملف في التطبيق. قبل المرحلة 2 يظهر الـPDF عادياً، وهذا أيضاً اختبار للتوافق.
