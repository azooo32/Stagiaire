import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Color, Rect;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/anatomy_3d_repository.dart';
import '../domain/anatomy_3d_models.dart';
import '../viewer/anatomy_viewer_controller.dart';

enum Anatomy3DMode { closed, inline, floating, fullscreen }

/// One tissue layer of a multi-part model (bones, muscles, arteries, ...).
class Anatomy3DLayer {
  const Anatomy3DLayer({required this.id, required this.count, required this.on, required this.opacity});

  final String id;
  final int count;
  final bool on;
  final double opacity;

  static List<Anatomy3DLayer> listFrom(Object? v) {
    if (v is! List) return const [];
    final out = <Anatomy3DLayer>[];
    for (final e in v) {
      if (e is! Map || e['id'] is! String) continue;
      out.add(Anatomy3DLayer(
        id: e['id'] as String,
        count: (e['n'] as num?)?.toInt() ?? 0,
        on: e['on'] != false,
        opacity: ((e['opacity'] as num?)?.toDouble() ?? 1).clamp(0.1, 1.0).toDouble(),
      ));
    }
    return List.unmodifiable(out);
  }
}

/// Tool state reported by the viewer ('state' events); the Flutter toolbar
/// draws its buttons from it.
class Anatomy3DToolState {
  const Anatomy3DToolState({
    this.labels = true,
    this.attachments = false,
    this.hasAttachments = false,
    this.regions = false,
    this.hasRegions = false,
    this.xray = false,
    this.clipAxis,
    this.clipOffset = 0,
    this.clipFlip = false,
    this.quiz = false,
    this.step = -1,
    this.steps = 0,
    this.stepTitle = '',
    this.layers = const [],
    this.selPart,
    this.hiddenParts = 0,
    this.ghost = false,
    this.explode = 0,
    this.autoRotate = false,
    this.measure = false,
    this.parts = 0,
  });

  final bool labels;
  final bool attachments;
  final bool hasAttachments;

  /// Bone-part colouring (one colour per landmark area); the model must ship
  /// region patches (hasRegions).
  final bool regions;
  final bool hasRegions;
  final bool xray;

  /// 'sagittal' | 'coronal' | 'transverse', null = no cut.
  final String? clipAxis;
  final double clipOffset;
  final bool clipFlip;
  final bool quiz;
  final int step;
  final int steps;
  final String stepTitle;

  /// Tissue layers of the model (viewer v4); empty for one-bone models.
  final List<Anatomy3DLayer> layers;

  /// Extra tools (viewer v4).
  final String? selPart;
  final int hiddenParts;
  final bool ghost;
  final double explode;
  final bool autoRotate;
  final bool measure;
  final int parts;

  factory Anatomy3DToolState.fromEvent(Map<String, dynamic> m) {
    final clip = m['clip'];
    return Anatomy3DToolState(
      labels: m['labels'] != false,
      attachments: m['att'] == true,
      hasAttachments: m['hasAtt'] == true,
      regions: m['reg'] == true,
      hasRegions: m['hasReg'] == true,
      xray: m['xray'] == true,
      clipAxis: clip is Map ? clip['axis'] as String? : null,
      clipOffset: clip is Map ? ((clip['offset'] as num?)?.toDouble() ?? 0) : 0,
      clipFlip: clip is Map && clip['flip'] == true,
      quiz: m['quiz'] == true,
      step: (m['step'] as num?)?.toInt() ?? -1,
      steps: (m['steps'] as num?)?.toInt() ?? 0,
      stepTitle: (m['stepTitle'] as String?) ?? '',
      layers: Anatomy3DLayer.listFrom(m['layers']),
      selPart: m['selPart'] as String?,
      hiddenParts: (m['hidden'] as num?)?.toInt() ?? 0,
      ghost: m['ghost'] == true,
      explode: (m['explode'] as num?)?.toDouble() ?? 0,
      autoRotate: m['autoRotate'] == true,
      measure: m['measure'] == true,
      parts: (m['parts'] as num?)?.toInt() ?? 0,
    );
  }
}

/// State of the 3D boxes of one open PDF: which box is live, in which mode,
/// and the one shared viewer WebView.
class Anatomy3DSession extends ChangeNotifier {
  Anatomy3DSession({required this.pdfId, required bool dark, Anatomy3DRepository? repository})
      : _dark = dark,
        _repo = repository ?? Anatomy3DRepository();

  final String pdfId;
  final Anatomy3DRepository _repo;
  bool _dark;

  /// The model opens only inside its box on the page: no floating window
  /// and no fullscreen (fewer things to manage while recording or playing a
  /// lecture). Set to true to bring the floating window back.
  static const bool floatingAllowed = false;

  static Anatomy3DMode _allowed(Anatomy3DMode m) =>
      !floatingAllowed && (m == Anatomy3DMode.floating || m == Anatomy3DMode.fullscreen)
          ? Anatomy3DMode.inline
          : m;

  /// Anatomical terms are shown in English (the lectures are in English).
  String lang = 'en';

