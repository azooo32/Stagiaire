import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Color, Rect;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/anatomy_3d_repository.dart';
import '../domain/anatomy_3d_models.dart';
import '../viewer/anatomy_viewer_controller.dart';

enum Anatomy3DMode { closed, inline, floating, fullscreen }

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

  /// Anatomical terms are shown in English (the lectures are in English).
  String lang = 'en';

  static const _kUnsupportedPref = 'anatomy3d_no_webgl2_v1';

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

  /// Called when the list of boxes changes (the screen rebuilds its pages).
  VoidCallback? onWidgetsChanged;

  /// Short user-facing message (shown as a SnackBar by the screen).
  void Function(String message)? onMessage;

  bool get hasWidgets => _widgets.isNotEmpty && !unsupported;
  List<Pdf3DWidget> get widgets => _widgets;

  List<Pdf3DWidget> widgetsOnPage(int page) =>
      unsupported ? const [] : (_byPage[page] ?? const []);

  bool isActive(Pdf3DWidget w) => active?.id == w.id && mode != Anatomy3DMode.closed;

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
    } catch (_) {}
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
    final v = ensureViewer();
    final token = ++_loadToken;
    active = w;
    mode = as;
    loading = true;
    error = null;
    tools = const Anatomy3DToolState();
    snapshots.remove(w.id);
    notifyListeners();
    await _ensurePageColor(w);
    if (token != _loadToken || _disposed) return;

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
      if (token == _loadToken) _failOpen('تعذر تحميل النموذج، تحقق من الاتصال');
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
    // Inline takes the colour of the PDF page under the box (no visible
    // background); fullscreen is transparent so the model floats over the
    // PDF; floating follows the app theme.
    final box = active;
    final bg = mode == Anatomy3DMode.fullscreen
        ? 'transparent'
        : mode == Anatomy3DMode.inline && box != null
            ? _hex(inlineBackground(box))
            : null;
    await v.cmd({'cmd': 'ui', 'mode': ui, 'bg': bg});
    await v.cmd({'cmd': 'autoSnapshot', 'on': mode == Anatomy3DMode.inline});
  }

  void setMode(Anatomy3DMode m) {
    if (active == null || m == mode) return;
    if (m == Anatomy3DMode.closed) {
      close();
      return;
    }
    if (m == Anatomy3DMode.fullscreen) _modeBeforeFullscreen = mode;
    mode = m;
    _sendMode();
    notifyListeners();
  }

  // ── Toolbar commands ─────────────────────────────────────────────────────
  void _send(Map<String, dynamic> m) {
    if (active == null) return;
    viewer?.cmd(m);
  }

  void setView(String name) => _send({'cmd': 'view', 'name': name});
  void resetView() => _send({'cmd': 'reset'});
  void toggleLabels() => _send({'cmd': 'labels', 'visible': !tools.labels});
  void toggleAttachments() => _send({'cmd': 'attachments', 'visible': !tools.attachments});
  void toggleRegions() => _send({'cmd': 'regions', 'visible': !tools.regions});
  void toggleXray() => _send({'cmd': 'xray', 'on': !tools.xray});
  void toggleQuiz() => _send({'cmd': 'quiz', 'start': !tools.quiz});
  void stepBy(int delta) => _send({'cmd': 'step', 'delta': delta});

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
        ? Anatomy3DMode.floating
        : _modeBeforeFullscreen);
  }

  void close() {
    _loadToken++;
    active = null;
    mode = Anatomy3DMode.closed;
    loading = false;
    tools = const Anatomy3DToolState();
    snapshots.clear();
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

  @override
  void dispose() {
    _disposed = true;
    _settleTimer?.cancel();
    _warmTimer?.cancel();
    _sub?.cancel();
    viewer?.dispose();
    viewer = null;
    super.dispose();
  }
}