  static const _kUnsupportedPref = 'anatomy3d_no_webgl2_v1';
  static const _kClearBgPref = 'anatomy3d_clear_bg_v1';

  /// Background of the viewer (inline and floating) removed: only the model
  /// is drawn and the PDF shows around it. Remembered on the device.
  bool clearBackground = false;

  /// The active box's model is not on the device: the box shows a download
  /// button instead of loading ([startDownload]).
  bool needsDownload = false;

  /// Download in progress: 0..1, or -1 while the size is unknown. Null = idle.
  double? downloadProgress;

  List<Pdf3DWidget> _widgets = const [];
  Map<int, List<Pdf3DWidget>> _byPage = const {};

  /// Device cannot run the viewer (no WebGL2): boxes are hidden, PDF stays 2D.
  bool unsupported = false;

  AnatomyViewerController? viewer;
  StreamSubscription<Map<String, dynamic>>? _sub;

  Pdf3DWidget? active;
  Anatomy3DMode mode = Anatomy3DMode.closed;
  Anatomy3DMode _modeBeforeFullscreen = Anatomy3DMode.inline;
  bool loading = false;
  String? error;

  /// True while the PDF is being scrolled/zoomed: the inline WebView hides and
  /// the last snapshot (inside the page) moves with the page instead.
  bool pageMoving = false;
  Timer? _settleTimer;
  Timer? _warmTimer;

  /// widget id -> last JPEG snapshot of the live viewer.
  final Map<String, Uint8List> snapshots = {};

  /// widget id -> part of the box the snapshot shows, as fractions of the box
  /// (left, top, width, height). Null = the whole box.
  final Map<String, Rect> snapshotParts = {};

  /// Floating window position/size in overlay coordinates (null = default).
  Rect? floatingRect;

  /// Buttons state of the live viewer (from its 'state' events).
  Anatomy3DToolState tools = const Anatomy3DToolState();

  /// Colour of the PDF page around a box (sampled by the screen) so the inline
  /// viewer has no visible background of its own.
  Future<Color?> Function(Pdf3DWidget box)? resolvePageColor;
  final Map<String, Color> _pageColors = {};

  Color inlineBackground(Pdf3DWidget box) => _pageColors[box.id] ?? const Color(0xFFFFFFFF);

  int currentPage = 1;
  int _loadToken = 0;
  bool _disposed = false;
  String? _cacheDir;

  // ── 3D pen ───────────────────────────────────────────────────────────────
  /// The PDF's pen / highlighter / eraser is selected: inside the open 3D box
  /// it paints the model surface only. The PDF page under the box is never
  /// written on; outside the box the PDF pen works as usual.
  bool penOn = false;
  String _penTool = 'pen';
  Color _penColor = const Color(0xFFE53935);
  double _penSize = 4;
  bool _penTouch = true;

  /// widget id -> strokes painted on its model (kept on this device).
  Map<String, List<Map<String, dynamic>>> _paint = {};
  Timer? _paintSaveTimer;

  /// The pen may paint on the active box (config.tools.pen, default on).
  bool get penAllowed => toolEnabled('pen');

  bool get hasPaint => (_paint[active?.id] ?? const []).isNotEmpty;

  /// Called when the list of boxes changes (the screen rebuilds its pages).
  VoidCallback? onWidgetsChanged;

  /// Short user-facing message (shown as a SnackBar by the screen).
  void Function(String message)? onMessage;

  bool get hasWidgets => _widgets.isNotEmpty && !unsupported;
  List<Pdf3DWidget> get widgets => _widgets;

  List<Pdf3DWidget> widgetsOnPage(int page) =>
      unsupported ? const [] : (_byPage[page] ?? const []);

  bool isActive(Pdf3DWidget w) => active?.id == w.id && mode != Anatomy3DMode.closed;

  /// Tools the owner switched on for the active box (config.tools in the 3D
  /// office). A tool missing from the config keeps its old default.
  bool toolEnabled(String key, {bool fallback = true}) {
    final t = active?.config['tools'];
    if (t is! Map || !t.containsKey(key)) return fallback;
    final v = t[key];
    if (v is List) return v.isNotEmpty;
    return v == true;
  }

  /// Layers button: the model has 2+ layers and the owner did not switch the
  /// layers tool off.
  bool get layersAvailable => tools.layers.length >= 2 && toolEnabled('layers');

  set dark(bool v) {
    if (v == _dark) return;
    _dark = v;
    viewer?.cmd({'cmd': 'init', 'theme': v ? 'dark' : 'light'});
  }

  // ── Loading boxes ────────────────────────────────────────────────────────
  Future<void> load(String cacheDir) async {
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      unsupported = prefs.getBool(_kUnsupportedPref) ?? false;
      clearBackground = prefs.getBool(_kClearBgPref) ?? false;
    } catch (_) {}
    _cacheDir = cacheDir;
    _paint = await _repo.readPaint(cacheDir);
    final cached = await _repo.readCache(cacheDir);
    if (_disposed) return;
    if (cached.isNotEmpty) _setWidgets(cached);
    final remote = await _repo.fetchWidgets(pdfId);
    if (_disposed || remote == null) return;
    _setWidgets(remote);
    await _repo.writeCache(cacheDir, remote);
  }

  void _setWidgets(List<Pdf3DWidget> list) {
    String sig(List<Pdf3DWidget> l) => l.map((w) => '${w.id}:${w.updatedAt}:${w.model?.cacheKey}').join('|');
    if (sig(list) == sig(_widgets)) return;
    _widgets = List.unmodifiable(list);
    final map = <int, List<Pdf3DWidget>>{};
    for (final w in list) {
      map.putIfAbsent(w.pageNumber, () => []).add(w);
    }
    _byPage = map;
    if (active != null) {
      final still = list.where((w) => w.id == active!.id).firstOrNull;
      if (still == null) {
        close();
      } else {
        active = still;
      }
    }
    onWidgetsChanged?.call();
    onCurrentPage(currentPage);
    notifyListeners();
  }

  // ── Prefetch / warm-up ───────────────────────────────────────────────────
  void onCurrentPage(int page) {
    currentPage = page;
    if (!hasWidgets) return;
    final near = _widgets.where((w) => (w.pageNumber - page).abs() <= 1).toList();
    if (near.isEmpty) return;
    for (final w in near) {
      if (w.model != null) AnatomyModelCache.instance.prefetch(w.model!);
    }
    if (viewer == null) {
      _warmTimer?.cancel();
      // Start the WebView a moment after the page settles so opening is fast
      // but the PDF's first paint is never slowed down.
      _warmTimer = Timer(const Duration(milliseconds: 1500), () {
        if (!_disposed && !unsupported && viewer == null) ensureViewer();
      });
    }
  }

  AnatomyViewerController ensureViewer() {
    final existing = viewer;
    if (existing != null) return existing;
    final v = AnatomyViewerController(dark: _dark);
    viewer = v;
    _sub = v.events.listen(_onEvent);
    v.cmd({
      'cmd': 'init',
      'theme': _dark ? 'dark' : 'light',
      'lang': lang,
      'quality': 'high',
      'hostToolbar': true,
    });
    v.cmd({'cmd': 'pause'});
    v.ready.then((ok) {
      if (!ok && !v.webgl2) _markUnsupported();
    });
    notifyListeners();
    return v;
  }

  // ── Open / modes ─────────────────────────────────────────────────────────
  Future<void> open(Pdf3DWidget w, {Anatomy3DMode as = Anatomy3DMode.inline}) async {
    if (unsupported) {
      onMessage?.call('جهازك لا يدعم العرض ثلاثي الأبعاد');
      return;
    }
    final model = w.model;
    if (model == null) return;
    as = _allowed(as);
    final v = ensureViewer();
    final token = ++_loadToken;
    active = w;
    mode = as;
    loading = true;
    error = null;
    needsDownload = false;
    downloadProgress = null;
    tools = const Anatomy3DToolState();
    _growing.clear();
    _rec('open', {'w': w.id, 'm': as.name});
    snapshots.remove(w.id);
    snapshotParts.remove(w.id);
    _lastViewport = null;
    layersOpen = false;
    layerFocus = null;
    notifyListeners();
    await _ensurePageColor(w);
    if (token != _loadToken || _disposed) return;

    if (!await AnatomyModelCache.instance.isLocal(model)) {
      if (token != _loadToken || _disposed) return;
      // Not on the device: wait for the user to tap "download".
      needsDownload = true;
      notifyListeners();
      return;
    }
    await _showModel(v, w, token);
  }

  /// Download the active box's model (user tapped the download button), then
  /// show it. The file is kept on the device for every later opening.
  Future<void> startDownload() async {
    final w = active;
    final model = w?.model;
    final v = viewer;
    if (w == null || model == null || v == null || downloadProgress != null) return;
    final token = _loadToken;
    downloadProgress = -1;
    notifyListeners();
    try {
      await AnatomyModelCache.instance.download(model, onProgress: (p) {
        if (_disposed || token != _loadToken) return;
        downloadProgress = p ?? -1;
        notifyListeners();
      });
    } catch (e) {
      debugPrint('Anatomy3D: download failed: $e');
      if (_disposed || token != _loadToken) return;
      downloadProgress = null;
      onMessage?.call('تعذر تنزيل النموذج، تحقق من الاتصال');
      notifyListeners();
      return;
    }
    if (_disposed || token != _loadToken) return;
    downloadProgress = null;
    needsDownload = false;
    notifyListeners();
    await _showModel(v, w, token);
  }

  Future<void> _showModel(AnatomyViewerController v, Pdf3DWidget w, int token) async {
    final model = w.model!;
    final ok = await v.ready;
    if (token != _loadToken || _disposed) return;
    if (!ok) {
      if (!v.webgl2) {
        _markUnsupported();
      } else {
        _failOpen('تعذر تشغيل العارض ثلاثي الأبعاد');
      }
      return;
    }
    try {
      final bytes = await AnatomyModelCache.instance.load(model);
      if (token != _loadToken || _disposed) return;
      await v.cmd({'cmd': 'resume'});
      await _sendMode();
      await v.loadModel(
        key: model.cacheKey,
        bytes: bytes,
        meta: model.meta,
        config: w.config,
        widgetId: w.id,
      );
    } catch (e) {
      debugPrint('Anatomy3D: open failed: $e');
      if (token == _loadToken) _failOpen('تعذر تحميل النموذج');
    }
  }

  Future<void> _ensurePageColor(Pdf3DWidget w) async {
    if (_pageColors.containsKey(w.id) || resolvePageColor == null) return;
    try {
      final c = await resolvePageColor!(w);
      if (c != null) _pageColors[w.id] = c;
    } catch (e) {
      debugPrint('Anatomy3D: page colour failed: $e');
    }
  }

  static String _hex(Color c) {
    String h(double v) => (v * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return '#${h(c.r)}${h(c.g)}${h(c.b)}';
  }

  void _failOpen(String msg) {
    loading = false;
    needsDownload = false;
    downloadProgress = null;
    error = msg;
    active = null;
    mode = Anatomy3DMode.closed;
    viewer?.cmd({'cmd': 'pause'});
    onMessage?.call(msg);
    notifyListeners();
  }

  Future<void> _sendMode() async {
    final v = viewer;
    if (v == null) return;
    final ui = mode == Anatomy3DMode.fullscreen
        ? 'full'
        : mode == Anatomy3DMode.floating
            ? 'floating'
            : 'inline';
    // No background: transparent, the PDF shows around the model. Otherwise
    // inline takes the colour of the PDF page under the box and floating
    // follows the app theme.
    final box = active;
    final bg = clearBackground || mode == Anatomy3DMode.fullscreen
        ? 'transparent'
        : mode == Anatomy3DMode.inline && box != null
            ? _hex(inlineBackground(box))
            : null;
    await v.cmd({'cmd': 'ui', 'mode': ui, 'bg': bg});
    await v.cmd({'cmd': 'autoSnapshot', 'on': mode == Anatomy3DMode.inline});
  }

  void setMode(Anatomy3DMode m) {
    m = _allowed(m);
    if (active == null || m == mode) return;
    if (m == Anatomy3DMode.closed) {
      close();
      return;
    }
    if (m == Anatomy3DMode.fullscreen) _modeBeforeFullscreen = mode;
    mode = m;
    _rec('mode', m.name);
    _sendMode();
    notifyListeners();
  }

  // ── Toolbar commands ─────────────────────────────────────────────────────
  /// Toolbar commands that change what the lecture shows (replayed from the
  /// lecture's 3D track).
  static const _trackedCmds = {
    'view', 'reset', 'labels', 'attachments', 'regions', 'xray', 'clip', 'layers', 'quiz',
    'isolate', 'hide', 'showAll', 'ghost', 'explode', 'autorotate',
  };

  void _send(Map<String, dynamic> m) {
    if (active == null) return;
    viewer?.cmd(m);
    if (_trackedCmds.contains(m['cmd'])) _rec('cmd', m);
  }

  void toggleBackground() {
    clearBackground = !clearBackground;
    SharedPreferences.getInstance()
        .then((p) => p.setBool(_kClearBgPref, clearBackground))
        .catchError((_) => false);
    snapshots.remove(active?.id);
    _sendMode();
    notifyListeners();
  }

  void setView(String name) => _send({'cmd': 'view', 'name': name});
  void resetView() => _send({'cmd': 'reset'});
  void toggleLabels() => _send({'cmd': 'labels', 'visible': !tools.labels});
  void toggleAttachments() => _send({'cmd': 'attachments', 'visible': !tools.attachments});
  void toggleRegions() => _send({'cmd': 'regions', 'visible': !tools.regions});
  void toggleXray() => _send({'cmd': 'xray', 'on': !tools.xray});
  void toggleQuiz() => _send({'cmd': 'quiz', 'start': !tools.quiz});
  void stepBy(int delta) => _send({'cmd': 'step', 'delta': delta});
  void isolateSelected() {
    final p = tools.selPart;
    if (p != null) _send({'cmd': 'isolate', 'part': p});
  }

  void hideSelected() {
    final p = tools.selPart;
    if (p != null) _send({'cmd': 'hide', 'part': p});
  }

  void showAllParts() => _send({'cmd': 'showAll'});
  void toggleGhost() => _send({'cmd': 'ghost', 'on': !tools.ghost});
  void toggleExplode() => _send({'cmd': 'explode', 'k': tools.explode > 0 ? 0 : 0.6});
  void toggleAutoRotate() => _send({'cmd': 'autorotate', 'on': !tools.autoRotate});
  void toggleMeasure() => _send({'cmd': 'measure', 'on': !tools.measure});

  void setLayer(String id, {bool? visible, double? opacity}) => _send({
        'cmd': 'layers',
        'id': id,
        if (visible != null) 'visible': visible,
        if (opacity != null) 'opacity': opacity,
      });

  /// Layers row open under the toolbar, and the layer its opacity slider
  /// controls.
  bool layersOpen = false;
  String? layerFocus;

  void toggleLayersPanel() {
    layersOpen = !layersOpen;
    notifyListeners();
  }

  void focusLayer(String id) {
    layerFocus = id;
    notifyListeners();
  }

  String? _lastViewport;

  /// Inline box bigger than the screen: the WebView shows only [visible] of
  /// [full], and the viewer keeps framing the whole box. Null = no offset.
  void setViewport(Rect? full, Rect? visible) {
    final Map<String, dynamic> m = full == null || visible == null
        ? {'cmd': 'viewport'}
        : {
            'cmd': 'viewport',
            'fw': full.width.roundToDouble(),
            'fh': full.height.roundToDouble(),
            'x': (visible.left - full.left).roundToDouble(),
            'y': (visible.top - full.top).roundToDouble(),
          };
    final key = jsonEncode(m);
    if (key == _lastViewport) return;
    _lastViewport = key;
    viewer?.cmd(m);
  }

  /// axis null = remove the cut.
  void setClip(String? axis, {double? offset, bool? flip}) {
    if (axis == null) {
      _send({'cmd': 'clip', 'axis': null});
      return;
    }
    _send({
      'cmd': 'clip',
      'axis': axis,
      'offset': offset ?? tools.clipOffset,
      'flip': flip ?? tools.clipFlip,
    });
  }

  void exitFullscreen() {
    if (mode != Anatomy3DMode.fullscreen) return;
    setMode(_modeBeforeFullscreen == Anatomy3DMode.fullscreen
        ? Anatomy3DMode.inline
        : _modeBeforeFullscreen);
  }

  void close() {
    _loadToken++;
    if (active != null) _rec('close', null);
    _growing.clear();
    active = null;
    mode = Anatomy3DMode.closed;
    loading = false;
    needsDownload = false;
    downloadProgress = null;
    tools = const Anatomy3DToolState();
    snapshots.clear();
    snapshotParts.clear();
    viewer?.cmd({'cmd': 'autoSnapshot', 'on': false});
    viewer?.cmd({'cmd': 'pause'});
    notifyListeners();
  }

  /// Back button: leave fullscreen first, then close the box. True = handled.
  bool handleBack() {
    if (mode == Anatomy3DMode.fullscreen) {
      exitFullscreen();
      return true;
    }
    if (mode != Anatomy3DMode.closed) {
      close();
      return true;
    }
    return false;
  }

  /// Call on every PDF transform change.
  void notePageMoved() {
    if (mode != Anatomy3DMode.inline) return;
    if (!pageMoving) {
      pageMoving = true;
      notifyListeners();
    }
    _settleTimer?.cancel();
    _settleTimer = Timer(const Duration(milliseconds: 180), () {
      if (_disposed) return;
      pageMoving = false;
      notifyListeners();
    });
  }

  // ── Viewer events ────────────────────────────────────────────────────────
  void _onEvent(Map<String, dynamic> msg) {
    if (_disposed) return;
    switch (msg['type']) {
      case 'loaded':
        if (msg['widget'] == active?.id) {
          loading = false;
          _afterLoaded();
          notifyListeners();
        }
        break;
      case 'camera':
        if (msg['w'] == active?.id && msg['pose'] is List) _rec('cam', msg['pose']);
        break;
      case 'event':
        // step / sel / layer from the viewer's own controls while recording.
        if (msg['w'] == active?.id && msg['k'] is String) _rec(msg['k'] as String, msg['v']);
        break;
      case 'interaction':
        if (msg['active'] == true && _play != null) {
          // The student turned the model: stop following the lecture camera
          // for a moment.
          _holdUntil = DateTime.now().add(const Duration(seconds: 6));
        }
        break;
      case 'paint':
        final w = msg['w'];
        final st = msg['stroke'];
        if (w is String && st is Map) {
          final stroke = Map<String, dynamic>.from(st);
          (_paint[w] ??= []).add(stroke);
          _savePaintSoon();
          // Recorded at the time the stroke STARTED, so the replay writes it
          // at the speed it was drawn (`d` = ms of each point).
          if (w == active?.id) _rec('paint', stroke, backMs: _strokeMs(stroke));
          notifyListeners();
        }
        break;
      case 'paintErase':
        final w = msg['w'];
        final ids = msg['ids'];
        if (w is String && ids is List) {
          final set = ids.map((e) => e.toString()).toSet();
          _paint[w]?.removeWhere((s) => set.contains(s['id']));
          _savePaintSoon();
          if (w == active?.id) _rec('erase', set.toList());
          notifyListeners();
        }
        break;
      case 'state':
        if (msg['w'] == active?.id) {
          tools = Anatomy3DToolState.fromEvent(msg);
          notifyListeners();
        }
        break;
      case 'snapshot':
        final id = msg['w'];
        final data = msg['data'];
        if (id is String && data is String && data.isNotEmpty && id == active?.id) {
          try {
            snapshots[id] = base64Decode(data);
            final vp = msg['vp'];
            if (vp is List && vp.length == 4 && vp.every((e) => e is num)) {
              final f = vp.map((e) => (e as num).toDouble()).toList();
              final whole = f[0].abs() < 0.002 && f[1].abs() < 0.002 && (f[2] - 1).abs() < 0.002 && (f[3] - 1).abs() < 0.002;
              if (whole) {
                snapshotParts.remove(id);
              } else {
                snapshotParts[id] = Rect.fromLTWH(f[0], f[1], f[2], f[3]);
              }
            } else {
              snapshotParts.remove(id);
            }
            notifyListeners();
          } catch (_) {}
        }
        break;
      case 'error':
        final code = msg['code'];
        if (code == 'no_webgl2') {
          _markUnsupported();
        } else if (loading && (code == 'parse' || code == 'no_data' || code == 'cmd_load')) {
          _failOpen('تعذر عرض النموذج');
        }
        break;
      default:
        break;
    }
  }

  void _markUnsupported() {
    if (unsupported) return;
    unsupported = true;
    SharedPreferences.getInstance().then((p) => p.setBool(_kUnsupportedPref, true)).catchError((_) => false);
    active = null;
    mode = Anatomy3DMode.closed;
    loading = false;
    onMessage?.call('جهازك لا يدعم العرض ثلاثي الأبعاد، سيبقى الملف بصيغته العادية');
    onWidgetsChanged?.call();
    notifyListeners();
  }

  // ── Pen & strokes ────────────────────────────────────────────────────────
  /// Called by the PDF screen whenever its drawing tool changes. [tool]:
  /// 'pen' | 'highlighter' | 'eraser', or null when no drawing tool is on.
  /// [touchPaints] false = only a stylus paints the model (finger rotates).
  void setPenTool(String? tool, {Color? color, double? size, bool touchPaints = true}) {
    final on = tool != null;
    final changed = on != penOn ||
        tool != _penTool ||
        (color != null && color != _penColor) ||
        (size != null && size != _penSize) ||
        touchPaints != _penTouch;
    if (!changed) return;
    penOn = on;
    if (tool != null) _penTool = tool;
    if (color != null) _penColor = color;
    if (size != null) _penSize = size;
    _penTouch = touchPaints;
    _sendPen();
    notifyListeners();
  }

  void _sendPen() {
    final v = viewer;
    if (v == null || active == null) return;
    v.cmd({
      'cmd': 'pen',
      'on': penOn && penAllowed,
      'tool': _penTool,
      'color': _hex(_penColor),
      'size': _penSize,
      'touch': _penTouch,
    });
  }

  /// Model shown: its saved strokes, the pen, and the lecture camera.
  void _afterLoaded() {
    final v = viewer;
    final w = active;
    if (v == null || w == null) return;
    final strokes = _paint[w.id];
    if (strokes != null && strokes.isNotEmpty) {
      v.cmd({'cmd': 'paint', 'strokes': strokes, 'replace': true});
    }
    _sendPen();
    if (_track != null) v.cmd({'cmd': 'recording', 'on': true});
    _flushReplay();
  }

  /// Removes every 3D pen stroke of the active box.
  void clearPaint() {
    final w = active;
    if (w == null) return;
    final had = _paint.remove(w.id);
    viewer?.cmd({'cmd': 'paintClear'});
    if (had != null && had.isNotEmpty) {
      _rec('erase', had.map((s) => s['id']).toList());
      _savePaintSoon();
    }
    notifyListeners();
  }

  void _savePaintSoon() {
    final dir = _cacheDir;
    if (dir == null) return;
    _paintSaveTimer?.cancel();
    _paintSaveTimer = Timer(const Duration(milliseconds: 600), () {
      _repo.writePaint(dir, _paint);
    });
  }

  // ── Lecture 3D track: record ─────────────────────────────────────────────
  List<Map<String, dynamic>>? _track;
  int Function()? _trackClock;

  bool get isRecordingTrack => _track != null;

  /// Starts recording the 3D track of a lecture; [clockMs] = lecture time.
  void startTrack(int Function() clockMs) {
    _track = [];
    _trackClock = clockMs;
    final w = active;
    if (w != null && mode != Anatomy3DMode.closed) {
      _rec('open', {'w': w.id, 'm': mode.name});
    }
    // 'recording' makes the viewer send camera poses (and one right away).
    viewer?.cmd({'cmd': 'recording', 'on': true});
  }

  /// The lecturer went back to [ms] before saving: drop what was recorded
  /// after it, then note again what is on screen now (open box, camera), so
  /// the replay matches what the lecture continues from.
  void truncateTrack(int ms) {
    final t = _track;
    if (t == null) return;
    t.removeWhere((e) => ((e['t'] as num?) ?? 0) > ms);
    final w = active;
    if (w != null && mode != Anatomy3DMode.closed) {
      _rec('open', {'w': w.id, 'm': mode.name});
    }
    viewer?.cmd({'cmd': 'recording', 'on': true});
  }

  /// Ends the recording and drops its track.
  void stopTrack() {
    _track = null;
    _trackClock = null;
    viewer?.cmd({'cmd': 'recording', 'on': false});
  }

  /// A copy of the track so far, ready to save; null = nothing 3D happened.
  /// The recording goes on until [stopTrack], so a failed save loses nothing.
  List<Map<String, dynamic>>? trackSnapshot() {
    final t = List.of(_track ?? const <Map<String, dynamic>>[]);
    if (t.isEmpty) return null;
    // Pen strokes are dated back to their start: keep the track in time
    // order (same time = recording order).
    final order = {for (var i = 0; i < t.length; i++) t[i]: i};
    t.sort((a, b) {
      final c = ((a['t'] as num?) ?? 0).compareTo((b['t'] as num?) ?? 0);
      return c != 0 ? c : order[a]!.compareTo(order[b]!);
    });
    // Only the open/close of a box and nothing else: no 3D track needed.
    if (t.every((e) => e['k'] == 'open' || e['k'] == 'close' || e['k'] == 'mode')) {
      if (!t.any((e) => e['k'] == 'open')) return null;
    }
    return t;
  }

  void _rec(String k, Object? v, {int backMs = 0}) {
    final t = _track;
    final clock = _trackClock;
    if (t == null || clock == null) return;
    // Camera poses arrive ~10/s: drop repeats.
    if (k == 'cam' && t.isNotEmpty && t.last['k'] == 'cam' && jsonEncode(t.last['v']) == jsonEncode(v)) return;
    final now = clock();
    t.add({'t': backMs > 0 ? math.max(0, now - backMs) : now, 'k': k, if (v != null) 'v': v});
  }

  /// How long a pen stroke took to draw (last value of its `d` times).
  static int _strokeMs(Map<String, dynamic> stroke) {
    final d = stroke['d'];
    if (d is! List || d.isEmpty || d.last is! num) return 0;
    return (d.last as num).toInt();
  }

  Future<void> saveTrack(String recordingId, List<Map<String, dynamic>> events) async {
    await _repo.saveLectureTrack(recordingId: recordingId, pdfId: pdfId, events: events);
  }

  Future<List<Map<String, dynamic>>?> fetchTrack(String recordingId) =>
      _repo.fetchLectureTrack(recordingId);

  // ── Lecture 3D track: replay ─────────────────────────────────────────────
  List<Map<String, dynamic>>? _play;
  int _playIdx = 0;
  int _playLastMs = -1;
  DateTime? _holdUntil;
  String? _lastCamKey;
  final List<Map<String, dynamic>> _pendingReplay = [];

  /// Replayed pen strokes still being written: id -> (start ms, length ms).
  final Map<String, (int, int)> _growing = {};

  bool get isReplaying => _play != null;

  /// Track of the lecture being played (null = stop following it).
  void setReplayTrack(List<Map<String, dynamic>>? events) {
    _play = events == null || events.isEmpty ? null : events;
    _playIdx = 0;
    _playLastMs = -1;
    _holdUntil = null;
    _lastCamKey = null;
    _pendingReplay.clear();
    _growing.clear();
  }

  /// Lecture audio at [ms]: open the box the lecturer had open and follow
  /// their camera, steps, layers, selection and pen strokes.
  void replayAt(int ms) {
    final ev = _play;
    if (ev == null || _disposed) return;
    if (ms < _playLastMs - 400) {
      // Seek back: replay from the start (the box reloads clean).
      _playIdx = 0;
      _pendingReplay.clear();
      _growing.clear();
      final w = active;
      if (w != null) {
        _replayWidget(w.id, mode == Anatomy3DMode.closed ? Anatomy3DMode.inline : mode, reload: true);
      }
    }
    _playLastMs = ms;
    while (_playIdx < ev.length && ((ev[_playIdx]['t'] as num?) ?? 0) <= ms) {
      _applyReplay(ev[_playIdx], ms);
      _playIdx++;
    }
    _growStrokes(ms);
    _replayCamera(ms);
  }

  /// Moves the strokes being written on to lecture time [ms]; the viewer
  /// animates between these updates.
  void _growStrokes(int ms) {
    if (_growing.isEmpty || loading || active == null) return;
    final done = <String>[];
    _growing.forEach((id, g) {
      viewer?.cmd({'cmd': 'paintGrow', 'id': id, 'at': ms - g.$1});
      if (ms - g.$1 >= g.$2) done.add(id);
    });
    done.forEach(_growing.remove);
  }

  void _applyReplay(Map<String, dynamic> e, int ms) {
    final k = e['k'];
    final v = e['v'];
    switch (k) {
      case 'paint':
        if (v is! Map) break;
        final stroke = Map<String, dynamic>.from(v);
        final t0 = ((e['t'] as num?) ?? ms).toInt();
        final len = _strokeMs(stroke);
        final id = stroke['id'];
        if (len > 0 && id is String) _growing[id] = (t0, len);
        final cmd = {'cmd': 'paintGrow', 'stroke': stroke, 'at': ms - t0};
        if (loading || active == null) {
          _pendingReplay.add(cmd);
        } else {
          viewer?.cmd(cmd);
        }
        break;
      case 'open':
        if (v is Map && v['w'] is String) {
          final m = Anatomy3DMode.values.where((x) => x.name == v['m']).firstOrNull ?? Anatomy3DMode.inline;
          _replayWidget(v['w'] as String, m == Anatomy3DMode.closed ? Anatomy3DMode.inline : m);
        }
        break;
      case 'close':
        if (active != null) close();
        break;
      case 'mode':
        final m = Anatomy3DMode.values.where((x) => x.name == v).firstOrNull;
        if (m != null && m != Anatomy3DMode.closed && active != null) setMode(m);
        break;
      case 'cam':
        break; // interpolated in _replayCamera
      default:
        final cmd = _replayCmd(k, v);
        if (cmd == null) break;
        if (loading || active == null) {
          _pendingReplay.add(cmd);
        } else {
          viewer?.cmd(cmd);
          _notePaint(cmd);
        }
    }
  }

  Map<String, dynamic>? _replayCmd(Object? k, Object? v) {
    switch (k) {
      case 'cmd':
        return v is Map ? Map<String, dynamic>.from(v) : null;
      case 'step':
        return {'cmd': 'step', 'index': (v as num?)?.toInt() ?? 0};
      case 'sel':
        return {'cmd': 'select', 'landmark': v};
      case 'layer':
        return v is Map ? {'cmd': 'layers', ...Map<String, dynamic>.from(v)} : null;
      case 'erase':
        return v is List ? {'cmd': 'paintErase', 'ids': v} : null;
    }
    return null;
  }

  /// Replayed strokes are shown, not saved as the student's own.
  void _notePaint(Map<String, dynamic> cmd) {}

  void _flushReplay() {
    if (_pendingReplay.isEmpty) return;
    final list = List<Map<String, dynamic>>.from(_pendingReplay);
    _pendingReplay.clear();
    for (final c in list) {
      viewer?.cmd(c);
    }
    _lastCamKey = null;
  }

  void _replayWidget(String id, Anatomy3DMode m, {bool reload = false}) {
    final w = _widgets.where((x) => x.id == id).firstOrNull;
    if (w == null) return;
    if (!reload && active?.id == id && mode != Anatomy3DMode.closed) {
      if (mode != m) setMode(m);
      return;
    }
    _lastCamKey = null;
    open(w, as: m);
  }

  void _replayCamera(int ms) {
    final ev = _play;
    final v = viewer;
    if (ev == null || v == null || active == null || loading) return;
    final hold = _holdUntil;
    if (hold != null && DateTime.now().isBefore(hold)) return;
    // Last pose at or before ms, and the next one after it.
    Map<String, dynamic>? a;
    Map<String, dynamic>? b;
    for (var i = _playIdx - 1; i >= 0; i--) {
      if (ev[i]['k'] == 'cam') {
        a = ev[i];
        break;
      }
      if (ev[i]['k'] == 'open') break;
    }
    if (a == null) return;
    for (var i = _playIdx; i < ev.length; i++) {
      if (ev[i]['k'] == 'cam') {
        b = ev[i];
        break;
      }
      if (ev[i]['k'] == 'open' || ev[i]['k'] == 'close') break;
    }
    List<double> pose(Object? p) => (p as List).map((e) => (e as num).toDouble()).toList();
    var p = pose(a['v']);
    if (b != null) {
      final ta = (a['t'] as num).toDouble();
      final tb = (b['t'] as num).toDouble();
      if (tb - ta > 0 && tb - ta < 1500) {
        final f = ((ms - ta) / (tb - ta)).clamp(0.0, 1.0);
        final q = pose(b['v']);
        p = [for (var i = 0; i < p.length && i < q.length; i++) p[i] + (q[i] - p[i]) * f];
      }
    }
    if (p.length < 6) return;
    final key = p.take(6).map((e) => e.toStringAsFixed(3)).join(',');
    if (key == _lastCamKey) return;
    _lastCamKey = key;
    v.cmd({'cmd': 'view', 'camera': p.take(6).toList(), 'ms': 240});
  }

  @override
  void dispose() {
    _disposed = true;
    _paintSaveTimer?.cancel();
    final dir = _cacheDir;
    if (dir != null && _paintSaveTimer != null) _repo.writePaint(dir, _paint);
    _settleTimer?.cancel();
    _warmTimer?.cancel();
    _sub?.cancel();
    viewer?.dispose();
    viewer = null;
    super.dispose();
  }
}
