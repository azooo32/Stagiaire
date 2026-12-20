import '../../../../core/services/security_service.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:pdfx/pdfx.dart';
// pdfrx renders ONLY the visible area of a zoomed page (zoom tiles).
// pdfx stays the source of page sizes + base page images, so the coordinate
// system of saved notes, sounds and lecture recordings is unchanged.
import 'package:pdfrx/pdfrx.dart' as pdfrx;
import 'package:provider/provider.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:path_provider/path_provider.dart';
import 'package:screen_protector/screen_protector.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sfpdf;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:record/record.dart';

import '../../../../core/providers/app_provider.dart';
import '../../../../core/widgets/app_loader.dart';
import '../../data/slide_workspace_repository.dart';
import '../../data/lecture_audio_joiner.dart';
import '../../domain/entities/slide_workspace_models.dart';
import '../../domain/utils/record_throttle.dart';
import '../../../../core/services/pdf_sound_parser.dart';
import '../../../../core/services/pdf_storage_service.dart';
import '../../../../core/services/pdf_annotation_parser.dart';
import '../../../../core/services/image_cache_service.dart';
import '../controllers/slide_workspace_controller.dart';
import '../widgets/workspace_top_toolbar.dart';
import '../widgets/pdf_page_thumbs_panel.dart';
import '../widgets/workspace_object_renderers.dart';
import '../widgets/stagiaire_slide_painters.dart';
import '../widgets/pdf_lecture_painters.dart';
import '../widgets/pdf_lecture_recording_bar.dart';
import '../widgets/lecture_rewind_sheet.dart';
import '../widgets/pdf_study_timer.dart';
import '../widgets/pdf_text_layer.dart';
import '../../../../core/services/capacitive_stylus_service.dart';
import '../../../anatomy_3d/domain/anatomy_3d_models.dart';
import '../../../anatomy_3d/presentation/anatomy_3d_session.dart';
import '../../../anatomy_3d/presentation/anatomy_3d_toolbar.dart';
import '../../../anatomy_3d/presentation/anatomy_overlay_layer.dart';
import '../../../anatomy_3d/presentation/pdf_widget_box.dart';
import '../../../courses/data/course_storage.dart';

class PdfWorkspaceScreen extends StatefulWidget {
  final String stationName;
  final String? stationDbId;
  final WorkspaceSlide pdfSlide;
  final String localPdfPath;

  /// Who may record, move and delete lecture explanations on this PDF.
  /// null = the old rule (admin, owner, manager). A course passes true for
  /// its lecturer, false for students.
  final bool? canManageLectures;

  /// Course PDFs only: a page placed after the last PDF page, inside the
  /// same scroll (practice questions). Gets the page width and the height
  /// of the visible area (so it can fill the screen). When the reader
  /// scrolls down onto it, the view snaps so it fills the screen; dragging
  /// outside its own scrolling part goes back to the PDF pages.
  final Widget Function(
          BuildContext context, double pageWidth, double viewportHeight)?
      trailingBuilder;

  const PdfWorkspaceScreen({
    super.key,
    required this.stationName,
    this.stationDbId,
    required this.pdfSlide,
    required this.localPdfPath,
    this.canManageLectures,
    this.trailingBuilder,
  });

  @override
  State<PdfWorkspaceScreen> createState() => _PdfWorkspaceScreenState();
}

class _PdfWorkspaceScreenState extends State<PdfWorkspaceScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  bool _canManageLectures(AppProvider provider) =>
      widget.canManageLectures ?? provider.isAdminOrOwner;


  late final SlideWorkspaceController controller;
  late final _PdfSlideRepository _pdfRepository;
  final ScrollController _scrollController = ScrollController();
  final TransformationController _transformationController = TransformationController();

  /// The page after the last PDF page (course practice).
  final GlobalKey _trailingKey = GlobalKey();

  /// Last finger movement of a pan: below 0 = towards the end of the PDF.
  double _lastPanDy = 0;

  /// After a downward scroll: if the trailing page is at least a fifth in
  /// view (and not already at the top), slide it up to fill the screen.
  /// Returns true when it took over the end of the scroll.
  bool _snapToTrailing() {
    if (widget.trailingBuilder == null || _isRecordingLecture) return false;
    final box = _trailingKey.currentContext?.findRenderObject() as RenderBox?;
    final view = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || view == null || !box.attached || !view.attached) {
      return false;
    }
    final viewTop = view.localToGlobal(Offset.zero).dy;
    final viewH = view.size.height;
    // The card itself, under its top padding.
    final top = box.localToGlobal(const Offset(0, 18)).dy - viewTop;
    final visible = viewH - top;
    if (top <= 2 || visible < viewH * 0.2) return false;
    final ty = _transformationController.value.getTranslation().y;
    _flingAnimationController
      ..stop()
      ..value = ty;
    _flingAnimationController.animateTo(ty - top,
        duration: const Duration(milliseconds: 320), curve: Curves.easeOutCubic);
    return true;
  }

  late final AnimationController _flingAnimationController;
  final GlobalKey _contentKey = GlobalKey();
  double _lastViewportHeight = 0.0;
  double _lastViewportWidth = 0.0;
  double _lastPageWidth = 0.0;
  final Set<int> _activeStylusPointers = {};

  PdfDocument? _pdfDocument;
  // ── Lazy-Loading Sound Annotations ──────────────────────────────────────
  /// Lightweight metadata (page + rect) — populated at open time via fast scan
  List<PdfSoundAnnotationMeta> _soundAnnotationMetas = [];
  /// annotId -> extracted PdfSoundAnnotation (populated on-demand when user taps)
  final Map<String, PdfSoundAnnotation> _extractedSounds = {};
  /// annotIds currently being extracted (to show loading spinner)
  final Set<String> _extractingSounds = {};
  /// Persistent folder of extracted sound WAVs (survives app restarts / OS temp cleanup).
  String? _soundsDirPath;
  /// Persistent folder of downloaded lecture recordings (separate uploaded audios).
  String? _lecturesDirPath;
  bool _isDownloadingAllLectures = false;
  bool _isLoadingPdf = true;
  int _currentPageIndex = 0;
  final AudioPlayer _audioPlayer = AudioPlayer();
  StreamSubscription? _playerStateSub;
  StreamSubscription? _positionSub;
  StreamSubscription? _durationSub;
  StreamSubscription? _completeSub;

  String? _activeAudioPath;

  /// The active lecture recording plays live from the server (not yet on
  /// the device); it moves to the downloaded file as soon as it is there.
  bool _lectureFromNetwork = false;
  PlayerState _playerState = PlayerState.stopped;
  Duration _currentPosition = Duration.zero;
  Duration _totalDuration = Duration.zero;
  double _playbackSpeed = 1.0;
  bool _isDockedAudioVisible = false;

  // Lecture Recordings
  List<PdfLectureRecording> _lectureRecordings = [];
  PdfLectureRecording? _activeLectureRecording;
  bool _isLecturePillCollapsed = false;
  bool _isSoundPillCollapsed = false;
  bool _isSyncingRecordings = false;

  // Recording Engine (for Admin/Owner)
  final AudioRecorder _audioRecorder = AudioRecorder();
  bool _isRecordingLecture = false;
  bool _isPausedLecture = false;
  Duration _lectureRecordDuration = Duration.zero;
  Stopwatch? _recordStopwatch;
  Timer? _recordTimer;

  // ── Going back in a recording before saving ("رجوع") ──────────────────────
  // The audio is kept as parts: going back closes the current file, and the
  // next "continue" starts a new one. On save the parts are joined (each cut
  // where the lecturer went back) by native code, see LectureAudioJoiner.
  static const RecordConfig _kLectureRecordConfig = RecordConfig(
    // Speech: 64 kbps mono sounds the same as the old default (128 kbps
    // stereo) and is about half the size (~29 MB/hour), so students
    // download less. Old recordings keep their size.
    encoder: AudioEncoder.aacLc,
    bitRate: 64000,
    sampleRate: 44100,
    numChannels: 1,
  );
  final List<LectureRecordingPart> _recordSegments = [];

  /// Lecture time when the current stopwatch started (moves on "رجوع").
  int _recordOffsetMs = 0;

  /// The recorder is writing a file now (running or paused).
  bool _segmentOpen = false;

  /// Lecture time where the open file starts.
  int _segmentStartMs = 0;

  /// Lecture time now: everything recorded (pen, laser, view, 3D) uses it.
  int get _recordNowMs =>
      _recordOffsetMs + (_recordStopwatch?.elapsedMilliseconds ?? 0);
  int _recordingPageNumber = 1;
  double _recordingPosX = 0.0;
  double _recordingPosY = 0.0;
  final Map<int, List<SlideStroke>> _recordingStrokes = {};
  final List<PdfPointerEvent> _recordingPointerEvents = [];
  bool _isSavingLecture = false;
  String? _tempRecordingPath;
  int _lastLaserDotRecordTimeMs = 0;
  Offset? _lastRecordedLaserDotPos;
  int? _lastRecordedLaserPage;

  // ── Viewport Tracking (Recording) ─────────────────────────────────────────
  /// High-frequency throttle timer for viewport events (50ms trailing window)
  Timer? _viewportThrottleTimer;
  int _lastRecordedViewportTimestampMs = 0;
  double _lastRecordedScrollY = 0.0;
  double _lastRecordedScrollX = 0.0;
  double _lastRecordedScale = 1.0;
  /// PDF area size last written into a viewport event of this recording.
  Size? _lastRecordedViewportSize;

  // ── Student Auto-Recenter & Smooth 60fps Gliding ──────────────────────────
  /// True while the student is manually panning/zooming the PDF
  bool _studentIsManualScrolling = false;
  /// Fires 5s after student stops touching → smooth recenter to teacher position
  Timer? _autoRecenterTimer;
  /// In-flight smooth recenter animation controller
  AnimationController? _recenterAnimController;
  Animation<double>? _recenterTransYAnim;
  Animation<double>? _recenterScaleAnim;
  /// Target matrix for smooth 60fps exponential damp / glide during replay
  Matrix4? _targetViewportMatrix;

  // ── Student Screen Interaction Preferences (SharedPreferences) ────────────
  static const _kPrefAnnotations = 'lecture_pref_show_annotations';
  static const _kPrefAutoScroll  = 'lecture_pref_auto_scroll';
  static const _kPrefAutoZoom    = 'lecture_pref_auto_zoom';
  bool _showLectureAnnotations   = true;  // Laser + Strokes (default: true)
  bool _viewportAutoScrollEnabled = false; // Auto-scroll with teacher (DEFAULT: false)
  bool _viewportAutoZoomEnabled   = false; // Auto-zoom with teacher (DEFAULT: false)

  // Live and Replay Laser pointers
  Offset? _liveLaserDot;
  int? _liveLaserPage;
  double _liveLaserScale = 1.0; // size of the dot shown now (live or replay)
  double _currentTrailScale = 1.0; // size of the trail being drawn live
  final List<ActiveLaserTrail> _activeLaserTrails = [];
  List<Offset> _currentDrawingTrail = [];
  int _trailStartTimeMs = 0;
  final Map<String, Offset> _draggedRecordingPositions = {};
  late final AnimationController _laserPulseController;

  // Interactive Stroke Tap to Seek Highlight
  String? _highlightedStrokeId;
  late final AnimationController _strokeHighlightController;

  // Persistent disk cache path
  String? _cacheDirPath;
  // Cache: pageNumber -> rendered Uint8List (base quality, stored on disk)
  final Map<int, Uint8List> _pageCache = {};
  // Cache: pageNumber -> page dimensions (width, height in PDF points)
  final Map<int, Size> _pageSizes = {};
  final Set<int> _renderingPages = {};

  // GlobalKeys for each page widget — used to track which page is visible
  final Map<int, GlobalKey> _pageKeys = {};

  // ── Zoom Limits & Base Resolution ─────────────────────────────────────────
  /// Maximum zoom the student can reach.
  static const double _kMaxZoom = 12.0;
  /// Longest side (pixels) of the base page image kept in RAM / on disk.
  /// Zoomed-in sharpness comes from zoom tiles, not from this image.
  static const double _kBasePageMaxPx = 2000.0;
  /// Upper bound for one zoom tile (pixels). ~36 MB RGBA worst case.
  static const double _kMaxTilePixels = 9000000;

  // ── Zoom Tiles (pdfrx) ────────────────────────────────────────────────────
  /// While zoomed, only the VISIBLE area of each visible page is rendered at
  /// the exact screen resolution and drawn over the base image. Memory stays
  /// ~screen-sized no matter how deep the zoom is.
  pdfrx.PdfDocument? _tileDocument;
  Future<pdfrx.PdfDocument?>? _tileDocumentFuture;
  /// pageNumber (1-indexed) -> rendered tile (rect in PDF points).
  final Map<int, _ZoomTile> _zoomTiles = {};
  /// Keys of the per-page canvas whose local coordinates are PDF points.
  final Map<int, GlobalKey> _pageCanvasKeys = {};
  final GlobalKey _viewportKey = GlobalKey(debugLabel: 'pdf_viewport');
  final List<pdfrx.PdfPageRenderCancellationToken> _tileCancelTokens = [];
  int _tileGeneration = 0;
  Timer? _hiResDebounce;
  Timer? _pageLoadedBatchTimer;
  Timer? _idlePreRenderTimer;
  bool _isPreRendering = false;
  Timer? _idleTextExtractTimer;
  final Set<int> _extractingTextPages = {};
  Uint8List? _cachedPdfBytes;
  Map<int, List<PdfSoundAnnotationMeta>> _soundsByPage = {};
  Map<int, List<SlideStroke>> _lectureStrokesByPage = {};
  final Set<String> _cachingLectureAudioIds = {};
  /// Download progress of each lecture audio being saved (0..1 by bytes,
  /// -1 while the size is unknown). Drives the ring around its button.
  final Map<String, ValueNotifier<double>> _lectureDownloadProgress = {};

  void _rebuildSoundsByPage() {
    final map = <int, List<PdfSoundAnnotationMeta>>{};
    for (final s in _soundAnnotationMetas) {
      map.putIfAbsent(s.pageNumber, () => []).add(s);
    }
    _soundsByPage = map;
  }

  void _rebuildLectureStrokesByPage() {
    final map = <int, List<SlideStroke>>{};
    for (final rec in _lectureRecordings) {
      for (final entry in rec.strokesData.entries) {
        // Apply each recording's own eraser here (final state), so an eraser
        // of one recording never hides strokes of another in the merged view.
        final erased = PdfLecturerNotesPainter.erasedTimes(entry.value);
        map.putIfAbsent(entry.key, () => []).addAll(entry.value.where(
            (s) => PdfLecturerNotesPainter.isVisible(s, erased, null)));
      }
    }
    _lectureStrokesByPage = map;
  }

  // ── Text Extraction (syncfusion_flutter_pdf) ──────────────────────────────
  /// Key: pageNumber (1-indexed). Value: list of TextLine with bounds.
  final Map<int, List<sfpdf.TextLine>> _pageTextLines = {};

  // ── 3D model boxes (docs/anatomy_3d/PLAN.md) ──────────────────────────────
  /// Null on web. Stays empty (no WebView, no UI) for PDFs without boxes.
  Anatomy3DSession? _anatomy3d;

  // ── Study timer ("⋮" menu) & pinch-zoom indicator ────────────────────────
  final PdfStudyTimer _studyTimer = PdfStudyTimer();
  bool _studyTimerRunning = false;
  final ValueNotifier<bool> _zoomIndicatorVisible = ValueNotifier(false);
  Timer? _zoomIndicatorTimer;

  // ── Page flip button & scroll bar (right side) ───────────────────────────
  // Bottom-right corner: a small fixed vertical button (▲ page/total ▼);
  // it never moves, only the number changes. Right edge: a thin track with
  // a purple thumb that follows the scroll and can be dragged up and down.
  // Both show while the user scrolls, fade once the view rests for a
  // moment, and fade at once when the user starts writing. Phones with the
  // pen tool cannot scroll by finger, so there the flip button comes back
  // once the pen has rested (it is the only way to flip pages).
  static const double _kFlipButtonHeight = 88;
  static const Duration _kScrollUiLinger = Duration(milliseconds: 2500);

  /// (how far down the document the view is 0..1, viewport / content 0..1).
  final ValueNotifier<(double, double)> _scrollMetrics =
      ValueNotifier((0.0, 1.0));
  final ValueNotifier<bool> _scrollUiVisible = ValueNotifier(false);
  final ValueNotifier<bool> _penResting = ValueNotifier(true);
  Timer? _scrollUiTimer;
  Timer? _penRestTimer;
  bool _inkDown = false;
  bool _draggingScrollBar = false;
  double _scrollDragFraction = 0;

  // ── Page thumbnails panel (button next to "⋮") ───────────────────────────
  // Small pages in a scrollable column on the right; tap one to go there.
  // A thumbnail is the page image already on disk (shrunk when decoded), or
  // a small render made just for the panel and kept in memory.
  bool _showPageThumbs = false;
  final ScrollController _thumbScroll = ScrollController();
  final Map<int, Future<ImageProvider?>> _thumbJobs = {};

  void _togglePageThumbs() {
    setState(() => _showPageThumbs = !_showPageThumbs);
    if (!_showPageThumbs) return;
    // Open on the current page.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_thumbScroll.hasClients) return;
      final extent = PdfPageThumbsPanel.extentFor(
          PdfPageThumbsPanel.widthFor(context));
      final pos = _thumbScroll.position;
      final target = PdfPageThumbsPanel.topPadding +
          _currentPageIndex * extent -
          (pos.viewportDimension - extent) / 2;
      _thumbScroll.jumpTo(target.clamp(0.0, pos.maxScrollExtent).toDouble());
    });
  }

  Future<ImageProvider?> _thumbFor(int pageNum, int px) =>
      _thumbJobs.putIfAbsent(pageNum, () => _loadThumb(pageNum, px));

  Future<ImageProvider?> _loadThumb(int pageNum, int px) async {
    final dir = _cacheDirPath;
    final doc = _pdfDocument;
    if (dir == null || doc == null) return null;
    try {
      final file = File('$dir/page_$pageNum.jpg');
      if (await file.exists() && await file.length() > 0) {
        return ResizeImage(FileImage(file), width: px);
      }
      final page = await doc.getPage(pageNum);
      try {
        _pageSizes.putIfAbsent(pageNum, () => Size(page.width, page.height));
        final img = await page.render(
          width: px.toDouble(),
          height: px * page.height / page.width,
          format: PdfPageImageFormat.jpeg,
          backgroundColor: '#FFFFFF',
          quality: 80,
        );
        if (img == null || img.bytes.isEmpty) throw StateError('empty');
        return MemoryImage(img.bytes);
      } finally {
        await page.close();
      }
    } catch (e) {
      debugPrint('Thumbnail $pageNum failed: $e');
      _thumbJobs.remove(pageNum); // try again next time it shows
      return null;
    }
  }

  void _showScrollUi() {
    if (_inkDown) return;
    _scrollUiVisible.value = true;
    _scrollUiTimer?.cancel();
    if (_draggingScrollBar) return;
    _scrollUiTimer = Timer(_kScrollUiLinger, () {
      if (mounted) _scrollUiVisible.value = false;
    });
  }

  void _onInkDown() {
    _inkDown = true;
    _scrollUiTimer?.cancel();
    _penRestTimer?.cancel();
    _scrollUiVisible.value = false;
    _penResting.value = false;
  }

  void _onInkUp() {
    if (!_inkDown) return;
    _inkDown = false;
    _penRestTimer?.cancel();
    _penRestTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) _penResting.value = true;
    });
  }

  /// Moves the view so [fraction] of the document (0 top, 1 bottom) is
  /// reached; same scroll the finger does, the page number follows.
  void _scrollToFraction(double fraction) {
    if (_lastViewportHeight <= 0 || _lastPageWidth <= 0) return;
    final m = _transformationController.value;
    final scale = m.getMaxScaleOnAxis();
    final vb = _translationBounds(
        _contentHeight(_lastPageWidth), _lastViewportHeight, scale);
    final t = m.getTranslation();
    final y = vb.max - fraction.clamp(0.0, 1.0) * (vb.max - vb.min);
    _flingAnimationController.stop();
    _transformationController.value = Matrix4.copy(m)
      ..setTranslationRaw(t.x, y, t.z);
  }

  void _onStudyTimerChanged() {
    if (!mounted || _studyTimer.isRunning == _studyTimerRunning) return;
    setState(() => _studyTimerRunning = _studyTimer.isRunning);
  }

  Future<void> _onStudyTimerFinished() async {
    if (!mounted) return;
    final result = await showPdfStudyTimerFinishedDialog(context);
    if (!mounted || result == null) return;
    if (result > 0) {
      _studyTimer.extend(result);
    } else if (await _handleBack() && mounted) {
      Navigator.pop(context);
    }
  }

  /// Shows the zoom % at the bottom for a moment while pinching.
  void _flashZoomIndicator() {
    _zoomIndicatorVisible.value = true;
    _zoomIndicatorTimer?.cancel();
    _zoomIndicatorTimer = Timer(const Duration(milliseconds: 900), () {
      _zoomIndicatorVisible.value = false;
    });
  }

  List<PopupMenuEntry<String>> _buildPdfMenuItems(BuildContext context) {
    final provider = Provider.of<AppProvider>(context, listen: false);
    final isDark = provider.isDarkTheme;
    return [
      // Dark / light mode: closes the menu (its colours are fixed while
      // open) and switches the app theme.
      PopupMenuItem<String>(
        value: 'theme',
        child: PdfMenuThemeTile(
          isDark: isDark,
          onToggle: () {
            Navigator.of(context).pop();
            provider.toggleTheme();
          },
        ),
      ),
      const PopupMenuDivider(height: 1),
      // Row tap: timer settings. Switch: on / off right in the menu.
      PopupMenuItem<String>(
        value: 'timer',
        child: PdfStudyTimerMenuTile(timer: _studyTimer, isDark: isDark),
      ),
    ];
  }

  void _onPdfMenuSelected(String value) {
    if (value == 'theme') {
      Provider.of<AppProvider>(context, listen: false).toggleTheme();
    } else if (value == 'timer') {
      showPdfStudyTimerSheet(context, _studyTimer);
    }
  }

  @override
  void initState() {
    super.initState();
    _studyTimer
      ..onFinished = _onStudyTimerFinished
      ..addListener(_onStudyTimerChanged);
    unawaited(_studyTimer.load());
    CapacitiveStylusService().addListener(_onStylusServiceChanged);
    _preventScreenshot();
    WidgetsBinding.instance.addObserver(this);
    _flingAnimationController = AnimationController.unbounded(vsync: this);
    _flingAnimationController.addListener(_onFlingTick);
    // A fling that ends with the practice page partly in view: fill the
    // screen with it (only when moving towards the end).
    _flingAnimationController.addStatusListener((status) {
      if (status == AnimationStatus.completed && _lastPanDy < 0) {
        _snapToTrailing();
      }
    });
    _transformationController.addListener(_onTransformationChanged);

    _laserPulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat();
    _laserPulseController.addListener(() {
      if (_activeLectureRecording == null && _activeLaserTrails.isNotEmpty) {
        final now = DateTime.now().millisecondsSinceEpoch;
        _activeLaserTrails.removeWhere((t) => t.isExpired(now));
      }
      _smoothFollowViewport();
      if (_liveLaserDot != null || _activeLaserTrails.isNotEmpty || _currentDrawingTrail.isNotEmpty) {
        if (mounted) setState(() {});
      }
    });

    _strokeHighlightController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    _strokeHighlightController.addListener(() {
      if (mounted) setState(() {});
    });

    // Synchronously initialize repository and controller so toolbar is ready on frame 0
    final mainRepository = SupabaseSlideWorkspaceRepository();
    _pdfRepository = _PdfSlideRepository(
      pdfId: widget.pdfSlide.id,
      stationId: widget.stationDbId ?? '',
      mainRepository: mainRepository,
      onLocalStrokesUpdated: (pageNum, strokes) {
        _updatePageStrokesCache(pageNum, strokes);
      },
    );

    controller = SlideWorkspaceController(
      repository: _pdfRepository,
      stationId: widget.pdfSlide.id,
    );
    controller.slides = [widget.pdfSlide];
    controller.selectedTool = WorkspaceTool.pan; // Default tool is PAN (Hand Mode)
    controller.isLoading = false;

    if (!kIsWeb) {
      final anatomy = Anatomy3DSession(
        pdfId: widget.pdfSlide.id,
        dark: Provider.of<AppProvider>(context, listen: false).isDarkTheme,
      );
      anatomy.onWidgetsChanged = () {
        if (mounted) setState(() {});
      };
      anatomy.resolvePageColor = _anatomyPageColor;
      anatomy.onMessage = (message) {
        if (!mounted) return;
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(message,
                textDirection: TextDirection.rtl,
                style: const TextStyle(fontFamily: 'Cairo')),
            duration: const Duration(seconds: 3),
          ),
        );
      };
      _anatomy3d = anatomy;
      controller.addListener(_syncAnatomyPen);
    }

    _initAudioListeners();
    _initWorkspace();
    _loadStudentPrefs(); // Load student interaction preferences from SharedPreferences
  }

  bool get _isDrawingTool =>
      controller.selectedTool == WorkspaceTool.pen ||
      controller.selectedTool == WorkspaceTool.highlighter ||
      controller.selectedTool == WorkspaceTool.eraser ||
      controller.selectedTool == WorkspaceTool.laserDot ||
      controller.selectedTool == WorkspaceTool.laserTrail;

  bool get _phoneDrawingMode =>
      (MediaQuery.sizeOf(context).width < 600 ||
          CapacitiveStylusService().isTouchDrawingMode) &&
      _isDrawingTool;

  bool _isStylus(PointerDeviceKind kind) {
    return kind == PointerDeviceKind.stylus ||
        kind == PointerDeviceKind.invertedStylus;
    // Note: capacitive stylus (touch) is classified separately.
  }

  bool get _customPanEnabled =>
      !_phoneDrawingMode &&
      !(_isDrawingTool && _activeStylusPointers.isNotEmpty);

  void _onFlingTick() {
    if (!_flingAnimationController.isAnimating) return;
    final currentMatrix = _transformationController.value;
    final scale = currentMatrix.getMaxScaleOnAxis();

    final contentHeight = _contentHeight(_lastPageWidth);
    final verticalBounds = _translationBounds(
      contentHeight,
      _lastViewportHeight,
      scale,
    );
    final double newY = _flingAnimationController.value
        .clamp(verticalBounds.min, verticalBounds.max)
        .toDouble();

    final newMatrix = Matrix4.copy(currentMatrix)
      ..setTranslationRaw(
        currentMatrix.getTranslation().x,
        newY,
        currentMatrix.getTranslation().z,
      );

    _transformationController.value = newMatrix;
  }

  void _onTransformationChanged() {
    _anatomy3d?.notePageMoved();
    final matrix = _transformationController.value;
    final scale = matrix.getMaxScaleOnAxis();
    if ((controller.zoom - scale).abs() > 0.02) {
      controller.setZoom(scale.clamp(0.5, _kMaxZoom));
    }

    // Re-render sharp zoom tiles for the visible area once movement settles
    // (zoom AND pan — the visible area changes in both cases).
    _scheduleZoomTiles();

    if (_lastViewportHeight > 0 && _lastViewportWidth > 0) {
      final contentHeight = _contentHeight(_lastPageWidth);
      final horizontalBounds = _translationBounds(
        _contentWidth(_lastPageWidth),
        _lastViewportWidth,
        scale,
      );
      final verticalBounds = _translationBounds(
        contentHeight,
        _lastViewportHeight,
        scale,
      );
      final translation = matrix.getTranslation();
      final targetX = translation.x
          .clamp(horizontalBounds.min, horizontalBounds.max)
          .toDouble();
      final targetY = translation.y
          .clamp(verticalBounds.min, verticalBounds.max)
          .toDouble();

      if ((translation.x - targetX).abs() > 0.01 ||
          (translation.y - targetY).abs() > 0.01) {
        final constrained = Matrix4.copy(matrix)
          ..setTranslationRaw(targetX, targetY, translation.z);
        _transformationController.value = constrained;
        return;
      }

      // Scroll bar + flip button: follow the scroll and show while moving
      // (not while the pen is on the page).
      final range = verticalBounds.max - verticalBounds.min;
      final shown = contentHeight * scale;
      _scrollMetrics.value = (
        range > 0.5
            ? ((verticalBounds.max - translation.y) / range)
                .clamp(0.0, 1.0)
                .toDouble()
            : 0.0,
        shown > 0
            ? (_lastViewportHeight / shown).clamp(0.0, 1.0).toDouble()
            : 1.0,
      );
      _showScrollUi();

      _updateCurrentPageFromTranslation(translation.y, scale);
    }

    _updateDockedAudioState();
    _recordViewportIfNeeded(); // Record viewport position/scale during lecture recording
  }

  void _updateCurrentPageFromTranslation(double translationY, double scale) {
    if (controller.slides.isEmpty || _lastPageWidth <= 0) return;
    final centerY = (-translationY + _lastViewportHeight / 2) / scale;

    const topPad = 8.0;
    const spacing = 12.0;
    double currentY = topPad;
    double bestDistance = double.infinity;
    int bestIndex = _currentPageIndex;

    for (var i = 0; i < controller.slides.length; i++) {
      final pageNum = i + 1;
      final size = _pageSizes[pageNum];
      final pdfW = size?.width ?? 595.0;
      final pdfH = size?.height ?? 842.0;
      final pageHeight = _lastPageWidth * pdfH / pdfW;

      final pageCenterY = currentY + pageHeight / 2;
      final distance = (pageCenterY - centerY).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        bestIndex = i;
      }
      currentY += pageHeight + spacing;
    }

    if (bestIndex != _currentPageIndex) {
      setState(() => _currentPageIndex = bestIndex);
      controller.goToSlide(bestIndex, clearHistory: false);
      _prunePageCache(bestIndex + 1);
      _anatomy3d?.onCurrentPage(bestIndex + 1);
    }
  }

  void _prunePageCache(int currentPage) {
    // Keep a buffer of pages around current page in memory
    const int keepBefore = 8;
    const int keepAfter = 16;
    final keysToRemove = <int>[];
    for (final pageNum in _pageCache.keys) {
      if (pageNum < currentPage - keepBefore || pageNum > currentPage + keepAfter) {
        keysToRemove.add(pageNum);
      }
    }
    for (final k in keysToRemove) {
      _pageCache.remove(k);
      _removeZoomTile(k);
    }
  }

  void _initAudioListeners() {
    _playerStateSub = _audioPlayer.onPlayerStateChanged.listen((state) {
      if (mounted) setState(() => _playerState = state);
    });
    _positionSub = _audioPlayer.onPositionChanged.listen((pos) {
      if (mounted) {
        setState(() => _currentPosition = pos);
        if (_activeLectureRecording != null) {
          _updateLectureReplayAt(pos.inMilliseconds);
        }
      }
    });
    _durationSub = _audioPlayer.onDurationChanged.listen((dur) {
      if (mounted) setState(() => _totalDuration = dur);
    });
    _completeSub = _audioPlayer.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _playerState = PlayerState.stopped;
          _currentPosition = Duration.zero;
          _isDockedAudioVisible = false;
          _isLecturePillCollapsed = false;
          _isSoundPillCollapsed = false;
          _liveLaserDot = null;
          _activeLaserTrails.clear();
          _targetViewportMatrix = null;
          _studentIsManualScrolling = false;
          _autoRecenterTimer?.cancel();
          _recenterAnimController?.stop();
        });
      }
    });
  }

  void _updateLectureReplayAt(int posMs) {
    final rec = _activeLectureRecording;
    if (rec == null) return;

    // 0. The lecture's 3D track (box, camera, steps, layers, 3D pen).
    _anatomy3d?.replayAt(posMs);

    // 1. Replay Laser Dot
    PdfPointerEvent? latestDot;
    for (final e in rec.pointerEvents) {
      if (e.timestampMs <= posMs && e.timestampMs >= posMs - 450) {
        if (e.type == PdfPointerType.dot || e.type == PdfPointerType.dotUp) {
          latestDot = e;
        }
      }
    }

    if (latestDot != null &&
        latestDot.type == PdfPointerType.dot &&
        latestDot.x != null &&
        latestDot.y != null) {
      _liveLaserDot = Offset(latestDot.x!, latestDot.y!);
      _liveLaserPage = latestDot.pageNumber;
      _liveLaserScale = latestDot.laserScale ?? 1.0;
    } else {
      _liveLaserDot = null;
    }

    // 2. Replay Laser Trails
    final trails = <ActiveLaserTrail>[];
    Offset? replayLaserTip;
    int? replayLaserTipPage;
    double replayLaserTipScale = 1.0;

    for (final e in rec.pointerEvents) {
      if (e.type == PdfPointerType.trail &&
          e.points != null &&
          e.points!.length >= 2) {
        final startMs = e.timestampMs;
        final drawDur = (e.drawDurationMs != null && e.drawDurationMs! > 0) ? e.drawDurationMs! : 400;
        final fadeDur = e.durationMs ?? 2000;
        final totalEventDur = drawDur + fadeDur;

        if (posMs >= startMs && posMs <= startMs + totalEventDur) {
          if (posMs < startMs + drawDur) {
            // Actively being drawn live: show progressive points matching drawing speed
            final drawProgress = ((posMs - startMs) / drawDur).clamp(0.0, 1.0);
            final count = (e.points!.length * drawProgress).round().clamp(2, e.points!.length);
            final visiblePts = e.points!.sublist(0, count);

            trails.add(ActiveLaserTrail(
              points: visiblePts,
              startTimeMs: posMs,
              totalDurationMs: fadeDur + 1000,
              pageNumber: e.pageNumber,
              scale: e.laserScale ?? 1.0,
            ));

            replayLaserTip = visiblePts.last;
            replayLaserTipPage = e.pageNumber;
            replayLaserTipScale = e.laserScale ?? 1.0;
          } else {
            // Finished drawing, full trail smoothly fades out over 2000ms
            final finishTimeMs = startMs + drawDur;
            trails.add(ActiveLaserTrail(
              points: e.points!,
              startTimeMs: finishTimeMs,
              totalDurationMs: fadeDur,
              pageNumber: e.pageNumber,
              scale: e.laserScale ?? 1.0,
            ));
          }
        }
      }
    }
    _activeLaserTrails
      ..clear()
      ..addAll(trails);

    if (replayLaserTip != null) {
      _liveLaserDot = replayLaserTip;
      _liveLaserPage = replayLaserTipPage;
      _liveLaserScale = replayLaserTipScale;
    }

    // 3. Apply Viewport (Scroll + Zoom) if student is not manually interacting
    if (!_studentIsManualScrolling) {
      _applyViewportFromTimestamp(posMs, animate: false);
    }
  }

  Future<void> _initWorkspace() async {
    try {
      // 1. Open the PDF Document
      _pdfDocument = await PdfDocument.openFile(widget.localPdfPath);
      final pageCount = _pdfDocument!.pagesCount;

      // 2. Setup Persistent Disk Cache Directory
      final tempDir = await getTemporaryDirectory();
      final cacheDir = Directory('${tempDir.path}/pdf_pages_cache/${widget.pdfSlide.id}');
      if (!await cacheDir.exists()) {
        await cacheDir.create(recursive: true);
      }
      _cacheDirPath = cacheDir.path;

      // 3D boxes: cached JSON first, then Supabase (both async, never blocks
      // the first page). A failed request keeps the cached boxes.
      unawaited(_anatomy3d?.load(cacheDir.path));

      // Persistent sounds folder; wipe it when the PDF file changed (admin update)
      final soundsDir = await PdfStorageService.getPdfSoundsDirectory(widget.pdfSlide.id);
      _soundsDirPath = soundsDir.path;
      final lecturesDir =
          await PdfStorageService.getPdfLecturesDirectory(widget.pdfSlide.id);
      _lecturesDirPath = lecturesDir.path;
      try {
        final stat = await File(widget.localPdfPath).stat();
        final sig = '${stat.size}_${stat.modified.millisecondsSinceEpoch}';
        final sigFile = File('${soundsDir.path}/sig.txt');
        final oldSig = await sigFile.exists() ? await sigFile.readAsString() : null;
        if (oldSig != sig) {
          for (final f in soundsDir.listSync()) {
            if (f is File && f.path.endsWith('.wav')) {
              try { await f.delete(); } catch (_) {}
            }
          }
          await sigFile.writeAsString(sig);
        }
      } catch (_) {}

      // Ensure cache matches the current base resolution (v3 = pixel-capped
      // base; replaces the heavy 3.5x v2 images that caused out-of-memory crashes)
      final cacheVersionFile = File('$_cacheDirPath/cache_version_v3.txt');
      if (!await cacheVersionFile.exists()) {
        try {
          if (await cacheDir.exists()) {
            final entities = cacheDir.listSync();
            for (final entity in entities) {
              final fileName = entity.uri.pathSegments.isNotEmpty
                  ? entity.uri.pathSegments.lastWhere((s) => s.isNotEmpty, orElse: () => '')
                  : '';
              if (fileName.startsWith('page_') && fileName.endsWith('.jpg')) {
                try {
                  entity.deleteSync();
                } catch (_) {}
              }
            }
          }
          await cacheVersionFile.writeAsString('v3_capped');
        } catch (e) {
          debugPrint('Error upgrading PDF cache to hi-res: $e');
        }
      }

      // Fast-load cached page dimensions if available
      final pageSizesFile = File('$_cacheDirPath/page_sizes.json');
      if (await pageSizesFile.exists()) {
        try {
          final jsonStr = await pageSizesFile.readAsString();
          final jsonMap = jsonDecode(jsonStr) as Map<String, dynamic>;
          for (final entry in jsonMap.entries) {
            final pageNum = int.tryParse(entry.key);
            if (pageNum != null && entry.value is Map) {
              final w = ((entry.value['w'] ?? 595) as num).toDouble();
              final h = ((entry.value['h'] ?? 842) as num).toDouble();
              _pageSizes[pageNum] = Size(w, h);
            }
          }
        } catch (_) {}
      }

      // If page 1 size isn't cached yet, fetch page 1 size synchronously to preserve aspect ratio
      if (!_pageSizes.containsKey(1) && pageCount > 0) {
        final p1 = await _pdfDocument!.getPage(1);
        _pageSizes[1] = Size(p1.width, p1.height);
        await p1.close();
      }

      // Fast-load cached sound annotation METADATA (no audio extraction)
      final soundMetaCacheFile = File('$_cacheDirPath/sound_annotations_meta.json');
      if (await soundMetaCacheFile.exists()) {
        try {
          final jsonStr = await soundMetaCacheFile.readAsString();
          final list = jsonDecode(jsonStr) as List;
          _soundAnnotationMetas = list
              .map((item) => PdfSoundAnnotationMeta.fromJson(item as Map<String, dynamic>))
              .where((m) => m.annotId.isNotEmpty)
              .toList();
          _rebuildSoundsByPage();
        } catch (_) {}
      }

      // Fast-load previously extracted sound audios from disk cache
      if (_soundsDirPath != null) {
        for (final meta in _soundAnnotationMetas) {
          final wavPath = '$_soundsDirPath/pdf_sound_${meta.annotId}_p${meta.pageNumber}.wav';
          if (File(wavPath).existsSync()) {
            _extractedSounds[meta.annotId] = PdfSoundAnnotation(
              pageNumber: meta.pageNumber,
              rect: meta.rect,
              tempAudioPath: wavPath,
              sampleRate: 22050,
              bitsPerSample: 16,
              channels: 1,
            );
          }
        }
      }

      // Fast-load cached synchronized lecture recordings if available
      final lectureCacheFile = File('$_cacheDirPath/lecture_recordings.json');
      if (await lectureCacheFile.exists()) {
        try {
          final jsonStr = await lectureCacheFile.readAsString();
          final list = jsonDecode(jsonStr) as List;
          _lectureRecordings = list
              .map((item) => PdfLectureRecording.fromJson(item as Map<String, dynamic>))
              .toList();
          _rebuildLectureStrokesByPage();
        } catch (_) {}
      }

      // Fast-load local drawing annotations from disk cache
      final localSavedAnnotations = await _readLocalSavedAnnotations();

      // Create initial slides with cached strokes instantly
      final dummySlides = <WorkspaceSlide>[];
      for (var i = 1; i <= pageCount; i++) {
        final cachedStrokes = localSavedAnnotations[i] ?? const [];
        dummySlides.add(
          WorkspaceSlide(
            id: '${widget.pdfSlide.id}_page_$i',
            index: i - 1,
            title: 'الصفحة $i',
            subtitle: '',
            imageAsset: '',
            strokes: cachedStrokes,
            questions: const [],
          ),
        );
      }

      // Update Controller with dummy slides and default to PAN/HAND tool
      controller.slides = dummySlides;
      controller.selectedTool = WorkspaceTool.pan; // Default tool is PAN (Hand Mode)
      controller.isLoading = false;

      // Create a GlobalKey for each page
      for (var i = 1; i <= pageCount; i++) {
        _pageKeys[i] = GlobalKey(debugLabel: 'pdf_page_$i');
      }

      // Fast-load only the initial sliding window (pages 1 to 6) from disk cache into RAM
      final initialWindowEnd = math.min(6, pageCount);
      for (var i = 1; i <= initialWindowEnd; i++) {
        final diskFile = File('$_cacheDirPath/page_$i.jpg');
        if (await diskFile.exists()) {
          final bytes = await diskFile.readAsBytes();
          if (bytes.isNotEmpty) {
            _pageCache[i] = bytes;
          }
        }
      }

      // Always start from Page 1 (index 0) for instant 0ms launch
      _currentPageIndex = 0;
      controller.currentIndex = 0;

      // Render Page 1 if not cached
      if (!_pageCache.containsKey(1) && pageCount > 0) {
        await _renderAndCacheSinglePage(1);
      }

      // Dismiss loading screen IMMEDIATELY so PDF displays Page 1 instantly in 0ms
      if (mounted) {
        setState(() {
          _isLoadingPdf = false;
        });
      }

      // Schedule background tasks smoothly without starving the main thread
      _scheduleLazyTextExtraction(1);
      _scheduleIdlePreRender(pageCount);

      // Run background parsing for remaining page sizes, remote annotations & sound AFTER frame renders smoothly
      Future.delayed(const Duration(milliseconds: 300), () {
        if (mounted) {
          _runBackgroundWorkspaceInit(pageCount, _pdfRepository.mainRepository);
        }
      });

    } catch (e) {
      debugPrint('Error initializing PDF workspace: $e');
      if (mounted) {
        setState(() {
          _isLoadingPdf = false;
        });
      }
    }
  }

  Future<Map<int, List<WorkspaceObject>>> _readLocalSavedAnnotations() async {
    if (_cacheDirPath == null) return {};
    final file = File('$_cacheDirPath/saved_annotations.json');
    if (!await file.exists()) return {};
    try {
      final jsonStr = await file.readAsString();
      final jsonMap = jsonDecode(jsonStr) as Map<String, dynamic>;
      final results = <int, List<WorkspaceObject>>{};
      for (final entry in jsonMap.entries) {
        final pageNum = int.tryParse(entry.key);
        if (pageNum != null && entry.value is List) {
          final objects = (entry.value as List)
              .map((item) => WorkspaceObject.fromJson(item as Map<String, dynamic>))
              .where((item) => !(item is SlideStroke && item.audioTimeMs != null))
              .toList();
          results[pageNum] = objects;
        }
      }
      return results;
    } catch (e) {
      return {};
    }
  }

  void _writeLocalSavedAnnotations(Map<int, List<WorkspaceObject>> annotations) {
    if (_cacheDirPath == null) return;
    try {
      final jsonMap = <String, dynamic>{};
      for (final entry in annotations.entries) {
        final cleanList = entry.value
            .where((item) => !(item is SlideStroke && item.audioTimeMs != null))
            .map((o) => o.toJson())
            .toList();
        jsonMap['${entry.key}'] = cleanList;
      }
      File('$_cacheDirPath/saved_annotations.json')
          .writeAsString(jsonEncode(jsonMap))
          .ignore();
    } catch (_) {}
  }

  void _updatePageStrokesCache(int pageNum, List<WorkspaceObject> strokes) async {
    final currentMap = await _readLocalSavedAnnotations();
    currentMap[pageNum] = strokes
        .where((s) => !(s is SlideStroke && s.audioTimeMs != null))
        .toList();
    _writeLocalSavedAnnotations(currentMap);
  }

  Future<void> _runBackgroundWorkspaceInit(int pageCount, SupabaseSlideWorkspaceRepository mainRepository) async {
    try {
      // 1. Fetch remaining page sizes in background & cache them
      bool sizesUpdated = false;
      for (var i = 1; i <= pageCount; i++) {
        if (!_pageSizes.containsKey(i)) {
          final page = await _pdfDocument!.getPage(i);
          _pageSizes[i] = Size(page.width, page.height);
          await page.close();
          sizesUpdated = true;
          await Future.delayed(Duration.zero);
        }
      }
      if (sizesUpdated && _cacheDirPath != null) {
        final sizesMap = {
          for (final entry in _pageSizes.entries)
            '${entry.key}': {'w': entry.value.width, 'h': entry.value.height}
        };
        File('$_cacheDirPath/page_sizes.json').writeAsString(jsonEncode(sizesMap)).ignore();
      }

      // 2. [LAZY LOADING] Quick scan for Sound Annotation metadata (no audio extraction)
      // Only scan if not already cached
      if (_soundAnnotationMetas.isEmpty && _cacheDirPath != null) {
        final metas = await PdfSoundParser.scanAnnotationsOnly(widget.localPdfPath);
        if (metas.isNotEmpty) {
          // Cache the metadata for fast future loads
          final jsonList = metas.map((m) => m.toJson()).toList();
          File('$_cacheDirPath/sound_annotations_meta.json')
              .writeAsString(jsonEncode(jsonList))
              .ignore();
          if (mounted) {
            setState(() {
              _soundAnnotationMetas = metas;
              _rebuildSoundsByPage();
            });
          } else {
            _soundAnnotationMetas = metas;
            _rebuildSoundsByPage();
          }
        }
      }

      final embeddedAnnotations = _cacheDirPath != null
          ? await PdfAnnotationParser.parseEmbeddedAnnotationsWithCache(
              widget.localPdfPath,
              _cacheDirPath!,
            )
          : await PdfAnnotationParser.parseEmbeddedAnnotations(
              widget.localPdfPath,
            );

      // 3. Get user annotations from database & merge with local disk cache
      final remoteSavedAnnotations = await mainRepository.getPdfAnnotations(widget.pdfSlide.id);
      final localSavedAnnotations = await _readLocalSavedAnnotations();

      final mergedSavedAnnotations = <int, List<WorkspaceObject>>{};
      final allPageNums = <int>{...localSavedAnnotations.keys, ...remoteSavedAnnotations.keys};
      for (final p in allPageNums) {
        final localList = localSavedAnnotations[p] ?? const [];
        final remoteList = remoteSavedAnnotations[p] ?? const [];

        final strokeMap = <String, WorkspaceObject>{};
        for (final s in remoteList) {
          if (s is SlideStroke && s.audioTimeMs != null) continue;
          strokeMap[s.id] = s;
        }
        for (final s in localList) {
          if (s is SlideStroke && s.audioTimeMs != null) continue;
          strokeMap[s.id] = s;
        }
        mergedSavedAnnotations[p] = strokeMap.values.toList();
      }

      _writeLocalSavedAnnotations(mergedSavedAnnotations);
      unawaited(mainRepository.purgeLectureStrokesFromUserAnnotations(widget.pdfSlide.id));

      // 4. Merge annotations into controller slides
      final updatedSlides = <WorkspaceSlide>[];
      for (var i = 1; i <= pageCount; i++) {
        final pageEmbedded = embeddedAnnotations[i] ?? const [];
        final pageSaved = mergedSavedAnnotations[i] ?? const [];

        final strokeMap = <String, WorkspaceObject>{};
        for (final s in pageEmbedded) {
          strokeMap[s.id] = s;
        }
        for (final s in pageSaved) {
          strokeMap[s.id] = s;
        }

        updatedSlides.add(
          WorkspaceSlide(
            id: '${widget.pdfSlide.id}_page_$i',
            index: i - 1,
            title: 'الصفحة $i',
            subtitle: '',
            imageAsset: '',
            strokes: strokeMap.values.toList(),
            questions: const [],
          ),
        );
      }

      // Preload user image URLs in background
      final imageUrls = <String>[];
      for (final slide in updatedSlides) {
        for (final obj in slide.strokes) {
          if (obj is ImageObject && obj.imageUrl != null && obj.imageUrl!.isNotEmpty) {
            imageUrls.add(obj.imageUrl!);
          }
        }
        for (final obj in slide.examStrokes) {
          if (obj is ImageObject && obj.imageUrl != null && obj.imageUrl!.isNotEmpty) {
            imageUrls.add(obj.imageUrl!);
          }
        }
      }
      if (imageUrls.isNotEmpty) {
        unawaited(ImageCacheService().preloadUrls(imageUrls));
      }

      bool slidesChanged = false;
      if (controller.slides.length != updatedSlides.length) {
        slidesChanged = true;
      } else {
        for (var i = 0; i < updatedSlides.length; i++) {
          if (controller.slides[i].strokes.length != updatedSlides[i].strokes.length) {
            slidesChanged = true;
            break;
          }
        }
      }

      if (slidesChanged && mounted) {
        setState(() {
          controller.slides = updatedSlides;
        });
      } else {
        controller.slides = updatedSlides;
      }

      // 5. Background sync for lecture recordings metadata (no heavy audio download at startup)
      await _syncLectureRecordingsInBackground(mainRepository);

      // 6. Schedule idle pre-render & lazy text extraction (only executes when user stops scrolling)
      _scheduleIdlePreRender(pageCount);
      _scheduleLazyTextExtraction(_currentPageIndex + 1);

    } catch (e) {
      debugPrint('Error in background PDF workspace init: $e');
    }
  }

  Future<void> _syncLectureRecordingsInBackground(
      SupabaseSlideWorkspaceRepository mainRepository) async {
    if (_cacheDirPath == null || _isSyncingRecordings) return;
    _isSyncingRecordings = true;
    try {
      final fetched =
          await mainRepository.tryGetPdfLectureRecordings(widget.pdfSlide.id);
      // Request failed (offline / timeout): keep the recordings and the downloaded
      // audio as they are. Only a successful empty answer means the admin deleted them.
      if (fetched == null) return;
      final remoteRecordings = fetched;

      final remoteIds = remoteRecordings.map((r) => r.id).toSet();
      final cacheDir = Directory(_lecturesDirPath ?? _cacheDirPath!);

      // Case 1: All lecture recordings deleted remotely by admin
      if (remoteRecordings.isEmpty) {
        bool needsUpdate = _lectureRecordings.isNotEmpty;

        // Cancel active audio if it was a lecture recording
        if (_activeLectureRecording != null) {
          await _cancelAudio();
          needsUpdate = true;
        }

        // Clean up all local cached lecture audio files
        if (await cacheDir.exists()) {
          try {
            final files = cacheDir.listSync();
            for (final f in files) {
              if (f is File &&
                  f.path.contains('lecture_') &&
                  f.path.endsWith('.m4a')) {
                try {
                  await f.delete();
                } catch (_) {}
              }
            }
          } catch (_) {}
        }

        // Overwrite cache file with empty list
        final cacheFile = File('$_cacheDirPath/lecture_recordings.json');
        if (await cacheFile.exists() || needsUpdate) {
          try {
            await cacheFile.writeAsString(jsonEncode([]));
          } catch (_) {}
        }

        if (needsUpdate && mounted) {
          setState(() {
            _lectureRecordings = [];
            _activeLectureRecording = null;
          });
        }
        return;
      }

      // Case 2: Remote recordings exist - reconcile with local cache
      if (_activeLectureRecording != null &&
          !remoteIds.contains(_activeLectureRecording!.id)) {
        await _cancelAudio();
      }

      // Delete orphaned local audio files for recordings no longer on server
      if (await cacheDir.exists()) {
        try {
          final files = cacheDir.listSync();
          for (final f in files) {
            if (f is File &&
                f.path.contains('lecture_') &&
                f.path.endsWith('.m4a')) {
              final filename = f.uri.pathSegments.last;
              final recId =
                  filename.replaceFirst('lecture_', '').replaceAll('.m4a', '');
              if (!remoteIds.contains(recId)) {
                try {
                  await f.delete();
                } catch (_) {}
              }
            }
          }
        } catch (_) {}
      }

      // Reconcile recordings with local cache without downloading heavy audio files eagerly
      final updatedRecordings = <PdfLectureRecording>[];
      for (final rec in remoteRecordings) {
        final localAudioFile = _lectureAudioFile(rec) ??
            File('$_cacheDirPath/lecture_${rec.id}.m4a');
        updatedRecordings.add(
          localAudioFile.existsSync()
              ? rec.copyWith(localAudioPath: localAudioFile.path)
              : rec,
        );
      }

      try {
        final jsonList = updatedRecordings.map((r) => r.toJson()).toList();
        await File('$_cacheDirPath/lecture_recordings.json')
            .writeAsString(jsonEncode(jsonList));
      } catch (_) {}

      if (mounted) {
        final hasChanged =
            _hasLectureRecordingsChanged(_lectureRecordings, updatedRecordings);
        if (hasChanged) {
          setState(() {
            _lectureRecordings = updatedRecordings;
            if (_activeLectureRecording != null) {
              final idx = updatedRecordings
                  .indexWhere((r) => r.id == _activeLectureRecording!.id);
              if (idx != -1) {
                _activeLectureRecording = updatedRecordings[idx];
              } else {
                _activeLectureRecording = null;
              }
            }
          });
          _rebuildLectureStrokesByPage();
        }
      }
    } catch (e) {
      debugPrint('Error syncing lecture recordings in background: $e');
    } finally {
      _isSyncingRecordings = false;
    }
  }

  bool _hasLectureRecordingsChanged(
      List<PdfLectureRecording> current, List<PdfLectureRecording> updated) {
    if (current.length != updated.length) return true;
    final currentMap = {for (final r in current) r.id: r};
    for (final u in updated) {
      final c = currentMap[u.id];
      if (c == null) return true;
      if (c.positionX != u.positionX ||
          c.positionY != u.positionY ||
          c.pageNumber != u.pageNumber ||
          c.localAudioPath != u.localAudioPath ||
          c.audioUrl != u.audioUrl) {
        return true;
      }
    }
    return false;
  }

  /// Full width of the scrollable content: the page plus the 8px padding on
  /// each side. Horizontal bounds must use this, not the page width alone —
  /// otherwise at 100% the page is pushed 8px right (16px gap left, 0 right)
  /// and, zoomed in, the page's right edge can never be scrolled into view.
  double _contentWidth(double pageWidth) => pageWidth + 16.0;

  double _contentHeight(double pageWidth) {
    final box = _contentKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.hasSize == true
        ? box!.size.height
        : _calculateFallbackPdfHeight(pageWidth);
  }

  double _calculateFallbackPdfHeight(double pageWidth) {
    double total = 8.0 + 100.0;
    for (var i = 1; i <= controller.slides.length; i++) {
      final s = _pageSizes[i];
      final h = s != null ? (pageWidth * s.height / s.width) : (pageWidth * 842 / 595);
      total += h + 12.0;
    }
    return total;
  }

  void _scrollToPage(int pageIndex) {
    if (pageIndex < 0 || pageIndex >= controller.slides.length || _lastPageWidth <= 0) return;
    const topPad = 8.0;
    const spacing = 12.0;
    double top = topPad;

    for (var i = 0; i < pageIndex; i++) {
      final pageNum = i + 1;
      final size = _pageSizes[pageNum];
      final pdfW = size?.width ?? 595.0;
      final pdfH = size?.height ?? 842.0;
      final pageHeight = _lastPageWidth * pdfH / pdfW;
      top += pageHeight + spacing;
    }

    final currentScale = _transformationController.value.getMaxScaleOnAxis();
    final targetPageSize = _pageSizes[pageIndex + 1];
    final pdfW = targetPageSize?.width ?? 595.0;
    final pdfH = targetPageSize?.height ?? 842.0;
    final targetPageHeight = _lastPageWidth * pdfH / pdfW;

    final targetY = -(top * currentScale) +
        (_lastViewportHeight - (targetPageHeight * currentScale)) / 2;

    final contentHeight = _contentHeight(_lastPageWidth);
    final verticalBounds = _translationBounds(contentHeight, _lastViewportHeight, currentScale);
    final horizontalBounds = _translationBounds(
        _contentWidth(_lastPageWidth), _lastViewportWidth, currentScale);

    final matrix = _transformationController.value.clone();
    matrix.setTranslationRaw(
      horizontalBounds.center,
      targetY.clamp(verticalBounds.min, verticalBounds.max).toDouble(),
      0,
    );
    _transformationController.value = matrix;
    setState(() {
      _currentPageIndex = pageIndex;
    });
    _anatomy3d?.onCurrentPage(pageIndex + 1);
  }

  Future<Uint8List?> _renderAndCacheSinglePage(int pageNum) async {
    if (_pdfDocument == null || _cacheDirPath == null) return null;
    if (_pageCache.containsKey(pageNum)) return _pageCache[pageNum];
    if (_renderingPages.contains(pageNum)) return null;

    _renderingPages.add(pageNum);
    try {
      final diskFile = File('$_cacheDirPath/page_$pageNum.jpg');
      if (await diskFile.exists()) {
        final bytes = await diskFile.readAsBytes();
        if (bytes.isNotEmpty) {
          if (!_pageSizes.containsKey(pageNum)) {
            final page = await _pdfDocument!.getPage(pageNum);
            _pageSizes[pageNum] = Size(page.width, page.height);
            await page.close();
          }
          _pageCache[pageNum] = bytes;
          return bytes;
        }
      }

      final page = await _pdfDocument!.getPage(pageNum);
      _pageSizes[pageNum] = Size(page.width, page.height);
      // Base image capped by pixels (not a fixed multiplier) to keep RAM low on
      // weak phones and on PDFs with large page sizes. Zoom sharpness comes
      // from zoom tiles rendered over this image.
      final baseScale = _basePxPerPt(Size(page.width, page.height));
      final img = await page.render(
        width: page.width * baseScale,
        height: page.height * baseScale,
        format: PdfPageImageFormat.jpeg,
        backgroundColor: '#FFFFFF',
        quality: 96,
      );
      await page.close();

      if (img != null && img.bytes.isNotEmpty) {
        _pageCache[pageNum] = img.bytes;
        diskFile.writeAsBytes(img.bytes, flush: true).ignore();
        return img.bytes;
      }
    } catch (e) {
      debugPrint('Error rendering page $pageNum: $e');
    } finally {
      _renderingPages.remove(pageNum);
    }
    return null;
  }

  void _scheduleIdlePreRender(int pageCount) {
    _idlePreRenderTimer?.cancel();
    _idlePreRenderTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && !_studentIsManualScrolling && !_isPreRendering) {
        _preRenderRemainingPages(pageCount);
      }
    });
  }

  Future<void> _preRenderRemainingPages(int pageCount) async {
    if (_isPreRendering) return;
    _isPreRendering = true;
    try {
      // Prioritize pages near current viewport first, then outwards
      final order = <int>[];
      for (var d = 1; d <= pageCount; d++) {
        final forward = (_currentPageIndex + 1) + d;
        final backward = (_currentPageIndex + 1) - d;
        if (forward <= pageCount) order.add(forward);
        if (backward >= 1) order.add(backward);
      }
      for (final i in order) {
        if (!mounted || _studentIsManualScrolling) break; // IMMEDIATELY YIELD TO SCROLL GESTURES!
        if (!_pageCache.containsKey(i)) {
          final diskFile = File('$_cacheDirPath/page_$i.jpg');
          if (await diskFile.exists()) {
            // If exists on disk, no need to force render in background loop
            continue;
          }
          await _renderAndCacheSinglePage(i);
          // Coalesce UI updates so multiple page renders don't thrash the main thread
          if (mounted) {
            final isWithinActive = (i >= _currentPageIndex - 1 && i <= _currentPageIndex + 9);
            if (isWithinActive) {
              _schedulePageLoadedRebuild();
            }
          }
          await Future.delayed(const Duration(milliseconds: 120));
        }
      }
    } finally {
      _isPreRendering = false;
    }
  }

  void _schedulePageLoadedRebuild() {
    if (_pageLoadedBatchTimer?.isActive == true) return;
    _pageLoadedBatchTimer = Timer(const Duration(milliseconds: 80), () {
      if (mounted) {
        setState(() {});
      }
    });
  }

  void _ensurePageLoaded(int pageNum) {
    if (!_pageCache.containsKey(pageNum) && !_renderingPages.contains(pageNum)) {
      _renderAndCacheSinglePage(pageNum).then((bytes) {
        if (bytes != null && mounted) {
          final isWithinActive = (pageNum >= _currentPageIndex - 1 && pageNum <= _currentPageIndex + 9);
          if (isWithinActive) {
            _schedulePageLoadedRebuild();
          }
        }
      });
    }
  }

  // ── Zoom Tiles (sharp rendering of the visible area only) ─────────────────

  /// Pixels per PDF point used for the base page image.
  /// Capped by [_kBasePageMaxPx] on the longest side (never above 3.5x).
  double _basePxPerPt(Size pageSize) {
    final longest = math.max(pageSize.width, pageSize.height);
    if (longest <= 0) return 2.0;
    return math.min(3.5, _kBasePageMaxPx / longest);
  }

  /// Opens the PDF once with pdfrx (used for zoom tiles only).
  /// Returns null if pdfrx is unavailable; the base image is then shown alone.
  Future<pdfrx.PdfDocument?> _ensureTileDocument() {
    return _tileDocumentFuture ??= () async {
      try {
        await pdfrx.pdfrxFlutterInitialize();
        final doc = await pdfrx.PdfDocument.openFile(widget.localPdfPath);
        if (!mounted) {
          await doc.dispose();
          return null;
        }
        _tileDocument = doc;
        return doc;
      } catch (e) {
        debugPrint('Zoom tiles: pdfrx open error: $e');
        return null;
      }
    }();
  }

  /// Debounced: re-renders tiles 250 ms after the last zoom / pan movement.
  void _scheduleZoomTiles() {
    _hiResDebounce?.cancel();
    _hiResDebounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) _updateZoomTiles();
    });
  }

  void _cancelTileRenders() {
    for (final token in _tileCancelTokens) {
      try {
        token.cancel();
      } catch (_) {}
    }
    _tileCancelTokens.clear();
  }

  /// Disposes a tile image after the current frame (it may still be painted).
  void _disposeTileLater(_ZoomTile? tile) {
    if (tile == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        tile.image.dispose();
      } catch (_) {}
    });
  }

  /// Removes the tile of [pageNum] (no setState — caller rebuilds if needed).
  void _removeZoomTile(int pageNum) {
    _disposeTileLater(_zoomTiles.remove(pageNum));
  }

  void _clearZoomTiles({bool rebuild = true}) {
    if (_zoomTiles.isEmpty) return;
    final old = _zoomTiles.values.toList();
    _zoomTiles.clear();
    for (final t in old) {
      _disposeTileLater(t);
    }
    if (rebuild && mounted) setState(() {});
  }

  /// Renders, for every page currently on screen, ONLY the visible part at the
  /// exact screen resolution. Pages are rendered one after another (never in
  /// parallel) so peak memory stays about one screen worth of pixels.
  Future<void> _updateZoomTiles() async {
    final gen = ++_tileGeneration;
    _cancelTileRenders();

    if (!mounted || _isLoadingPdf || controller.slides.isEmpty) return;
    final viewportBox =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewportBox == null || !viewportBox.hasSize) return;
    final viewportRect =
        viewportBox.localToGlobal(Offset.zero) & viewportBox.size;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    // 1. Collect visible pages and the screen pixels-per-point for each.
    final jobs = <({int pageNum, Rect rect, double pxPerPt, Size size})>[];
    final first = math.max(1, _currentPageIndex - 1);
    final last = math.min(controller.slides.length, _currentPageIndex + 3);
    final keepPages = <int>{};
    for (var pageNum = first; pageNum <= last; pageNum++) {
      final pageBox = _pageCanvasKeys[pageNum]?.currentContext
          ?.findRenderObject() as RenderBox?;
      final pageSize = _pageSizes[pageNum];
      if (pageBox == null || !pageBox.attached || pageSize == null) continue;

      // Canvas local coordinates == PDF points.
      final pageBounds = Offset.zero & pageSize;
      final a = pageBox.globalToLocal(viewportRect.topLeft);
      final b = pageBox.globalToLocal(viewportRect.bottomRight);
      final visible = Rect.fromPoints(a, b).intersect(pageBounds);
      if (visible.width <= 1 || visible.height <= 1) continue;

      final p0 = pageBox.localToGlobal(Offset.zero);
      final p1 = pageBox.localToGlobal(Offset(pageSize.width, 0));
      final logicalPerPt = (p1.dx - p0.dx) / pageSize.width;
      double pxPerPt = logicalPerPt * dpr;
      if (!pxPerPt.isFinite || pxPerPt <= 0) continue;

      // Base image is already sharp enough at this zoom → no tile needed.
      if (pxPerPt <= _basePxPerPt(pageSize) * 1.1) continue;

      // Small margin so short pans stay sharp before the next re-render.
      final mx = visible.width * 0.10;
      final my = visible.height * 0.10;
      final rect = Rect.fromLTRB(
        visible.left - mx,
        visible.top - my,
        visible.right + mx,
        visible.bottom + my,
      ).intersect(pageBounds);

      // Safety cap on tile pixels (large tablets / huge pages).
      final pixels = rect.width * rect.height * pxPerPt * pxPerPt;
      if (pixels > _kMaxTilePixels) {
        pxPerPt *= math.sqrt(_kMaxTilePixels / pixels);
      }

      keepPages.add(pageNum);
      jobs.add((pageNum: pageNum, rect: rect, pxPerPt: pxPerPt, size: pageSize));
    }

    // 2. Drop tiles that are no longer needed (zoomed out / scrolled away).
    final stale = _zoomTiles.keys.where((p) => !keepPages.contains(p)).toList();
    if (stale.isNotEmpty) {
      for (final p in stale) {
        _removeZoomTile(p);
      }
      if (mounted) setState(() {});
    }
    if (jobs.isEmpty) return;

    final doc = await _ensureTileDocument();
    if (doc == null || gen != _tileGeneration || !mounted) return;

    // 3. Render jobs sequentially; abort as soon as a newer request starts.
    for (final job in jobs) {
      if (gen != _tileGeneration || !mounted) return;
      if (job.pageNum > doc.pages.length) continue;
      final page = doc.pages[job.pageNum - 1];
      final token = page.createCancellationToken();
      _tileCancelTokens.add(token);
      try {
        final s = job.pxPerPt;
        final x = (job.rect.left * s).floor();
        final y = (job.rect.top * s).floor();
        final w = (job.rect.right * s).ceil() - x;
        final h = (job.rect.bottom * s).ceil() - y;
        if (w <= 0 || h <= 0) continue;

        // fullWidth/fullHeight use the pdfx page size so the tile lines up
        // exactly with the base image and with all overlays (notes, sounds).
        final img = await page.render(
          x: x,
          y: y,
          width: w,
          height: h,
          fullWidth: job.size.width * s,
          fullHeight: job.size.height * s,
          backgroundColor: 0xFFFFFFFF,
          // Base images do not include PDF annotations either: embedded
          // annotations are drawn by the app's own overlay layer.
          annotationRenderingMode: pdfrx.PdfAnnotationRenderingMode.none,
          cancellationToken: token,
        );
        if (img == null) continue;
        ui.Image uiImage;
        try {
          uiImage = await img.createImage();
        } finally {
          img.dispose();
        }
        if (gen != _tileGeneration || !mounted) {
          uiImage.dispose();
          return;
        }
        // Exact rect covered by the rendered pixels (in PDF points).
        final tileRect = Rect.fromLTWH(x / s, y / s, w / s, h / s);
        final old = _zoomTiles[job.pageNum];
        setState(() {
          _zoomTiles[job.pageNum] = _ZoomTile(uiImage, tileRect);
        });
        _disposeTileLater(old);
      } catch (e) {
        debugPrint('Zoom tile render error p${job.pageNum}: $e');
      } finally {
        _tileCancelTokens.remove(token);
      }
    }
  }

  @override
  void didHaveMemoryPressure() {
    // Android/iOS is about to run out of memory: free everything rebuildable.
    _cancelTileRenders();
    _tileGeneration++;
    _clearZoomTiles(rebuild: false);
    PaintingBinding.instance.imageCache.clear();
    if (mounted) setState(() {});
  }

  // ── Lazy On-Demand Text Extraction ────────────────────────────────────────

  void _scheduleLazyTextExtraction(int pageNum) {
    if (_pageTextLines.containsKey(pageNum)) return;
    _idleTextExtractTimer?.cancel();
    _idleTextExtractTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted && !_studentIsManualScrolling && !_isDrawingTool) {
        _extractTextForPage(pageNum);
      }
    });
  }

  /// Extracts text lines with bounding rectangles for a SINGLE page on-demand.
  /// Executes only when the user is idle, taking ~25ms and never blocking the UI thread.
  Future<void> _extractTextForPage(int pageNum) async {
    if (_pageTextLines.containsKey(pageNum) || _extractingTextPages.contains(pageNum)) return;
    _extractingTextPages.add(pageNum);
    try {
      _cachedPdfBytes ??= await File(widget.localPdfPath).readAsBytes();
      final sfDoc = sfpdf.PdfDocument(inputBytes: _cachedPdfBytes!);
      if (pageNum <= sfDoc.pages.count) {
        final extractor = sfpdf.PdfTextExtractor(sfDoc);
        final lines = extractor.extractTextLines(
          startPageIndex: pageNum - 1,
          endPageIndex: pageNum - 1,
        );
        if (lines.isNotEmpty && mounted) {
          setState(() {
            _pageTextLines[pageNum] = lines;
          });
        }
      }
      sfDoc.dispose();
    } catch (e) {
      debugPrint('PDF text extraction error for p$pageNum: $e');
    } finally {
      _extractingTextPages.remove(pageNum);
    }
  }

  Future<void> _preventScreenshot() async {
    if (kIsWeb) return;
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        // Delay protection until screen transition animation finishes (400ms)
        // to prevent Android hardware buffer destruction (FLAG_SECURE flicker)
        await Future.delayed(const Duration(milliseconds: 400));
        if (!mounted) return;
        await ScreenProtector.preventScreenshotOn();
        SecurityService.secureActive.value = true;
      }
    } catch (e) {
      debugPrint('Error enabling screenshot protection: $e');
    }
  }

  Future<void> _allowScreenshot() async {
    if (kIsWeb) return;
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        await ScreenProtector.preventScreenshotOff();
        SecurityService.secureActive.value = false;
      }
    } catch (e) {
      debugPrint('Error disabling screenshot protection: $e');
    }
  }

  @override
  void dispose() {
    _studyTimer
      ..onFinished = null
      ..removeListener(_onStudyTimerChanged)
      ..dispose();
    _zoomIndicatorTimer?.cancel();
    _zoomIndicatorVisible.dispose();
    _thumbScroll.dispose();
    _scrollUiTimer?.cancel();
    _penRestTimer?.cancel();
    _scrollMetrics.dispose();
    _scrollUiVisible.dispose();
    _penResting.dispose();
    CapacitiveStylusService().removeListener(_onStylusServiceChanged);
    _allowScreenshot();
    WidgetsBinding.instance.removeObserver(this);
    _transformationController.removeListener(_onTransformationChanged);
    _transformationController.dispose();
    _flingAnimationController.dispose();
    _hiResDebounce?.cancel();         // Cancel any pending zoom tile render
    _tileGeneration++;                // Invalidate in-flight tile renders
    _cancelTileRenders();
    for (final tile in _zoomTiles.values) {
      try {
        tile.image.dispose();
      } catch (_) {}
    }
    _zoomTiles.clear();
    _tileDocument?.dispose();
    _pageLoadedBatchTimer?.cancel();  // Cancel batched page loaded timer
    _idlePreRenderTimer?.cancel();    // Cancel idle pre-render timer
    _idleTextExtractTimer?.cancel();  // Cancel idle text extraction timer
    _cachedPdfBytes = null;
    _viewportThrottleTimer?.cancel(); // Cancel viewport throttle timer
    _autoRecenterTimer?.cancel();     // Cancel auto-recenter timer
    _recenterAnimController?.dispose();
    _recordTimer?.cancel();
    _recordStopwatch?.stop();
    _audioRecorder.dispose();
    _laserPulseController.dispose();
    _strokeHighlightController.dispose();
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _completeSub?.cancel();
    _audioPlayer.dispose();
    _pdfDocument?.close();
    _scrollController.dispose();
    controller.removeListener(_syncAnatomyPen);
    _anatomy3d?.dispose();
    controller.dispose();
    super.dispose();
  }

  void _onStylusServiceChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_isLoadingPdf &&
        (state == AppLifecycleState.paused || state == AppLifecycleState.inactive)) {
      controller.flushPendingSaves();
    }
    if (state == AppLifecycleState.resumed &&
        !_isLoadingPdf &&
        !_isRecordingLecture &&
        !_isSavingLecture) {
      _syncLectureRecordingsInBackground(_pdfRepository.mainRepository);
    }
  }

  Future<bool> _handleBack() async {
    // An open 3D box closes first (fullscreen → previous mode → closed).
    if (_anatomy3d?.handleBack() ?? false) return false;
    if (!_isLoadingPdf) {
      controller.flushPendingSaves();
    }
    if (_isRecordingLecture) {
      await _cancelLectureRecording();
    }
    await _audioPlayer.stop();
    await _allowScreenshot();
    return true;
  }

  void _setZoom(double value) {
    final clamped = value.clamp(0.5, _kMaxZoom);
    controller.setZoom(clamped);
    _transformationController.value = Matrix4.diagonal3Values(clamped, clamped, 1.0);
  }

  PdfSoundAnnotation? get _activeSound {
    if (_activeAudioPath == null) return null;
    try {
      // Search in extracted sounds map (lazy-loaded)
      for (final sound in _extractedSounds.values) {
        if (sound.tempAudioPath == _activeAudioPath) return sound;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  // ── On-Demand Sound Extraction (Lazy Loading) ──────────────────────────────

  /// Called when the user taps a Sound Annotation icon.
  /// If already extracted, plays immediately. Otherwise extracts first, then plays.
  Future<void> _onSoundAnnotationTapped(PdfSoundAnnotationMeta meta) async {
    final existing = _extractedSounds[meta.annotId];
    if (existing != null) {
      await _togglePlayPause(existing.tempAudioPath);
      return;
    }

    // Guard: avoid duplicate extraction
    if (_extractingSounds.contains(meta.annotId)) return;
    if (_soundsDirPath == null) return;

    if (mounted) setState(() => _extractingSounds.add(meta.annotId));

    try {
      final sound = await PdfSoundParser.extractSingleAnnotation(
        pdfPath: widget.localPdfPath,
        annotId: meta.annotId,
        pageNumber: meta.pageNumber,
        rect: meta.rect,
        tempDir: _soundsDirPath!,
      );

      if (sound != null && mounted) {
        setState(() {
          _extractedSounds[meta.annotId] = sound;
          _extractingSounds.remove(meta.annotId);
        });
        await _togglePlayPause(sound.tempAudioPath);
      } else {
        if (mounted) setState(() => _extractingSounds.remove(meta.annotId));
      }
    } catch (e) {
      debugPrint('[SoundAnnotation] Error extracting ${meta.annotId}: $e');
      if (mounted) setState(() => _extractingSounds.remove(meta.annotId));
    }
  }

  double? _getSoundScreenY(PdfSoundAnnotation sound) {
    if (_lastPageWidth <= 0 || _lastViewportHeight <= 0) return null;

    final matrix = _transformationController.value;
    final translationY = matrix.getTranslation().y;
    final scale = matrix.getMaxScaleOnAxis();

    const initialTopPad = 8.0;
    const pageVerticalPadding = 6.0;
    double currentY = initialTopPad;

    for (var i = 0; i < controller.slides.length; i++) {
      final pageNum = i + 1;
      final size = _pageSizes[pageNum];
      final pdfW = size?.width ?? 595.0;
      final pdfH = size?.height ?? 842.0;
      final pageHeight = _lastPageWidth * pdfH / pdfW;

      if (pageNum == sound.pageNumber) {
        final double rectTop = sound.rect.length >= 4 ? sound.rect[3] : 0.0;
        final double soundTopInPdf = (pdfH - rectTop).clamp(0.0, pdfH);
        final double soundTopInPage = soundTopInPdf * (_lastPageWidth / pdfW);
        final double soundYInContent = currentY + pageVerticalPadding + soundTopInPage;
        final double screenY = translationY + soundYInContent * scale;
        return screenY;
      }

      currentY += pageHeight + (pageVerticalPadding * 2);
    }
    return null;
  }

  bool _isSoundScrolledOff(PdfSoundAnnotation sound) {
    final screenY = _getSoundScreenY(sound);
    if (screenY == null) return false;
    return screenY < 24.0;
  }

  double? _getLectureScreenY(PdfLectureRecording rec) {
    if (_lastPageWidth <= 0 || _lastViewportHeight <= 0) return null;

    final matrix = _transformationController.value;
    final translationY = matrix.getTranslation().y;
    final scale = matrix.getMaxScaleOnAxis();

    const initialTopPad = 8.0;
    const pageVerticalPadding = 6.0;
    double currentY = initialTopPad;

    for (var i = 0; i < controller.slides.length; i++) {
      final pageNum = i + 1;
      final size = _pageSizes[pageNum];
      final pdfW = size?.width ?? 595.0;
      final pdfH = size?.height ?? 842.0;
      final pageHeight = _lastPageWidth * pdfH / pdfW;

      if (pageNum == rec.pageNumber) {
        final double soundTopInPage = rec.positionY * (_lastPageWidth / pdfW);
        final double soundYInContent = currentY + pageVerticalPadding + soundTopInPage;
        final double screenY = translationY + soundYInContent * scale;
        return screenY;
      }

      currentY += pageHeight + (pageVerticalPadding * 2);
    }
    return null;
  }

  bool _isLectureScrolledOff(PdfLectureRecording rec) {
    final screenY = _getLectureScreenY(rec);
    if (screenY == null) return false;
    return screenY < 24.0;
  }

  void _updateDockedAudioState() {
    if (_activeLectureRecording != null) {
      final shouldDock = _isLectureScrolledOff(_activeLectureRecording!);
      if (shouldDock != _isDockedAudioVisible) {
        setState(() => _isDockedAudioVisible = shouldDock);
      }
      return;
    }

    final sound = _activeSound;
    if (sound == null) {
      if (_isDockedAudioVisible) {
        setState(() => _isDockedAudioVisible = false);
      }
      return;
    }

    final shouldDock = _isSoundScrolledOff(sound);
    if (shouldDock != _isDockedAudioVisible) {
      setState(() => _isDockedAudioVisible = shouldDock);
    }
  }

  Future<void> _cancelAudio() async {
    try {
      await _audioPlayer.stop();
    } catch (e) {
      debugPrint('Error stopping audio: $e');
    }
    if (mounted) {
      setState(() {
        _activeAudioPath = null;
        _activeLectureRecording = null;
        _anatomy3d?.setReplayTrack(null);
        _isDockedAudioVisible = false;
        _isLecturePillCollapsed = false;
        _isSoundPillCollapsed = false;
        _playerState = PlayerState.stopped;
        _currentPosition = Duration.zero;
        _totalDuration = Duration.zero;
        _liveLaserDot = null;
        _activeLaserTrails.clear();
        _targetViewportMatrix = null;
        _studentIsManualScrolling = false;
        _autoRecenterTimer?.cancel();
        _recenterAnimController?.stop();
      });
    }
  }

  Future<void> _togglePlayPause(String audioPath) async {
    try {
      // A sound that already ended was released by the player: replay it
      // from the start like a new one (resume() would play nothing).
      final ended = _playerState != PlayerState.playing &&
          _playerState != PlayerState.paused;
      if (_activeAudioPath != audioPath || ended) {
        _activeAudioPath = audioPath;
        _lectureFromNetwork = false; // the player now holds a PDF sound
        _isSoundPillCollapsed = false;
        _currentPosition = Duration.zero;
        _totalDuration = Duration.zero;
        await _audioPlayer.stop();
        await _audioPlayer.setPlaybackRate(_playbackSpeed);
        await _audioPlayer.play(DeviceFileSource(audioPath));
        if (mounted) {
          final sound = _activeSound;
          _isDockedAudioVisible = sound != null && _isSoundScrolledOff(sound);
          setState(() {});
        }
        return;
      }

      if (_playerState == PlayerState.playing) {
        await _audioPlayer.pause();
      } else {
        await _audioPlayer.resume();
      }
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('Error toggling audio play/pause: $e');
    }
  }

  void _togglePlaybackSpeed() {
    final speeds = [1.0, 1.25, 1.5, 2.0];
    final currentIndex = speeds.indexOf(_playbackSpeed);
    final nextIndex = (currentIndex + 1) % speeds.length;
    _playbackSpeed = speeds[nextIndex];
    _audioPlayer.setPlaybackRate(_playbackSpeed);
    if (mounted) setState(() {});
  }

  String _formatRemainingTime(Duration current, Duration total) {
    if (total <= Duration.zero) return '-00:00';
    final remaining = total - current;
    final displayDur = remaining.isNegative ? Duration.zero : remaining;
    final seconds = (displayDur.inSeconds % 60).toString().padLeft(2, '0');
    final minutes = (displayDur.inMinutes % 60).toString().padLeft(2, '0');
    return '-$minutes:$seconds';
  }

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ── Student Preferences (SharedPreferences) ───────────────────────────────
  // ═══════════════════════════════════════════════════════════════════════════

  Future<void> _loadStudentPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _showLectureAnnotations   = prefs.getBool(_kPrefAnnotations) ?? true;
        _viewportAutoScrollEnabled = prefs.getBool(_kPrefAutoScroll)  ?? false;
        _viewportAutoZoomEnabled   = prefs.getBool(_kPrefAutoZoom)    ?? false;
      });
    } catch (e) {
      debugPrint('Error loading student prefs: $e');
    }
  }

  Future<void> _saveStudentPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kPrefAnnotations, _showLectureAnnotations);
      await prefs.setBool(_kPrefAutoScroll,  _viewportAutoScrollEnabled);
      await prefs.setBool(_kPrefAutoZoom,    _viewportAutoZoomEnabled);
    } catch (e) {
      debugPrint('Error saving student prefs: $e');
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ── Viewport Recording (Teacher) ──────────────────────────────────────────
  // ═══════════════════════════════════════════════════════════════════════════

  /// Called from _onTransformationChanged when recording is active.
  /// Throttled to 50ms with trailing window so the exact final position is saved.
  void _recordViewportIfNeeded() {
    if (!_isRecordingLecture || _isPausedLecture) return;

    final matrix = _transformationController.value;
    final currentScale = matrix.getMaxScaleOnAxis();
    final currentTrans = matrix.getTranslation();
    final currentY = currentTrans.y;
    final currentX = currentTrans.x;

    // Only record if scroll or scale changed meaningfully
    final scrollChanged = (currentY - _lastRecordedScrollY).abs() > 1.0 ||
                          (currentX - _lastRecordedScrollX).abs() > 1.0;
    final scaleChanged  = (currentScale - _lastRecordedScale).abs() > 0.01;
    if (!scrollChanged && !scaleChanged) return;

    final nowMs = _recordNowMs;
    // 50ms throttle for high-frequency, silky recording
    if (tooSoonToRecord(nowMs, _lastRecordedViewportTimestampMs, 50)) {
      _viewportThrottleTimer?.cancel();
      _viewportThrottleTimer = Timer(const Duration(milliseconds: 50), () {
        if (!_isRecordingLecture || !mounted) return;
        _saveCurrentViewportEvent();
      });
      return;
    }

    _saveCurrentViewportEvent();
  }

  void _saveCurrentViewportEvent() {
    final m = _transformationController.value;
    final sc = m.getMaxScaleOnAxis();
    final ty = m.getTranslation().y;
    final tx = m.getTranslation().x;
    final nowMs = _recordNowMs;

    _lastRecordedViewportTimestampMs = nowMs;
    _lastRecordedScrollY = ty;
    _lastRecordedScrollX = tx;
    _lastRecordedScale   = sc;

    final anchor = _viewportAnchorOf(m);
    final size = Size(_lastViewportWidth, _lastViewportHeight);
    final writeSize = size.width > 0 && size != _lastRecordedViewportSize;
    if (writeSize) _lastRecordedViewportSize = size;
    _recordingPointerEvents.add(
      PdfPointerEvent(
        timestampMs: nowMs,
        pageNumber: _recordingPageNumber,
        type: PdfPointerType.viewport,
        // Raw pixels: kept for app versions without anchor support.
        x: tx,
        y: ty,
        scale: sc,
        anchorPage: anchor?.page,
        anchorX: anchor?.x,
        anchorY: anchor?.y,
        visibleW: anchor?.visibleW,
        visibleH: anchor?.visibleH,
        screenW: writeSize ? size.width : null,
        screenH: writeSize ? size.height : null,
      ),
    );
  }

  // ── Screen-independent viewport (same spot on every screen size) ─────────
  // Content layout at scale 1: 8px top/left padding, then each page wrapped
  // in 6px top + 6px bottom padding, page width = _lastPageWidth.

  double _pageHeightAt(int pageNum, double pageWidth) {
    final size = _pageSizes[pageNum];
    final pdfW = size?.width ?? 595.0;
    final pdfH = size?.height ?? 842.0;
    return pageWidth * pdfH / pdfW;
  }

  /// What the lecturer sees, relative to the PDF: the page under the screen
  /// centre, that centre as fractions of the page, and the visible size in
  /// page-widths. Null when the layout is not measured yet.
  ({int page, double x, double y, double visibleW, double visibleH})?
      _viewportAnchorOf(Matrix4 m) {
    final pw = _lastPageWidth;
    final vwPx = _lastViewportWidth;
    final vhPx = _lastViewportHeight;
    final pages = controller.slides.length;
    final sc = m.getMaxScaleOnAxis();
    if (pw <= 0 || vwPx <= 0 || vhPx <= 0 || pages == 0 || sc <= 0) {
      return null;
    }
    final t = m.getTranslation();
    final centerX = (vwPx / 2 - t.x) / sc;
    final centerY = (vhPx / 2 - t.y) / sc;

    var top = 8.0;
    for (var p = 1; p <= pages; p++) {
      final h = _pageHeightAt(p, pw);
      if (centerY < top + h + 12.0 || p == pages) {
        return (
          page: p,
          x: (centerX - 8.0) / pw,
          y: (centerY - top - 6.0) / h,
          visibleW: vwPx / sc / pw,
          visibleH: vhPx / sc / pw,
        );
      }
      top += h + 12.0;
    }
    return null;
  }

  /// Content point (scale 1) of [page] at fractions [fx], [fy] on THIS screen.
  Offset? _contentPointOf(int page, double fx, double fy) {
    final pw = _lastPageWidth;
    if (pw <= 0 || page < 1 || page > controller.slides.length) return null;
    var top = 8.0;
    for (var p = 1; p < page; p++) {
      top += _pageHeightAt(p, pw) + 12.0;
    }
    return Offset(8.0 + fx * pw, top + 6.0 + fy * _pageHeightAt(page, pw));
  }

  /// Converts the lecturer's anchor (interpolated between [a] and [b] by [t])
  /// to this screen: the zoom that fits the lecturer's whole visible area,
  /// centred on the same point of the page. Same screen -> identical matrix.
  /// [fixedScale]: student turned auto-zoom off -> keep their zoom, only
  /// centre the lecturer's point.
  ({double x, double y, double scale})? _anchoredViewport(
      PdfPointerEvent a, PdfPointerEvent? b, double t,
      {double? fixedScale}) {
    final pa = _contentPointOf(a.anchorPage!, a.anchorX!, a.anchorY!);
    if (pa == null) return null;
    var center = pa;
    var visW = a.visibleW!;
    var visH = a.visibleH!;
    var lecturerSc = a.scale ?? 1.0;
    if (b != null && t > 0) {
      final pb = _contentPointOf(b.anchorPage!, b.anchorX!, b.anchorY!);
      if (pb != null) {
        center = Offset.lerp(pa, pb, t)!;
        visW += (b.visibleW! - visW) * t;
        visH += (b.visibleH! - visH) * t;
        lecturerSc += ((b.scale ?? 1.0) - lecturerSc) * t;
      }
    }

    final pw = _lastPageWidth;
    final w = _lastViewportWidth;
    final h = _lastViewportHeight;
    if (w <= 0 || h <= 0) return null;

    // Largest zoom that still shows everything the lecturer saw.
    var sc = math.min(w / (visW * pw), h / (visH * pw));
    // Never zoom out past "page fits the width" unless the lecturer did.
    final floor = math.min(1.0, lecturerSc).clamp(0.5, 1.0).toDouble();
    sc = sc.clamp(floor, _kMaxZoom).toDouble();
    // Lecturer not zoomed + slightly different screen shape: stay at 1.
    if (lecturerSc <= 1.02 && (sc - 1.0).abs() < 0.04) sc = 1.0;
    if (fixedScale != null && fixedScale > 0) sc = fixedScale;

    final hb = _translationBounds(_contentWidth(pw), w, sc);
    final vb = _translationBounds(_contentHeight(pw), h, sc);
    return (
      x: (w / 2 - center.dx * sc).clamp(hb.min, hb.max).toDouble(),
      y: (h / 2 - center.dy * sc).clamp(vb.min, vb.max).toDouble(),
      scale: sc,
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ── Viewport Application (Student Playback) ───────────────────────────────
  // ═══════════════════════════════════════════════════════════════════════════

  /// Computes continuous linearly-interpolated viewport position for [posMs].
  /// Prevents choppy discrete jumps and smoothly glides without lag.
  void _applyViewportFromTimestamp(int posMs, {bool animate = false}) {
    final rec = _activeLectureRecording;
    if (rec == null) return;
    if (!_viewportAutoScrollEnabled && !_viewportAutoZoomEnabled) return;
    if (rec.pointerEvents.isEmpty) return;

    // Filter valid viewport events with non-null coordinates
    final viewportEvents = rec.pointerEvents
        .where((e) => e.type == PdfPointerType.viewport && e.y != null)
        .toList();
    if (viewportEvents.isEmpty) return;

    PdfPointerEvent? prevEvent;
    PdfPointerEvent? nextEvent;

    for (final e in viewportEvents) {
      if (e.timestampMs <= posMs) {
        if (prevEvent == null || e.timestampMs > prevEvent.timestampMs) {
          prevEvent = e;
        }
      } else {
        if (nextEvent == null || e.timestampMs < nextEvent.timestampMs) {
          nextEvent = e;
        }
      }
    }

    // a = event to show, b = next event to glide towards (t = 0..1 between).
    final PdfPointerEvent a;
    PdfPointerEvent? b;
    var t = 0.0;
    if (prevEvent != null && nextEvent != null) {
      a = prevEvent;
      final dt = nextEvent.timestampMs - prevEvent.timestampMs;
      if (dt > 0 && dt <= 800) {
        b = nextEvent;
        t = ((posMs - prevEvent.timestampMs) / dt).clamp(0.0, 1.0);
      }
    } else if (prevEvent != null) {
      a = prevEvent;
    } else if (nextEvent != null) {
      a = nextEvent;
    } else {
      return;
    }

    double targetY;
    double targetX;
    double targetSc;

    // New recordings: page-relative anchor, fitted to THIS screen.
    final anchored = a.hasViewportAnchor && (b == null || b.hasViewportAnchor)
        ? _anchoredViewport(a, b, t,
            fixedScale: _viewportAutoZoomEnabled
                ? null
                : _transformationController.value.getMaxScaleOnAxis())
        : null;
    if (anchored != null) {
      targetX = anchored.x;
      targetY = anchored.y;
      targetSc = anchored.scale;
    } else if (b != null) {
      // Old recordings: raw pixels of the recording device.
      targetY = a.y! + (b.y! - a.y!) * t;
      targetX = (a.x ?? 0.0) + ((b.x ?? 0.0) - (a.x ?? 0.0)) * t;
      final sc1 = a.scale ?? 1.0;
      final sc2 = b.scale ?? 1.0;
      targetSc = sc1 + (sc2 - sc1) * t;
    } else {
      targetY = a.y!;
      targetX = a.x ?? 0.0;
      targetSc = a.scale ?? 1.0;
    }

    final currentMatrix = _transformationController.value;
    final currentSc = currentMatrix.getMaxScaleOnAxis();
    final currentTrans = currentMatrix.getTranslation();

    final applyScale = _viewportAutoZoomEnabled;
    final toSc = applyScale ? targetSc : currentSc;
    final toY = _viewportAutoScrollEnabled ? targetY : currentTrans.y;
    final toX = _viewportAutoScrollEnabled ? targetX : currentTrans.x;

    if (!animate) {
      final targetMat = Matrix4.diagonal3Values(toSc, toSc, 1.0)
        ..setTranslationRaw(toX, toY, 0);

      // If user performed a large seek (> 300px), snap immediately
      final diffY = (toY - currentTrans.y).abs();
      if (diffY > 300) {
        _transformationController.value = targetMat;
      }
      _targetViewportMatrix = targetMat;
    } else {
      // Smooth 500ms animation (auto-recenter after student interaction)
      _recenterAnimController?.stop();
      _recenterAnimController?.dispose();
      _recenterAnimController = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 500),
      );

      _recenterScaleAnim = Tween<double>(begin: currentSc, end: toSc)
          .animate(CurvedAnimation(parent: _recenterAnimController!, curve: Curves.easeOutCubic));
      _recenterTransYAnim = Tween<double>(begin: currentTrans.y, end: toY)
          .animate(CurvedAnimation(parent: _recenterAnimController!, curve: Curves.easeOutCubic));
      final transXAnim = Tween<double>(begin: currentTrans.x, end: toX)
          .animate(CurvedAnimation(parent: _recenterAnimController!, curve: Curves.easeOutCubic));

      _recenterAnimController!.addListener(() {
        if (!mounted) return;
        final sc = _recenterScaleAnim!.value;
        final ty = _recenterTransYAnim!.value;
        final tx = transXAnim.value;
        final m = Matrix4.diagonal3Values(sc, sc, 1.0)
          ..setTranslationRaw(tx, ty, 0);
        _transformationController.value = m;
        _targetViewportMatrix = m;
      });

      _recenterAnimController!.forward();
    }
  }

  /// Called every 16ms (60 FPS) from _laserPulseController to smoothly glide
  /// the transformationController towards _targetViewportMatrix without choppiness.
  void _smoothFollowViewport() {
    if (_playerState != PlayerState.playing ||
        _activeLectureRecording == null ||
        _studentIsManualScrolling ||
        (!_viewportAutoScrollEnabled && !_viewportAutoZoomEnabled)) {
      return;
    }
    final target = _targetViewportMatrix;
    if (target == null) return;
    final current = _transformationController.value;

    final curTrans = current.getTranslation();
    final tgtTrans = target.getTranslation();
    final curSc = current.getMaxScaleOnAxis();
    final tgtSc = target.getMaxScaleOnAxis();

    final diffY = (tgtTrans.y - curTrans.y).abs();
    final diffX = (tgtTrans.x - curTrans.x).abs();
    final diffSc = (tgtSc - curSc).abs();

    if (diffY < 0.2 && diffX < 0.2 && diffSc < 0.002) {
      return;
    }

    const factor = 0.25;
    final newY = curTrans.y + (tgtTrans.y - curTrans.y) * factor;
    final newX = curTrans.x + (tgtTrans.x - curTrans.x) * factor;
    final newSc = curSc + (tgtSc - curSc) * factor;

    _transformationController.value = Matrix4.diagonal3Values(newSc, newSc, 1.0)
      ..setTranslationRaw(newX, newY, 0);
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ── Auto-Recenter (Student manual scroll → 5s timer → smooth return) ─────
  // ═══════════════════════════════════════════════════════════════════════════

  void _onStudentManualScrollStarted() {
    _studentIsManualScrolling = true;
    _idlePreRenderTimer?.cancel();
    _idleTextExtractTimer?.cancel();
    // Cancel any in-flight recenter animation
    _recenterAnimController?.stop();
    // Reset the 5-second timer
    _autoRecenterTimer?.cancel();
    _autoRecenterTimer = Timer(const Duration(seconds: 5), _onAutoRecenterTimerFired);
  }

  void _onStudentManualScrollEnded() {
    _studentIsManualScrolling = false;
    _scheduleLazyTextExtraction(_currentPageIndex + 1);
    if (_pdfDocument != null) {
      _scheduleIdlePreRender(_pdfDocument!.pagesCount);
    }
    // Re-arm the timer from the moment touch lifted
    _autoRecenterTimer?.cancel();
    _autoRecenterTimer = Timer(const Duration(seconds: 5), _onAutoRecenterTimerFired);
  }

  /// A tap that starts or moves the lecture (play, resume, seek to a stroke)
  /// is not the student scrolling: its touch must not start the 5-second
  /// pause, so the lecture is followed at once.
  void _followLectureNow() {
    _studentIsManualScrolling = false;
    _autoRecenterTimer?.cancel();
    _recenterAnimController?.stop();
  }

  void _onAutoRecenterTimerFired() {
    if (!mounted) return;
    _studentIsManualScrolling = false;
    // Only recenter if audio is currently playing
    if (_playerState == PlayerState.playing && _activeLectureRecording != null) {
      _applyViewportFromTimestamp(_currentPosition.inMilliseconds, animate: true);
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // ── Screen Interactions Menu (Modal Bottom Sheet) ─────────────────────────
  // ═══════════════════════════════════════════════════════════════════════════

  void _showScreenInteractionsMenu() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setSheetState) {
          return Container(
            decoration: const BoxDecoration(
              color: Color(0xFF242038),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(
                top: BorderSide(color: Color(0xFF7C5CFC), width: 1.5),
                left: BorderSide(color: Color(0xFF7C5CFC), width: 1.5),
                right: BorderSide(color: Color(0xFF7C5CFC), width: 1.5),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black54,
                  blurRadius: 20,
                  offset: Offset(0, -4),
                ),
              ],
            ),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: SafeArea(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 16),
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF7C5CFC).withValues(alpha: 0.2),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.tune_rounded,
                            color: Color(0xFF7C5CFC),
                            size: 22,
                          ),
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'تفاعلات الشاشة',
                                style: TextStyle(
                                  fontFamily: 'Cairo',
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                              ),
                              Text(
                                'التحكم في حركة الشاشة وتأثيرات الشرح أثناء الاستماع',
                                style: TextStyle(
                                  fontFamily: 'Cairo',
                                  fontSize: 12,
                                  color: Colors.white60,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: const Icon(Icons.close_rounded, color: Colors.white54, size: 20),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const Divider(color: Colors.white12, height: 1),
                    const SizedBox(height: 10),
                    // Option 1: Doctor Notes & Laser Pointer
                    _buildScreenInteractionTile(
                      icon: Icons.draw_rounded,
                      title: 'ملاحظات الدكتور ومؤشر الليزر',
                      subtitle: 'إظهار خطوط الشرح وبقعة الليزر المتزامنة',
                      value: _showLectureAnnotations,
                      onChanged: (val) {
                        setState(() => _showLectureAnnotations = val);
                        setSheetState(() {});
                        _saveStudentPrefs();
                      },
                    ),
                    // Option 2: Auto Scroll
                    _buildScreenInteractionTile(
                      icon: Icons.swap_vert_rounded,
                      title: 'التمرير التلقائي (Scroll)',
                      subtitle: 'متابعة حركة الشاشة الرأسية مع شرح الدكتور',
                      value: _viewportAutoScrollEnabled,
                      onChanged: (val) {
                        setState(() => _viewportAutoScrollEnabled = val);
                        setSheetState(() {});
                        _saveStudentPrefs();
                      },
                    ),
                    // Option 3: Auto Zoom
                    _buildScreenInteractionTile(
                      icon: Icons.zoom_in_rounded,
                      title: 'التكبير التلقائي (Zoom)',
                      subtitle: 'ضبط نسبة التكبير والتركيز تلقائياً مع الشرح',
                      value: _viewportAutoZoomEnabled,
                      onChanged: (val) {
                        setState(() => _viewportAutoZoomEnabled = val);
                        setSheetState(() {});
                        _saveStudentPrefs();
                      },
                    ),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildScreenInteractionTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: value
                  ? const Color(0xFF7C5CFC).withValues(alpha: 0.2)
                  : Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              icon,
              color: value ? const Color(0xFF7C5CFC) : Colors.white54,
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 11,
                    color: Colors.white54,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: value,
            onChanged: onChanged,
            activeThumbColor: const Color(0xFF7C5CFC),
            activeTrackColor: const Color(0xFF7C5CFC).withValues(alpha: 0.4),
            inactiveThumbColor: Colors.white54,
            inactiveTrackColor: Colors.white12,
          ),
        ],
      ),
    );
  }

  Future<void> _playLectureRecording(PdfLectureRecording rec, {int initialPositionMs = 0}) async {
    try {
      final directFile = _lectureAudioFile(rec);
      final cachedPath =
          directFile?.existsSync() == true ? directFile!.path : null;
      final localOk = rec.localAudioPath != null &&
          File(rec.localAudioPath!).existsSync();
      var audioSourcePath =
          localOk ? rec.localAudioPath! : (cachedPath ?? rec.audioUrl);
      // Course recordings are private: their stored path becomes a
      // short-lived signed URL here.
      if (CourseStorage.isCoursePath(audioSourcePath)) {
        audioSourcePath = await CourseStorage.resolveReadUrl(audioSourcePath);
      }

      if (audioSourcePath.isEmpty) return;

      _activeAudioPath = null;
      _activeLectureRecording = rec;
      _followLectureNow();
      unawaited(_loadLecture3DTrack(rec));
      _isLecturePillCollapsed = false;
      _currentPosition = Duration(milliseconds: initialPositionMs);
      _totalDuration = Duration(milliseconds: rec.durationMs);

      await _audioPlayer.stop();
      await _audioPlayer.setPlaybackRate(_playbackSpeed);

      _lectureFromNetwork = audioSourcePath.startsWith('http://') ||
          audioSourcePath.startsWith('https://');
      if (_lectureFromNetwork) {
        await _audioPlayer.play(UrlSource(audioSourcePath), position: Duration(milliseconds: initialPositionMs));
      } else {
        await _audioPlayer.play(DeviceFileSource(audioSourcePath), position: Duration(milliseconds: initialPositionMs));
      }

      if (mounted) {
        _isDockedAudioVisible = _isLectureScrolledOff(rec);
        setState(() {});
      }
    } catch (e) {
      debugPrint('Error playing lecture recording: $e');
    }
  }

  String _lectureExt(PdfLectureRecording rec) {
    try {
      final uPath = Uri.parse(rec.audioUrl).path;
      if (uPath.contains('.')) return uPath.split('.').last.toLowerCase();
    } catch (_) {}
    return 'm4a';
  }

  File? _lectureAudioFile(PdfLectureRecording rec) {
    if (_lecturesDirPath == null) return null;
    return File('$_lecturesDirPath/lecture_${rec.id}.${_lectureExt(rec)}');
  }

  /// Cheap check used by the UI (no disk access): the sync step sets localAudioPath.
  bool _isLectureDownloaded(PdfLectureRecording rec) =>
      (rec.localAudioPath ?? '').isNotEmpty;

  /// Tap on a lecture's sound icon: plays right away — from the device when
  /// downloaded, otherwise live from the server while the file downloads in
  /// the background (ring shows the progress), so the next time it plays
  /// from the device.
  void _onLectureIconTap(PdfLectureRecording rec) {
    unawaited(_playLectureRecording(rec));
    if (_isLectureDownloaded(rec)) return;
    if (_isDownloadingAllLectures) {
      // The queue is busy with another recording: fetch this one now.
      final file = _lectureAudioFile(rec);
      if (file != null) unawaited(_downloadLectureAudio(rec, file));
    } else {
      unawaited(_downloadAllLectures(rec));
    }
  }

  /// Downloads [first], then the other recordings of this PDF one after
  /// another (playback does not wait for it).
  Future<void> _downloadAllLectures(PdfLectureRecording first) async {
    if (_isDownloadingAllLectures || _lecturesDirPath == null) return;
    _isDownloadingAllLectures = true;
    try {
      final rest = _lectureRecordings.where((r) => r.id != first.id).toList()
        ..sort((a, b) => a.pageNumber.compareTo(b.pageNumber));
      for (final rec in [first, ...rest]) {
        if (!mounted) return;
        final file = _lectureAudioFile(rec);
        if (file == null || _isLectureDownloaded(rec)) continue;
        await _downloadLectureAudio(rec, file);
      }
    } finally {
      _isDownloadingAllLectures = false;
    }
  }

  /// Ring around a lecture's audio button while its file downloads; the arc
  /// follows the downloaded bytes. [child] is returned as is otherwise.
  Widget _withLectureDownloadRing(
    PdfLectureRecording rec,
    Widget child, {
    required double size,
    double gap = 3,
    Color track = const Color(0x337C5CFC),
  }) {
    final progress = _lectureDownloadProgress[rec.id];
    if (progress == null) return child;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          child,
          Positioned(
            left: -gap,
            top: -gap,
            right: -gap,
            bottom: -gap,
            child: IgnorePointer(
              child: ValueListenableBuilder<double>(
                valueListenable: progress,
                builder: (context, p, _) => CircularProgressIndicator(
                  value: p >= 0 ? p : null,
                  strokeWidth: 2.6,
                  strokeCap: StrokeCap.round,
                  color: const Color(0xFF7C5CFC),
                  backgroundColor: track,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<bool> _downloadLectureAudio(
      PdfLectureRecording rec, File targetFile) async {
    if (_cachingLectureAudioIds.contains(rec.id) || rec.audioUrl.isEmpty) {
      return false;
    }
    final progress = ValueNotifier<double>(-1);
    if (mounted) {
      setState(() {
        _cachingLectureAudioIds.add(rec.id);
        _lectureDownloadProgress[rec.id] = progress;
      });
    } else {
      _cachingLectureAudioIds.add(rec.id);
      _lectureDownloadProgress[rec.id] = progress;
    }
    final partFile = File('${targetFile.path}.part');
    final client = HttpClient();
    try {
      final req = await client.getUrl(
          Uri.parse(await CourseStorage.resolveReadUrl(rec.audioUrl)));
      final res = await req.close();
      if (res.statusCode != 200) return false;
      // Write chunk by chunk so the ring can follow the downloaded bytes.
      final total = res.contentLength;
      if (total > 0) progress.value = 0;
      final sink = partFile.openWrite();
      var received = 0;
      try {
        await for (final chunk in res) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) progress.value = (received / total).clamp(0.0, 1.0);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      await partFile.rename(targetFile.path);

      if (mounted) {
        final idx = _lectureRecordings.indexWhere((r) => r.id == rec.id);
        if (idx != -1) {
          final updated =
              _lectureRecordings[idx].copyWith(localAudioPath: targetFile.path);
          setState(() {
            _lectureRecordings[idx] = updated;
            if (_activeLectureRecording?.id == rec.id) {
              _activeLectureRecording = updated;
            }
          });
          _rebuildLectureStrokesByPage();
          await _moveLectureToLocalFile(rec, targetFile.path);
          if (_cacheDirPath != null) {
            final jsonList = _lectureRecordings.map((r) => r.toJson()).toList();
            await File('$_cacheDirPath/lecture_recordings.json')
                .writeAsString(jsonEncode(jsonList));
          }
        }
      }
      return true;
    } catch (e) {
      debugPrint('Error downloading lecture audio: $e');
      try {
        if (await partFile.exists()) await partFile.delete();
      } catch (_) {}
      return false;
    } finally {
      client.close(force: true);
      _cachingLectureAudioIds.remove(rec.id);
      _lectureDownloadProgress.remove(rec.id);
      if (mounted) setState(() {});
      // After the ring is gone from the tree.
      WidgetsBinding.instance.addPostFrameCallback((_) => progress.dispose());
    }
  }

  /// [rec] was playing (or paused) live from the server and its file is now
  /// on the device: go on from the same second with the file, so the rest is
  /// not downloaded a second time by the player.
  Future<void> _moveLectureToLocalFile(
      PdfLectureRecording rec, String path) async {
    if (!_lectureFromNetwork ||
        _activeAudioPath != null ||
        _activeLectureRecording?.id != rec.id) {
      return;
    }
    final playing = _playerState == PlayerState.playing;
    if (!playing && _playerState != PlayerState.paused) return;
    try {
      final at = await _audioPlayer.getCurrentPosition() ?? _currentPosition;
      _lectureFromNetwork = false;
      if (playing) {
        await _audioPlayer.setPlaybackRate(_playbackSpeed);
        await _audioPlayer.play(DeviceFileSource(path), position: at);
      } else {
        await _audioPlayer.setSource(DeviceFileSource(path));
        await _audioPlayer.seek(at);
      }
    } catch (e) {
      debugPrint('Moving lecture audio to the local file failed: $e');
    }
  }

  Future<void> _toggleLecturePlayPause(PdfLectureRecording rec) async {
    if (_activeLectureRecording?.id != rec.id) {
      await _playLectureRecording(rec);
      return;
    }

    if (_playerState == PlayerState.playing) {
      await _audioPlayer.pause();
    } else if (_playerState == PlayerState.paused) {
      _followLectureNow();
      await _audioPlayer.resume();
    } else {
      // Finished (or stopped): the player released the file when it ended
      // (ReleaseMode.release), so resume() would play nothing. Start again.
      await _playLectureRecording(rec);
      return;
    }
    if (mounted) setState(() {});
  }

  void _seekToLectureStroke(PdfLectureRecording rec, SlideStroke stroke) {
    if (stroke.audioTimeMs == null) return;
    final seekPos = Duration(milliseconds: stroke.audioTimeMs!);

    if (_activeLectureRecording?.id != rec.id ||
        (_playerState != PlayerState.playing &&
            _playerState != PlayerState.paused)) {
      // Another recording, or this one already ended (its file released):
      // load it again from the stroke's time.
      _playLectureRecording(rec, initialPositionMs: stroke.audioTimeMs!);
    } else {
      _followLectureNow();
      _audioPlayer.seek(seekPos);
      if (_playerState != PlayerState.playing) {
        _audioPlayer.resume();
      }
    }

    _highlightedStrokeId = stroke.id;
    _strokeHighlightController.forward(from: 0.0);
    setState(() {});
  }

  Future<void> _startLectureRecording(int pageNum, double x, double y) async {
    final provider = Provider.of<AppProvider>(context, listen: false);
    if (!_canManageLectures(provider)) return;
    if (_isRecordingLecture) return;

    try {
      if (_playerState == PlayerState.playing) {
        await _audioPlayer.stop();
      }

      if (await _audioRecorder.hasPermission()) {
        final tempDir = await getTemporaryDirectory();
        final recId = 'lec_${DateTime.now().millisecondsSinceEpoch}';
        final filePath = '${tempDir.path}/$recId.m4a';

        await _audioRecorder.start(_kLectureRecordConfig, path: filePath);

        _tempRecordingPath = filePath;
        _recordSegments.clear();
        _recordOffsetMs = 0;
        _segmentOpen = true;
        _segmentStartMs = 0;
        _isRecordingLecture = true;
        _isPausedLecture = false;
        _lectureRecordDuration = Duration.zero;
        _recordingPageNumber = pageNum;
        _recordingPosX = x;
        _recordingPosY = y;
        _recordingStrokes.clear();
        _recordingPointerEvents.clear();
        _lastRecordedViewportSize = null;
        // Nothing of an earlier recording may hold back this one.
        _viewportThrottleTimer?.cancel();
        _lastRecordedViewportTimestampMs = -1000;
        _lastLaserDotRecordTimeMs = -1000;
        _lastRecordedLaserDotPos = null;
        _lastRecordedLaserPage = null;

        _recordStopwatch = Stopwatch()..start();
        // 3D boxes record their own track (pdf_3d_lecture_tracks).
        _anatomy3d?.startTrack(() => _recordNowMs);
        _recordTimer?.cancel();
        _recordTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
          if (mounted && _recordStopwatch != null) {
            setState(() {
              _lectureRecordDuration = Duration(milliseconds: _recordNowMs);
            });
          }
        });

        setState(() {});
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('الرجاء منح إذن الميكروفون لبدء التسجيل', style: TextStyle(fontFamily: 'Cairo')),
              backgroundColor: Colors.redAccent,
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('Error starting lecture recording: $e');
    }
  }

  Future<void> _pauseResumeLectureRecording() async {
    if (!_isRecordingLecture) return;
    try {
      if (_isPausedLecture) {
        if (_segmentOpen) {
          await _audioRecorder.resume();
        } else {
          // After "رجوع" the last file was closed: continue in a new one.
          final path = await _newSegmentPath();
          await _audioRecorder.start(_kLectureRecordConfig, path: path);
          _tempRecordingPath = path;
          _segmentOpen = true;
          _segmentStartMs = _recordNowMs;
        }
        _recordStopwatch?.start();
        _isPausedLecture = false;
      } else {
        await _audioRecorder.pause();
        _recordStopwatch?.stop();
        _isPausedLecture = true;
      }
      setState(() {});
    } catch (e) {
      debugPrint('Error pausing/resuming recording: $e');
    }
  }

  // ── Recording parts & "رجوع" ─────────────────────────────────────────────

  Future<String> _newSegmentPath() async {
    final tempDir = await getTemporaryDirectory();
    return '${tempDir.path}/lec_${DateTime.now().millisecondsSinceEpoch}.m4a';
  }

  /// Closes the file being recorded (it can be played and cut after this)
  /// and adds it to the parts of the recording.
  Future<void> _closeRecordSegment() async {
    if (!_segmentOpen) return;
    final path = await _audioRecorder.stop() ?? _tempRecordingPath;
    _segmentOpen = false;
    if (path != null && File(path).existsSync()) {
      _recordSegments.add(LectureRecordingPart(
        path: path,
        startMs: _segmentStartMs,
        lengthMs: _recordNowMs - _segmentStartMs,
      ));
    }
  }

  /// The recording as one file: the only part as it is, or the parts joined
  /// (cut where the lecturer went back) into a new file.
  Future<File> _joinedRecordingFile() async {
    if (_recordSegments.isEmpty) {
      throw Exception('ملف الصوت المسجل غير موجود');
    }
    final only = _recordSegments.length == 1 ? _recordSegments.first : null;
    if (only != null && !only.cut) return File(only.path);
    final out = await _newSegmentPath();
    await LectureAudioJoiner.join([
      for (final s in _recordSegments)
        LectureAudioPart(s.path, keepMs: s.cut ? s.lengthMs : null),
    ], out);
    return File(out);
  }

  /// Deletes the part files of the recording (all but [keep]).
  void _deleteRecordSegments({String? keep}) {
    for (final s in _recordSegments) {
      if (s.path == keep) continue;
      try {
        File(s.path).deleteSync();
      } catch (_) {}
    }
    _recordSegments.clear();
  }

  /// "رجوع" (recording paused): choose a point of the recording; everything
  /// after it is removed and the lecture continues from there.
  Future<void> _openLectureRewind() async {
    if (!_isRecordingLecture || !_isPausedLecture || _isSavingLecture) return;
    try {
      await _closeRecordSegment();
    } catch (e) {
      debugPrint('Closing the recording part failed: $e');
    }
    if (!mounted) return;
    setState(() {});
    final totalMs = _recordNowMs;
    if (totalMs < 1000 || _recordSegments.isEmpty) return;

    final pointMs = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => LectureRewindSheet(
        totalMs: totalMs,
        segments: List.of(_recordSegments),
      ),
    );
    if (pointMs == null || pointMs >= totalMs || !mounted) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF242038),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('حذف ما بعد هذه النقطة؟',
              style: TextStyle(
                  fontFamily: 'Cairo',
                  color: Colors.white,
                  fontWeight: FontWeight.bold)),
          content: Text(
            'سيُحذف الصوت والكتابة والليزر والحركة بعد ${LectureRewindSheet.fmt(pointMs)}، '
            'ويكمل التسجيل من هذه النقطة. لا يمكن استرجاع المحذوف.',
            style: const TextStyle(
                fontFamily: 'Cairo', color: Colors.white70, height: 1.6),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء',
                  style: TextStyle(fontFamily: 'Cairo', color: Colors.white70)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('احذف وأكمل',
                  style: TextStyle(
                      fontFamily: 'Cairo',
                      color: Color(0xFFFF6B6B),
                      fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) _rewindLectureTo(pointMs);
  }

  /// Removes everything recorded after [t] ms and sets the lecture clock to
  /// [t]: audio parts, pen strokes (eraser too), laser, view, 3D track. The
  /// screen goes back to the view recorded at [t].
  void _rewindLectureTo(int t) {
    // Audio: parts after t go, the part holding t is cut there.
    final kept = <LectureRecordingPart>[];
    for (final s in _recordSegments) {
      if (s.startMs >= t) {
        try {
          File(s.path).deleteSync();
        } catch (_) {}
      } else if (s.startMs + s.lengthMs > t) {
        kept.add(s.cutTo(t - s.startMs));
      } else {
        kept.add(s);
      }
    }
    _recordSegments
      ..clear()
      ..addAll(kept);

    // Clock: continue from t.
    _recordOffsetMs = t;
    _recordStopwatch = Stopwatch();
    _lectureRecordDuration = Duration(milliseconds: t);

    // Pen (lecture layer and the live page strokes).
    bool after(SlideStroke s) => s.audioTimeMs != null && s.audioTimeMs! > t;
    for (final page in _recordingStrokes.keys.toList()) {
      final list = _recordingStrokes[page]!.where((s) => !after(s)).toList();
      if (list.isEmpty) {
        _recordingStrokes.remove(page);
      } else {
        _recordingStrokes[page] = list;
      }
    }
    for (final slide in controller.slides) {
      slide.strokes.removeWhere((s) => s is SlideStroke && after(s));
    }

    // Laser and view.
    _recordingPointerEvents.removeWhere((e) => e.timestampMs > t);
    _liveLaserDot = null;
    _activeLaserTrails.clear();
    _currentDrawingTrail = [];
    _lastLaserDotRecordTimeMs = 0;
    _lastRecordedLaserDotPos = null;
    _lastRecordedLaserPage = null;

    // 3D boxes.
    _anatomy3d?.truncateTrack(t);

    // Back to the view the students see at t.
    PdfPointerEvent? view;
    for (final e in _recordingPointerEvents.reversed) {
      if (e.type == PdfPointerType.viewport && e.y != null) {
        view = e;
        break;
      }
    }
    if (view != null) {
      final anchored =
          view.hasViewportAnchor ? _anchoredViewport(view, null, 0) : null;
      final x = anchored?.x ?? view.x ?? 0.0;
      final y = anchored?.y ?? view.y!;
      final sc = anchored?.scale ?? view.scale ?? 1.0;
      _transformationController.value = Matrix4.diagonal3Values(sc, sc, 1.0)
        ..setTranslationRaw(x, y, 0);
    }
    // The next move after "continue" is written at once, with the screen size.
    _viewportThrottleTimer?.cancel();
    _lastRecordedViewportTimestampMs = t - 1000;
    _lastRecordedViewportSize = null;
    final m = _transformationController.value;
    _lastRecordedScrollX = m.getTranslation().x;
    _lastRecordedScrollY = m.getTranslation().y;
    _lastRecordedScale = m.getMaxScaleOnAxis();

    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'رجعت إلى ${LectureRewindSheet.fmt(t)}. اضغط استئناف لتكمل التسجيل.',
          style: const TextStyle(fontFamily: 'Cairo'),
        ),
        backgroundColor: const Color(0xFF5B35F5),
      ),
    );
  }

  Future<void> _finishAndSaveLectureRecording() async {
    if (!_isRecordingLecture || _isSavingLecture) return;

    setState(() {
      _isSavingLecture = true;
    });

    try {
      // The timer and the 3D track end only once the lecture is saved: after
      // a failed save the lecturer can save again or continue recording.
      _recordStopwatch?.stop();
      final track3d = _anatomy3d?.trackSnapshot();

      await _closeRecordSegment();
      final recordedFile = await _joinedRecordingFile();
      final finalDurationMs = _recordNowMs;

      final savedRec = await _pdfRepository.mainRepository.savePdfLectureRecording(
        pdfId: widget.pdfSlide.id,
        stationId: widget.stationDbId ?? '',
        audioFile: recordedFile,
        durationMs: finalDurationMs > 0 ? finalDurationMs : 1000,
        pageNumber: _recordingPageNumber,
        positionX: _recordingPosX,
        positionY: _recordingPosY,
        strokesData: Map.from(_recordingStrokes),
        pointerEvents: List.from(_recordingPointerEvents),
      );

      if (track3d != null && _anatomy3d != null) {
        unawaited(_anatomy3d!.saveTrack(savedRec.id, track3d));
        unawaited(_writeLecture3DTrack(savedRec.id, track3d));
      }

      if (_cacheDirPath != null) {
        final cacheFile = File(
            '${_lecturesDirPath ?? _cacheDirPath}/lecture_${savedRec.id}.m4a');
        await recordedFile.copy(cacheFile.path);
        final cachedRec = savedRec.copyWith(localAudioPath: cacheFile.path);
        _lectureRecordings.add(cachedRec);

        final jsonList = _lectureRecordings.map((r) => r.toJson()).toList();
        await File('$_cacheDirPath/lecture_recordings.json')
            .writeAsString(jsonEncode(jsonList));
      } else {
        _lectureRecordings.add(savedRec);
      }

      for (final slide in controller.slides) {
        slide.strokes.removeWhere((s) => s is SlideStroke && s.audioTimeMs != null);
      }

      _recordTimer?.cancel();
      _anatomy3d?.stopTrack();
      _isRecordingLecture = false;
      _isPausedLecture = false;
      _isSavingLecture = false;
      _tempRecordingPath = null;
      _recordingStrokes.clear();
      _recordingPointerEvents.clear();
      _deleteRecordSegments(keep: recordedFile.path);

      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تم حفظ شرح المحاضرة المتزامن بنجاح', style: TextStyle(fontFamily: 'Cairo')),
            backgroundColor: Color(0xFF5B35F5),
          ),
        );
      }
    } catch (e) {
      debugPrint('Error saving lecture recording: $e');
      _isSavingLecture = false;
      // The recorder is stopped: show it paused, so "save" can be tried
      // again, or "continue" records into a new part.
      _isPausedLecture = true;
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('فشل حفظ التسجيل: $e', style: const TextStyle(fontFamily: 'Cairo')),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  Future<void> _cancelLectureRecording() async {
    _anatomy3d?.stopTrack();
    try {
      _recordTimer?.cancel();
      _recordStopwatch?.stop();
      await _audioRecorder.stop();
      _segmentOpen = false;
      if (_tempRecordingPath != null) {
        final f = File(_tempRecordingPath!);
        if (await f.exists()) await f.delete();
      }
      _deleteRecordSegments();
    } catch (_) {}

    if (mounted) {
      for (final slide in controller.slides) {
        slide.strokes.removeWhere((s) => s is SlideStroke && s.audioTimeMs != null);
      }
      setState(() {
        _isRecordingLecture = false;
        _isPausedLecture = false;
        _isSavingLecture = false;
        _tempRecordingPath = null;
        _recordingStrokes.clear();
        _recordingPointerEvents.clear();
      });
    }
  }

  void _promptStartLectureRecording(int pageNum, double x, double y) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF242038),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.mic_rounded, color: Color(0xFF7C5CFC)),
            SizedBox(width: 8),
            Text(
              'تسجيل شرح صوتي',
              style: TextStyle(
                fontFamily: 'Cairo',
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: Text(
          'هل ترغب في بدء تسجيل شرح صوتي متزامن مع الكتابة في الصفحة $pageNum؟',
          style: const TextStyle(
            fontFamily: 'Cairo',
            color: Colors.white70,
            fontSize: 14,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء', style: TextStyle(fontFamily: 'Cairo', color: Colors.white54)),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF7C5CFC),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            icon: const Icon(Icons.fiber_manual_record, color: Colors.redAccent, size: 18),
            label: const Text('بدء التسجيل', style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold)),
            onPressed: () {
              Navigator.pop(ctx);
              _startLectureRecording(pageNum, x, y);
            },
          ),
        ],
      ),
    );
  }

  void _confirmDeleteLectureRecording(PdfLectureRecording rec) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF242038),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
            SizedBox(width: 8),
            Text(
              'حذف التسجيل',
              style: TextStyle(
                fontFamily: 'Cairo',
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: const Text(
          'هل تريد حذف هذا الشرح الصوتي مع جميع الملاحظات والكتابات الخاصة به نهائياً؟',
          style: TextStyle(
            fontFamily: 'Cairo',
            color: Colors.white70,
            fontSize: 14,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء', style: TextStyle(fontFamily: 'Cairo', color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () {
              Navigator.pop(ctx);
              _deleteLectureRecording(rec);
            },
            child: const Text('حذف', style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteLectureRecording(PdfLectureRecording rec) async {
    try {
      if (_activeLectureRecording?.id == rec.id) {
        await _cancelAudio();
      }
      await _pdfRepository.mainRepository.deletePdfLectureRecording(rec.id, rec.audioUrl);

      if (rec.localAudioPath != null) {
        final f = File(rec.localAudioPath!);
        if (await f.exists()) await f.delete();
      }
      if (_cacheDirPath != null) {
        final f = File(
            '${_lecturesDirPath ?? _cacheDirPath}/lecture_${rec.id}.m4a');
        if (await f.exists()) await f.delete();
      }

      _lectureRecordings.removeWhere((r) => r.id == rec.id);
      if (_cacheDirPath != null) {
        final jsonList = _lectureRecordings.map((r) => r.toJson()).toList();
        await File('$_cacheDirPath/lecture_recordings.json')
            .writeAsString(jsonEncode(jsonList));
      }

      // Collect all stroke IDs belonging to this recording
      final deletedStrokeIds = <String>{};
      for (final list in rec.strokesData.values) {
        for (final s in list) {
          deletedStrokeIds.add(s.id);
        }
      }

      // 1. Purge strokes from in-memory controller slides
      for (final slide in controller.slides) {
        slide.strokes.removeWhere((s) =>
            deletedStrokeIds.contains(s.id) ||
            (s is SlideStroke && s.audioTimeMs != null));
      }

      // 2. Clean local disk cache of saved_annotations.json
      if (_cacheDirPath != null) {
        final currentMap = await _readLocalSavedAnnotations();
        bool anyCleaned = false;
        for (final p in currentMap.keys) {
          final beforeLen = currentMap[p]?.length ?? 0;
          currentMap[p]?.removeWhere((s) =>
              deletedStrokeIds.contains(s.id) ||
              (s is SlideStroke && s.audioTimeMs != null));
          if ((currentMap[p]?.length ?? 0) != beforeLen) {
            anyCleaned = true;
          }
        }
        if (anyCleaned) {
          _writeLocalSavedAnnotations(currentMap);
        }
      }

      // 3. Purge strokes from user_pdf_workspaces in Supabase database
      unawaited(_pdfRepository.mainRepository.purgeLectureStrokesFromUserAnnotations(
        widget.pdfSlide.id,
        strokeIds: deletedStrokeIds,
      ));

      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تم حذف التسجيل وجميع الملاحظات المرتبطة به بنجاح ✓', style: TextStyle(fontFamily: 'Cairo')),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      debugPrint('Error deleting lecture recording: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('فشل حذف التسجيل: $e', style: const TextStyle(fontFamily: 'Cairo')),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  /// Laser size to store in a recorded event (null = default size).
  double? get _recordedLaserScale =>
      controller.laserSize == 1.0 ? null : controller.laserSize;

  void _onLaserDotMoved(int pageNum, Offset localPos) {
    setState(() {
      _liveLaserDot = localPos;
      _liveLaserPage = pageNum;
      _liveLaserScale = controller.laserSize;
    });
    if (_isRecordingLecture) {
      final nowMs = _recordNowMs;
      final roundedPos = Offset(
        (localPos.dx * 100).round() / 100.0,
        (localPos.dy * 100).round() / 100.0,
      );

      // Avoid spamming duplicate points at 150-200fps when stationary or moving < 0.5px
      if (_lastRecordedLaserDotPos != null &&
          _lastRecordedLaserPage == pageNum &&
          (roundedPos - _lastRecordedLaserDotPos!).distance < 0.5 &&
          tooSoonToRecord(nowMs, _lastLaserDotRecordTimeMs, 100)) {
        return;
      }
      if (tooSoonToRecord(nowMs, _lastLaserDotRecordTimeMs, 30)) {
        return;
      }

      _lastLaserDotRecordTimeMs = nowMs;
      _lastRecordedLaserDotPos = roundedPos;
      _lastRecordedLaserPage = pageNum;

      _recordingPointerEvents.add(
        PdfPointerEvent(
          pageNumber: pageNum,
          timestampMs: nowMs,
          type: PdfPointerType.dot,
          x: roundedPos.dx,
          y: roundedPos.dy,
          laserScale: _recordedLaserScale,
        ),
      );
    }
  }

  void _onLaserDotEnded(int pageNum) {
    _lastRecordedLaserDotPos = null;
    _lastRecordedLaserPage = null;
    setState(() {
      _liveLaserDot = null;
    });
    if (_isRecordingLecture) {
      _recordingPointerEvents.add(
        PdfPointerEvent(
          pageNumber: pageNum,
          timestampMs: _recordNowMs,
          type: PdfPointerType.dotUp,
        ),
      );
    }
  }

  void _onLaserTrailStarted(int pageNum, Offset startPos) {
    _trailStartTimeMs = _recordNowMs;
    _currentDrawingTrail = [startPos];
    _currentTrailScale = controller.laserSize;
    _liveLaserScale = controller.laserSize;
    _liveLaserDot = startPos;
    _liveLaserPage = pageNum;
    setState(() {});
  }

  void _onLaserTrailMoved(int pageNum, Offset pos) {
    _currentDrawingTrail.add(pos);
    _liveLaserDot = pos;
    _liveLaserPage = pageNum;
    setState(() {});
  }

  void _onLaserTrailEnded(int pageNum) {
    _liveLaserDot = null;
    if (_currentDrawingTrail.length >= 2) {
      final trailPoints = List<Offset>.from(_currentDrawingTrail);
      final now = DateTime.now().millisecondsSinceEpoch;
      final drawEndMs = _recordNowMs;
      final drawDur = (drawEndMs - _trailStartTimeMs).clamp(30, 10000);

      setState(() {
        _activeLaserTrails.add(
          ActiveLaserTrail(
            points: trailPoints,
            startTimeMs: now,
            totalDurationMs: 2000,
            pageNumber: pageNum,
            scale: _currentTrailScale,
          ),
        );
        _currentDrawingTrail = [];
      });

      if (_isRecordingLecture) {
        _recordingPointerEvents.add(
          PdfPointerEvent(
            pageNumber: pageNum,
            timestampMs: _trailStartTimeMs,
            type: PdfPointerType.trail,
            points: trailPoints,
            durationMs: 2000,
            drawDurationMs: drawDur,
            laserScale:
                _currentTrailScale == 1.0 ? null : _currentTrailScale,
          ),
        );
      }
    } else {
      setState(() {
        _currentDrawingTrail = [];
      });
    }
  }

  Future<void> _saveRecordingPosition(PdfLectureRecording rec) async {
    try {
      if (_cacheDirPath != null) {
        final jsonList = _lectureRecordings.map((r) => r.toJson()).toList();
        await File('$_cacheDirPath/lecture_recordings.json')
            .writeAsString(jsonEncode(jsonList));
      }
      await _pdfRepository.mainRepository.updatePdfLectureRecordingPosition(
        rec.id,
        rec.positionX,
        rec.positionY,
      );
    } catch (e) {
      debugPrint('Error saving lecture recording position: $e');
    }
  }

  Widget _buildLectureRecordingOverlay(
    PdfLectureRecording rec,
    double pdfWidth,
    double pdfHeight,
    bool isAdminOrOwner,
  ) {
    final isActive = _activeLectureRecording?.id == rec.id;
    final dragPos = _draggedRecordingPositions[rec.id];
    final left = (dragPos?.dx ?? rec.positionX).clamp(8.0, pdfWidth - 36.0);
    final top = (dragPos?.dy ?? rec.positionY).clamp(8.0, pdfHeight - 36.0);

    if (isActive) {
      if (_isDockedAudioVisible) {
        return Positioned(
          left: left,
          top: top,
          width: 34,
          height: 34,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _toggleLecturePlayPause(rec),
            child: _withLectureDownloadRing(
              rec,
              size: 34,
              Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF5B35F5),
                  shape: BoxShape.circle,
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x555B35F5),
                      blurRadius: 6,
                      spreadRadius: 1,
                    ),
                    BoxShadow(
                      color: Colors.black26,
                      blurRadius: 4,
                      offset: Offset(0, 1.5),
                    ),
                  ],
                  border: Border.all(color: Colors.white, width: 1.8),
                ),
                child: Icon(
                  _playerState == PlayerState.playing
                      ? Icons.graphic_eq_rounded
                      : Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 16,
                ),
              ),
            ),
          ),
        );
      }

      // If folded/collapsed while playing on the slide:
      if (_isLecturePillCollapsed) {
        final isPlaying = _playerState == PlayerState.playing;
        return Positioned(
          left: left.clamp(8.0, pdfWidth - 66.0),
          top: top.clamp(8.0, pdfHeight - 38.0),
          child: Material(
            color: Colors.transparent,
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: AnimatedBuilder(
                animation: _laserPulseController,
                builder: (context, _) {
                  final t = (math.sin(_laserPulseController.value * 2 * math.pi) + 1.0) / 2.0;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Circular sound icon (Tap to Play/Pause, Drag to move if Admin)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _toggleLecturePlayPause(rec),
                        onLongPress: isAdminOrOwner ? () => _confirmDeleteLectureRecording(rec) : null,
                        onPanUpdate: isAdminOrOwner ? (details) {
                          setState(() {
                            final current = _draggedRecordingPositions[rec.id] ?? Offset(rec.positionX, rec.positionY);
                            _draggedRecordingPositions[rec.id] = Offset(
                              (current.dx + details.delta.dx).clamp(8.0, pdfWidth - 36.0),
                              (current.dy + details.delta.dy).clamp(8.0, pdfHeight - 36.0),
                            );
                          });
                        } : null,
                        onPanEnd: isAdminOrOwner ? (details) {
                          final newPos = _draggedRecordingPositions.remove(rec.id);
                          if (newPos != null) {
                            final idx = _lectureRecordings.indexWhere((r) => r.id == rec.id);
                            if (idx != -1) {
                              final updated = _lectureRecordings[idx].copyWith(
                                positionX: newPos.dx,
                                positionY: newPos.dy,
                              );
                              setState(() {
                                _lectureRecordings[idx] = updated;
                              });
                              _saveRecordingPosition(updated);
                            }
                          }
                        } : null,
                        child: _withLectureDownloadRing(
                          rec,
                          size: 34,
                          Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: const Color(0xFF5B35F5),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 1.8),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0xFF5B35F5).withValues(alpha: 0.35 + 0.25 * t),
                                blurRadius: 6.0 + 4.0 * t,
                                spreadRadius: 1.0 + 1.5 * t,
                              ),
                              const BoxShadow(
                                color: Colors.black26,
                                blurRadius: 4,
                                offset: Offset(0, 1.5),
                              ),
                            ],
                          ),
                          child: Icon(
                            isPlaying ? Icons.graphic_eq_rounded : Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 16,
                          ),
                          ),
                        ),
                      ),

                      // Pop-out Arrow Button (سهم منبثق لليمين لإعادة فتح المشغل)
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          setState(() => _isLecturePillCollapsed = false);
                        },
                        child: Container(
                          height: 26,
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          decoration: BoxDecoration(
                            color: const Color(0xFF26223D),
                            borderRadius: const BorderRadius.only(
                              topRight: Radius.circular(13),
                              bottomRight: Radius.circular(13),
                            ),
                            border: Border.all(color: const Color(0xFF7C5CFC), width: 1.2),
                            boxShadow: const [
                              BoxShadow(
                                color: Colors.black38,
                                blurRadius: 4,
                                offset: Offset(1.5, 1.5),
                              ),
                            ],
                          ),
                          child: const Center(
                            child: Icon(
                              Icons.arrow_forward_ios_rounded,
                              color: Colors.white,
                              size: 11,
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      }

      const double pillWidth = 285.0;
      final double adjustedLeft = (left + pillWidth > pdfWidth)
          ? (pdfWidth - pillWidth - 8).clamp(8.0, pdfWidth)
          : left.clamp(8.0, pdfWidth - pillWidth);
      final double adjustedTop = (top - 8).clamp(8.0, pdfHeight - 48);

      return Positioned(
        left: adjustedLeft,
        top: adjustedTop,
        child: _buildLecturePillPlayer(rec, pdfWidth, pdfHeight, isAdminOrOwner),
      );
    }

    // Unplayed / Idle state:
    // Slightly smaller circular sound icon with refined, subtle glow & draggable for Admin
    final isDraggingThis = _draggedRecordingPositions.containsKey(rec.id);
    return Positioned(
      left: left,
      top: top,
      child: Tooltip(
        message: 'تسجيل صوتي للمحاضر (${_formatDuration(Duration(milliseconds: rec.durationMs))})',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _onLectureIconTap(rec),
          onLongPress: isAdminOrOwner ? () => _confirmDeleteLectureRecording(rec) : null,
          onPanUpdate: isAdminOrOwner ? (details) {
            setState(() {
              final current = _draggedRecordingPositions[rec.id] ?? Offset(rec.positionX, rec.positionY);
              _draggedRecordingPositions[rec.id] = Offset(
                (current.dx + details.delta.dx).clamp(8.0, pdfWidth - 36.0),
                (current.dy + details.delta.dy).clamp(8.0, pdfHeight - 36.0),
              );
            });
          } : null,
          onPanEnd: isAdminOrOwner ? (details) {
            final newPos = _draggedRecordingPositions.remove(rec.id);
            if (newPos != null) {
              final idx = _lectureRecordings.indexWhere((r) => r.id == rec.id);
              if (idx != -1) {
                final updated = _lectureRecordings[idx].copyWith(
                  positionX: newPos.dx,
                  positionY: newPos.dy,
                );
                setState(() {
                  _lectureRecordings[idx] = updated;
                });
                _saveRecordingPosition(updated);
              }
            }
          } : null,
          child: AnimatedBuilder(
            animation: _laserPulseController,
            builder: (context, _) {
              final t = (math.sin(_laserPulseController.value * 2 * math.pi) + 1.0) / 2.0;
              // Tapping always plays (live until downloaded); the ring shows
              // the background download.
              return _withLectureDownloadRing(
                rec,
                size: 34,
                Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: const Color(0xFF5B35F5),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.8),
                  boxShadow: [
                    // Subtle, gentle pulsating glow (الأيقونة متوهجة قليلاً)
                    BoxShadow(
                      color: const Color(0xFF5B35F5).withValues(alpha: isDraggingThis ? 0.6 : (0.35 + 0.25 * t)),
                      blurRadius: isDraggingThis ? 10.0 : (6.0 + 4.0 * t),
                      spreadRadius: isDraggingThis ? 2.5 : (1.0 + 1.5 * t),
                    ),
                    const BoxShadow(
                      color: Colors.black26,
                      blurRadius: 4,
                      offset: Offset(0, 1.5),
                    ),
                  ],
                ),
                child: const Center(
                  child: Icon(
                    Icons.volume_up_rounded,
                    color: Colors.white,
                    size: 17,
                  ),
                ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildLecturePillPlayer(
    PdfLectureRecording rec,
    double pdfWidth,
    double pdfHeight,
    bool isAdminOrOwner,
  ) {
    final isPlaying = _playerState == PlayerState.playing;
    final maxMs = _totalDuration.inMilliseconds > 0
        ? _totalDuration.inMilliseconds.toDouble()
        : (rec.durationMs > 0 ? rec.durationMs.toDouble() : 1.0);
    final currentMs = _currentPosition.inMilliseconds.toDouble().clamp(0.0, maxMs);

    return Material(
      color: Colors.transparent,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF26223D),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: const Color(0xFF7C5CFC), width: 1.5),
            boxShadow: const [
              BoxShadow(
                color: Colors.black54,
                blurRadius: 10,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // 1. Play / Pause Button (ring while the file downloads)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _toggleLecturePlayPause(rec),
                child: _withLectureDownloadRing(
                  rec,
                  size: 28,
                  gap: 1,
                  track: Colors.white12,
                  Padding(
                    padding: const EdgeInsets.all(2.0),
                    child: Icon(
                      isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                ),
              ),

              // 2. Audio Slider / Progress Track
              SizedBox(
                width: 90,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
                    activeTrackColor: const Color(0xFF7C5CFC),
                    inactiveTrackColor: const Color(0xFF8E8E93),
                    thumbColor: Colors.white,
                  ),
                  child: Slider(
                    value: currentMs,
                    min: 0.0,
                    max: maxMs,
                    onChanged: (val) {
                      _audioPlayer.seek(Duration(milliseconds: val.toInt()));
                    },
                  ),
                ),
              ),

              const SizedBox(width: 4),

              // 3. Playback Speed Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _togglePlaybackSpeed,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.white12,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${_playbackSpeed == 1.0 ? '1' : _playbackSpeed}x',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'Cairo',
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 6),

              // 4. Remaining Countdown Time
              Text(
                _formatRemainingTime(_currentPosition, _totalDuration),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.w600,
                ),
              ),

              const SizedBox(width: 4),

              // 5. Delete Button if Admin / Owner
              if (isAdminOrOwner) ...[
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _confirmDeleteLectureRecording(rec),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                    child: Icon(
                      Icons.delete_outline_rounded,
                      color: Colors.redAccent,
                      size: 18,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
              ],

              // 5b. Screen Interactions Menu Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _showScreenInteractionsMenu,
                child: Tooltip(
                  message: 'تفاعلات الشاشة',
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.tune_rounded,
                      color: Colors.white,
                      size: 16,
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 2),

              // 6. Fold / Collapse Button (سهم لطي المشغل وإظهار المحتوى مع استمرار تشغيل الصوت)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  setState(() => _isLecturePillCollapsed = true);
                },
                child: Tooltip(
                  message: 'طي المشغل',
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.chevron_left_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 2),

              // 7. Close / Cancel Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _cancelAudio,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: Icon(
                    Icons.close_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDockedLecturePlayer(
    PdfLectureRecording rec,
    bool isDark,
    bool compact,
    bool isAdminOrOwner,
  ) {
    final isPlaying = _playerState == PlayerState.playing;
    final maxMs = _totalDuration.inMilliseconds > 0
        ? _totalDuration.inMilliseconds.toDouble()
        : (rec.durationMs > 0 ? rec.durationMs.toDouble() : 1.0);
    final currentMs = _currentPosition.inMilliseconds.toDouble().clamp(0.0, maxMs);

    return Material(
      color: Colors.transparent,
      child: Container(
        height: 44,
        margin: const EdgeInsets.symmetric(horizontal: 12),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF26223D) : const Color(0xFF322F46),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: const Color(0xFF7C5CFC),
            width: 1.5,
          ),
          boxShadow: const [
            BoxShadow(
              color: Colors.black45,
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // 1. Page Indicator & Jump-to Page
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _scrollToPage(rec.pageNumber - 1),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF7C5CFC),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.graphic_eq_rounded,
                        color: Colors.white,
                        size: 14,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'ص ${rec.pageNumber}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'Cairo',
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(width: 6),

              // 2. Play / Pause Button (ring while the file downloads)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _toggleLecturePlayPause(rec),
                child: _withLectureDownloadRing(
                  rec,
                  size: 32,
                  gap: 0,
                  track: Colors.transparent,
                  Container(
                    width: 32,
                    height: 32,
                    decoration: const BoxDecoration(
                      color: Colors.white12,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 4),

              // 3. Audio Slider / Progress Track
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: compact ? 110 : 180,
                  minWidth: 70,
                ),
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
                    activeTrackColor: const Color(0xFF7C5CFC),
                    inactiveTrackColor: Colors.white24,
                    thumbColor: Colors.white,
                  ),
                  child: Slider(
                    value: currentMs,
                    min: 0.0,
                    max: maxMs,
                    onChanged: (val) {
                      _audioPlayer.seek(Duration(milliseconds: val.toInt()));
                    },
                  ),
                ),
              ),

              const SizedBox(width: 4),

              // 4. Playback Speed Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _togglePlaybackSpeed,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.white12,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${_playbackSpeed == 1.0 ? '1' : _playbackSpeed}x',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'Cairo',
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 6),

              // 5. Remaining Countdown Time
              Text(
                _formatRemainingTime(_currentPosition, _totalDuration),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.w600,
                ),
              ),

              const SizedBox(width: 6),

              // 6. Delete Button if Admin / Owner
              if (isAdminOrOwner) ...[
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _confirmDeleteLectureRecording(rec),
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: Colors.redAccent.withValues(alpha: 0.2),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.delete_outline_rounded,
                      color: Colors.redAccent,
                      size: 16,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],

              // 6b. Screen Interactions Menu Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _showScreenInteractionsMenu,
                child: Tooltip(
                  message: 'تفاعلات الشاشة',
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.tune_rounded,
                      color: Colors.white,
                      size: 16,
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 4),

              // 7. Cancel / Close Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _cancelAudio,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    color: Colors.white,
                    size: 16,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSoundAnnotationOverlay(
    PdfSoundAnnotationMeta meta,
    double pdfWidth,
    double pdfHeight,
  ) {
    final extractedSound = _extractedSounds[meta.annotId];
    final isExtracting = _extractingSounds.contains(meta.annotId);
    final isActive = extractedSound != null &&
        _activeAudioPath == extractedSound.tempAudioPath;

    final left = meta.rect[0];
    final double rectTop = meta.rect.length >= 4 ? meta.rect[3] : 0.0;
    final top = (pdfHeight - rectTop).clamp(0.0, pdfHeight);

    // ── Active: sound is playing / paused ─────────────────────────────────────
    if (isActive) {
      // When docked under toolbar, show compact glowing icon
      if (_isDockedAudioVisible) {
        return Positioned(
          left: left,
          top: top,
          width: 44,
          height: 44,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _togglePlayPause(extractedSound.tempAudioPath),
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF5B35F5),
                shape: BoxShape.circle,
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x775B35F5),
                    blurRadius: 10,
                    spreadRadius: 2,
                  ),
                ],
                border: Border.all(color: Colors.white, width: 2),
              ),
              child: Icon(
                _playerState == PlayerState.playing
                    ? Icons.volume_up_rounded
                    : Icons.pause_rounded,
                color: Colors.white,
                size: 20,
              ),
            ),
          ),
        );
      }

      if (_isSoundPillCollapsed) {
        final isPlaying = _playerState == PlayerState.playing;
        return Positioned(
          left: left.clamp(8.0, pdfWidth - 78.0),
          top: top.clamp(8.0, pdfHeight - 48.0),
          child: Material(
            color: Colors.transparent,
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _togglePlayPause(extractedSound.tempAudioPath),
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: const Color(0xFF5B35F5),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x885B35F5),
                            blurRadius: 10,
                            spreadRadius: 2,
                          ),
                          BoxShadow(
                            color: Colors.black38,
                            blurRadius: 6,
                            offset: Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Icon(
                        isPlaying ? Icons.volume_up_rounded : Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                  ),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      setState(() => _isSoundPillCollapsed = false);
                    },
                    child: Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      decoration: const BoxDecoration(
                        color: Color(0xFF4A494E),
                        borderRadius: BorderRadius.only(
                          topRight: Radius.circular(16),
                          bottomRight: Radius.circular(16),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black45,
                            blurRadius: 6,
                            offset: Offset(2, 2),
                          ),
                        ],
                      ),
                      child: const Center(
                        child: Icon(
                          Icons.arrow_forward_ios_rounded,
                          color: Colors.white,
                          size: 13,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      const double pillWidth = 260.0;
      final double adjustedLeft = (left + pillWidth > pdfWidth)
          ? (pdfWidth - pillWidth - 8).clamp(8.0, pdfWidth)
          : left.clamp(8.0, pdfWidth - pillWidth);
      final double adjustedTop = (top - 8).clamp(8.0, pdfHeight - 48);

      return Positioned(
        left: adjustedLeft,
        top: adjustedTop,
        child: _buildAudioPillPlayer(extractedSound, pdfWidth, pdfHeight),
      );
    }

    // ── Loading: currently extracting audio on-demand ─────────────────────────
    if (isExtracting) {
      final width = (meta.rect[2] - meta.rect[0]).abs();
      final height = ((meta.rect.length >= 4 ? meta.rect[3] : 0.0) - meta.rect[1]).abs();
      final clickWidth = width.clamp(36.0, 56.0);
      final clickHeight = height.clamp(36.0, 56.0);

      return Positioned(
        left: left,
        top: top,
        width: clickWidth,
        height: clickHeight,
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF5B35F5),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
            boxShadow: const [
              BoxShadow(
                color: Colors.black38,
                blurRadius: 6,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: const Padding(
            padding: EdgeInsets.all(10),
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: Colors.white,
            ),
          ),
        ),
      );
    }

    // ── Idle: show tap-to-play icon ───────────────────────────────────────────
    final width = (meta.rect[2] - meta.rect[0]).abs();
    final height = ((meta.rect.length >= 4 ? meta.rect[3] : 0.0) - meta.rect[1]).abs();

    final clickWidth = width.clamp(36.0, 56.0);
    final clickHeight = height.clamp(36.0, 56.0);

    return Positioned(
      left: left,
      top: top,
      width: clickWidth,
      height: clickHeight,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _onSoundAnnotationTapped(meta),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF5B35F5),
            shape: BoxShape.circle,
            boxShadow: const [
              BoxShadow(
                color: Colors.black38,
                blurRadius: 6,
                offset: Offset(0, 2),
              ),
            ],
            border: Border.all(color: Colors.white, width: 2),
          ),
          child: const Icon(
            Icons.volume_up_rounded,
            color: Colors.white,
            size: 20,
          ),
        ),
      ),
    );
  }

  Widget _buildAudioPillPlayer(
    PdfSoundAnnotation sound,
    double pdfWidth,
    double pdfHeight,
  ) {
    final isPlaying = _playerState == PlayerState.playing;
    final maxMs = _totalDuration.inMilliseconds > 0 ? _totalDuration.inMilliseconds.toDouble() : 1.0;
    final currentMs = _currentPosition.inMilliseconds.toDouble().clamp(0.0, maxMs);

    return Material(
      color: Colors.transparent,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: const Color(0xFF4A494E),
            borderRadius: BorderRadius.circular(20),
            boxShadow: const [
              BoxShadow(
                color: Colors.black45,
                blurRadius: 8,
                offset: Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // 1. Play / Pause Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _togglePlayPause(sound.tempAudioPath),
                child: Padding(
                  padding: const EdgeInsets.all(2.0),
                  child: Icon(
                    isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 24,
                  ),
                ),
              ),

              // 2. Audio Slider / Progress Track
              SizedBox(
                width: 90,
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
                    activeTrackColor: Colors.white,
                    inactiveTrackColor: const Color(0xFF8E8E93),
                    thumbColor: Colors.white,
                  ),
                  child: Slider(
                    value: currentMs,
                    min: 0.0,
                    max: maxMs,
                    onChanged: (val) {
                      _audioPlayer.seek(Duration(milliseconds: val.toInt()));
                    },
                  ),
                ),
              ),

              const SizedBox(width: 4),

              // 3. Playback Speed Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _togglePlaybackSpeed,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.black26,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${_playbackSpeed == 1.0 ? '1' : _playbackSpeed}x',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'Cairo',
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 6),

              // 4. Remaining Countdown Time (e.g. -00:05)
              Text(
                _formatRemainingTime(_currentPosition, _totalDuration),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.w600,
                ),
              ),

              const SizedBox(width: 2),

              // 5. Fold / Collapse Button (سهم لطي المشغل مع استمرار تشغيل الصوت)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  setState(() => _isSoundPillCollapsed = true);
                },
                child: Tooltip(
                  message: 'طي المشغل',
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.chevron_left_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 2),

              // 6. Close / Cancel Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _cancelAudio,
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                  child: Icon(
                    Icons.close_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDockedAudioPlayer(
    PdfSoundAnnotation sound,
    bool isDark,
    bool compact,
  ) {
    final isPlaying = _playerState == PlayerState.playing;
    final maxMs = _totalDuration.inMilliseconds > 0
        ? _totalDuration.inMilliseconds.toDouble()
        : 1.0;
    final currentMs =
        _currentPosition.inMilliseconds.toDouble().clamp(0.0, maxMs);

    return Material(
      color: Colors.transparent,
      child: Container(
        height: 44,
        margin: const EdgeInsets.symmetric(horizontal: 12),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF26223D) : const Color(0xFF322F46),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: isDark ? Colors.white12 : Colors.white24,
            width: 1,
          ),
          boxShadow: const [
            BoxShadow(
              color: Colors.black45,
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // 1. Page Indicator & Jump-to Page
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _scrollToPage(sound.pageNumber - 1),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF5B35F5),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.volume_up_rounded,
                        color: Colors.white,
                        size: 14,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'ص ${sound.pageNumber}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'Cairo',
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(width: 6),

              // 2. Play / Pause Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _togglePlayPause(sound.tempAudioPath),
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: const BoxDecoration(
                    color: Colors.white12,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                ),
              ),

              const SizedBox(width: 4),

              // 3. Audio Slider / Progress Track
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: compact ? 110 : 180,
                  minWidth: 70,
                ),
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
                    activeTrackColor: const Color(0xFF7C5CFC),
                    inactiveTrackColor: Colors.white24,
                    thumbColor: Colors.white,
                  ),
                  child: Slider(
                    value: currentMs,
                    min: 0.0,
                    max: maxMs,
                    onChanged: (val) {
                      _audioPlayer.seek(Duration(milliseconds: val.toInt()));
                    },
                  ),
                ),
              ),

              const SizedBox(width: 4),

              // 4. Playback Speed Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _togglePlaybackSpeed,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.white12,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${_playbackSpeed == 1.0 ? '1' : _playbackSpeed}x',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'Cairo',
                    ),
                  ),
                ),
              ),

              const SizedBox(width: 6),

              // 5. Remaining Countdown Time
              Text(
                _formatRemainingTime(_currentPosition, _totalDuration),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontFamily: 'Cairo',
                  fontWeight: FontWeight.w600,
                ),
              ),

              const SizedBox(width: 6),

              // 6. Cancel / Close Button
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _cancelAudio,
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    color: Colors.white,
                    size: 16,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);
    final isDark = provider.isDarkTheme;



    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        final shouldPop = await _handleBack();
        if (shouldPop && context.mounted) {
          Navigator.pop(context);
        }
      },
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, _) {
            final width = MediaQuery.of(context).size.width;
            final compact = width < 760;
            final isSmallPhone = MediaQuery.of(context).size.shortestSide < 600;

            final currentPageNum = _currentPageIndex + 1;
            final totalPages = controller.slides.length;

            // Lock scroll on small phones or when touch drawing mode is enabled
            final isPenActive =
                controller.selectedTool == WorkspaceTool.pen ||
                controller.selectedTool == WorkspaceTool.highlighter ||
                controller.selectedTool == WorkspaceTool.eraser ||
                controller.selectedTool == WorkspaceTool.laserDot ||
                controller.selectedTool == WorkspaceTool.laserTrail;
            final lockScroll = isPenActive &&
                (isSmallPhone || CapacitiveStylusService().isTouchDrawingMode);

            return Scaffold(
              resizeToAvoidBottomInset: false,
              backgroundColor: isDark ? const Color(0xFF171428) : const Color(0xFFF9F8FD),
              body: SafeArea(
                maintainBottomViewPadding: true,
                child: Column(
                  children: [
                    WorkspaceTopToolbar(
                      controller: controller,
                      stationName: widget.stationName,
                      compact: compact,
                      isDark: isDark,
                      showBrand: true,
                      showAddSlideButton: false,
                      showLaserTool: true,
                      pdfStyle: true,
                      menuItemsBuilder: _buildPdfMenuItems,
                      onMenuSelected: _onPdfMenuSelected,
                      onPagesTap: _isLoadingPdf ? null : _togglePageThumbs,
                      pagesOpen: _showPageThumbs,
                      timerChip: _studyTimerRunning
                          ? PdfStudyTimerChip(
                              timer: _studyTimer,
                              isDark: isDark,
                              onTap: () =>
                                  showPdfStudyTimerSheet(context, _studyTimer),
                            )
                          : null,
                      isRecordingLecture: _isRecordingLecture,
                      // Tablets: recording controls live in the header.
                      recordingBar: _isRecordingLecture && !isSmallPhone
                          ? PdfLectureRecordingBar(
                              dense: true,
                              elapsed: _lectureRecordDuration,
                              isPaused: _isPausedLecture,
                              pageNumber: _recordingPageNumber,
                              isSaving: _isSavingLecture,
                              onPauseResume: _pauseResumeLectureRecording,
                              onFinish: _finishAndSaveLectureRecording,
                              onCancel: _cancelLectureRecording,
                              onRewind: LectureAudioJoiner.isSupported
                                  ? _openLectureRewind
                                  : null,
                            )
                          : null,
                      onRecordLecture: _canManageLectures(provider)
                          ? () {
                              if (_isRecordingLecture) {
                                _pauseResumeLectureRecording();
                              } else {
                                final pageNum = _currentPageIndex + 1;
                                final size = _pageSizes[pageNum] ?? const Size(595, 842);
                                _startLectureRecording(pageNum, size.width / 2, 40.0);
                              }
                            }
                          : null,
                      zoomPercent: (controller.zoom * 100).round(),
                      onZoomTap: () => _setZoom(1),
                      onZoomOut: () => _setZoom(controller.zoom - .1),
                      onZoomIn: () => _setZoom(controller.zoom + .1),
                      onBack: () async {
                        if (await _handleBack()) {
                          if (context.mounted) {
                            Navigator.pop(context);
                          }
                        }
                      },
                    ),
                    Expanded(
                      child: _withAnatomyRail(isDark, _isLoadingPdf
                          ? const Center(
                              child: LogoSpinner(size: 78, logoSize: 42),
                            )
                          : Stack(
                              children: [
                          // Interactive Zoom & Vertical scrollable PDF pages (Same gesture engine as Slide Workspace)
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final viewportHeight = constraints.maxHeight;
                              final viewportWidth = constraints.maxWidth;
                              final pageWidth = (viewportWidth - 16.0)
                                  .clamp(280.0, double.infinity)
                                  .toDouble();

                              _lastViewportHeight = viewportHeight;
                              _lastViewportWidth = viewportWidth;
                              _lastPageWidth = pageWidth;

                              final gestures = <Type, GestureRecognizerFactory>{};
                              if (!lockScroll && _customPanEnabled) {
                                gestures[WorkspaceScrollGestureRecognizer] =
                                    GestureRecognizerFactoryWithHandlers<
                                        WorkspaceScrollGestureRecognizer>(
                                  () => WorkspaceScrollGestureRecognizer(),
                                  (WorkspaceScrollGestureRecognizer instance) {
                                    instance
                                      ..onStart = () {
                                        _flingAnimationController.stop();
                                        _onStudentManualScrollStarted();
                                      }
                                      ..onUpdate = (delta) {
                                        if (delta.dy != 0) _lastPanDy = delta.dy;
                                        final currentMatrix =
                                            _transformationController.value;
                                        final translation =
                                            currentMatrix.getTranslation();
                                        final scale = currentMatrix
                                            .getMaxScaleOnAxis();

                                        final contentHeight =
                                            _contentHeight(pageWidth);
                                        final verticalBounds =
                                            _translationBounds(contentHeight,
                                                viewportHeight, scale);
                                        final horizontalBounds =
                                            _translationBounds(
                                                _contentWidth(pageWidth), viewportWidth, scale);

                                        final double newY = (translation.y +
                                                delta.dy)
                                            .clamp(verticalBounds.min,
                                                verticalBounds.max)
                                            .toDouble();
                                        final double newX = (translation.x +
                                                delta.dx)
                                            .clamp(horizontalBounds.min,
                                                horizontalBounds.max)
                                            .toDouble();

                                        final newMatrix =
                                            Matrix4.copy(currentMatrix)
                                              ..setTranslationRaw(
                                                  newX, newY, translation.z);
                                        _transformationController.value =
                                            newMatrix;
                                      }
                                      ..onEnd = (velocity) {
                                        _onStudentManualScrollEnded();
                                        final double velocityY =
                                            velocity.pixelsPerSecond.dy;
                                        // Moving down onto the practice
                                        // page: it fills the screen.
                                        if (_lastPanDy < 0 &&
                                            velocityY.abs() < 800 &&
                                            _snapToTrailing()) {
                                          return;
                                        }
                                        if (velocityY.abs() > 100) {
                                          final currentMatrix =
                                              _transformationController.value;
                                          final translation =
                                              currentMatrix.getTranslation();
                                          final simulation =
                                              ClampingScrollSimulation(
                                            position: translation.y,
                                            velocity: velocityY,
                                            tolerance: Tolerance.defaultTolerance,
                                          );
                                          _flingAnimationController
                                              .animateWith(simulation);
                                        }
                                      };
                                  },
                                );
                              }

                              return RawGestureDetector(
                                gestures: gestures,
                                child: Listener(
                                  onPointerDown: (event) {
                                    if (_isStylus(event.kind)) {
                                      setState(() {
                                        _activeStylusPointers.add(event.pointer);
                                      });
                                      if (_isDrawingTool) _onInkDown();
                                    } else if (event.kind == PointerDeviceKind.touch &&
                                        CapacitiveStylusService().classifyTouchAsStylus(event)) {
                                      // Capacitive stylus touch → treat like active stylus for
                                      // scroll/zoom gating purposes
                                      setState(() {
                                        _activeStylusPointers.add(event.pointer);
                                      });
                                      if (_isDrawingTool) _onInkDown();
                                    } else if (event.kind == PointerDeviceKind.touch) {
                                      if (!_phoneDrawingMode) {
                                        _onStudentManualScrollStarted();
                                      } else {
                                        _onInkDown();
                                      }
                                    } else if (event.kind == PointerDeviceKind.mouse &&
                                        _isDrawingTool) {
                                      _onInkDown();
                                    }
                                  },
                                  onPointerUp: (event) {
                                    _onInkUp();
                                    if (_activeStylusPointers
                                        .contains(event.pointer)) {
                                      setState(() {
                                        _activeStylusPointers
                                            .remove(event.pointer);
                                      });
                                    }
                                  },
                                  onPointerCancel: (event) {
                                    _onInkUp();
                                    if (_activeStylusPointers
                                        .contains(event.pointer)) {
                                      setState(() {
                                        _activeStylusPointers
                                            .remove(event.pointer);
                                      });
                                    }
                                  },
                                  onPointerSignal: (pointerSignal) {
                                    if (pointerSignal is PointerScrollEvent) {
                                      GestureBinding.instance.pointerSignalResolver
                                          .register(pointerSignal, (event) {
                                        if (event is PointerScrollEvent) {
                                          final double scrollDeltaY =
                                              event.scrollDelta.dy;
                                          final double scrollDeltaX =
                                              event.scrollDelta.dx;
                                          if (scrollDeltaY != 0 ||
                                              scrollDeltaX != 0) {
                                            _onStudentManualScrollStarted();
                                            _onStudentManualScrollEnded();
                                            final currentMatrix =
                                                _transformationController.value;
                                            final translation =
                                                currentMatrix.getTranslation();
                                            final scale = currentMatrix
                                                .getMaxScaleOnAxis();

                                            final contentHeight =
                                                _contentHeight(pageWidth);
                                            final verticalBounds =
                                                _translationBounds(contentHeight,
                                                    viewportHeight, scale);
                                            final horizontalBounds =
                                                _translationBounds(
                                                    _contentWidth(pageWidth), viewportWidth, scale);

                                            final double newY = (translation.y -
                                                    scrollDeltaY)
                                                .clamp(verticalBounds.min,
                                                    verticalBounds.max)
                                                .toDouble();
                                            final double newX = (translation.x -
                                                    scrollDeltaX)
                                                .clamp(horizontalBounds.min,
                                                    horizontalBounds.max)
                                                .toDouble();

                                            final newMatrix =
                                                Matrix4.copy(currentMatrix)
                                                  ..setTranslationRaw(
                                                      newX, newY, translation.z);
                                            _transformationController.value =
                                              newMatrix;
                                          }
                                        }
                                      });
                                    }
                                  },
                                  child: InteractiveViewer(
                                    key: _viewportKey,
                                    transformationController:
                                        _transformationController,
                                    panEnabled: false,
                                    scaleEnabled: !_phoneDrawingMode &&
                                        !(_isDrawingTool &&
                                            _activeStylusPointers.isNotEmpty),
                                    boundaryMargin: EdgeInsets.zero,
                                    minScale: 0.5,
                                    maxScale: _kMaxZoom,
                                    alignment: Alignment.topLeft,
                                    constrained: false,
                                    onInteractionStart: (details) {
                                      _onStudentManualScrollStarted();
                                    },
                                    onInteractionUpdate: (details) {
                                      // Pinch (not a two-finger pan).
                                      if (details.pointerCount >= 2 &&
                                          (details.scale - 1).abs() > 0.01) {
                                        _flashZoomIndicator();
                                      }
                                    },
                                    onInteractionEnd: (details) {
                                      _onStudentManualScrollEnded();
                                    },
                                    child: Padding(
                                      key: _contentKey,
                                      // With a practice page at the end it
                                      // fills the screen to the bottom.
                                      padding: EdgeInsets.fromLTRB(8, 8, 8,
                                          widget.trailingBuilder != null ? 8 : 100),
                                      child: SizedBox(
                                        width: pageWidth,
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.center,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            for (var index = 0;
                                                index < totalPages;
                                                index++) ...[
                                              Builder(builder: (context) {
                                                final pageNum = index + 1;
                                                return Padding(
                                                  key: _pageKeys[pageNum],
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                          vertical: 6),
                                                  child: _buildPdfPageCanvas(
                                                      index,
                                                      isDark,
                                                      isSmallPhone),
                                                );
                                              }),
                                            ],
                                            if (widget.trailingBuilder != null &&
                                                !_isRecordingLecture)
                                              Padding(
                                                key: _trailingKey,
                                                padding: const EdgeInsets.only(
                                                    top: 18, bottom: 6),
                                                child: widget.trailingBuilder!(
                                                    context,
                                                    pageWidth,
                                                    viewportHeight - 24),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                          // Sticky Docked Audio Bar (when active lecture recording or active sound is scrolled out of view under toolbar)
                          Positioned(
                            top: 8,
                            left: 0,
                            right: 0,
                            child: AnimatedSlide(
                              offset: (_isDockedAudioVisible && (_activeLectureRecording != null || _activeSound != null))
                                  ? Offset.zero
                                  : const Offset(0, -0.4),
                              duration: const Duration(milliseconds: 250),
                              curve: Curves.easeOutCubic,
                              child: AnimatedOpacity(
                                opacity: (_isDockedAudioVisible && (_activeLectureRecording != null || _activeSound != null))
                                    ? 1.0
                                    : 0.0,
                                duration: const Duration(milliseconds: 200),
                                child: IgnorePointer(
                                  ignoring: !(_isDockedAudioVisible && (_activeLectureRecording != null || _activeSound != null)),
                                  child: _activeLectureRecording != null
                                      ? Center(
                                          child: _buildDockedLecturePlayer(
                                            _activeLectureRecording!,
                                            isDark,
                                            compact,
                                            _canManageLectures(provider),
                                          ),
                                        )
                                      : (_activeSound != null
                                          ? Center(
                                              child: _buildDockedAudioPlayer(
                                                _activeSound!,
                                                isDark,
                                                compact,
                                              ),
                                            )
                                          : const SizedBox.shrink()),
                                ),
                              ),
                            ),
                          ),
                          // Floating Lecture Recording Bar for Admin/Owner
                          // (small phones only; tablets show it in the header)
                          if (_isRecordingLecture && isSmallPhone)
                            Positioned(
                              bottom: 24,
                              left: 0,
                              right: 0,
                              child: Center(
                                child: PdfLectureRecordingBar(
                                  elapsed: _lectureRecordDuration,
                                  isPaused: _isPausedLecture,
                                  pageNumber: _recordingPageNumber,
                                  isSaving: _isSavingLecture,
                                  onPauseResume: _pauseResumeLectureRecording,
                                  onFinish: _finishAndSaveLectureRecording,
                                  onCancel: _cancelLectureRecording,
                                  onRewind: LectureAudioJoiner.isSupported
                                      ? _openLectureRewind
                                      : null,
                                ),
                              ),
                            ),
                          // Pinch-zoom %: shown for a moment, then fades.
                          Positioned(
                            bottom: (_isRecordingLecture && isSmallPhone)
                                ? 100
                                : 76,
                            left: 0,
                            right: 0,
                            child: IgnorePointer(
                              child: ValueListenableBuilder<bool>(
                                valueListenable: _zoomIndicatorVisible,
                                builder: (context, visible, _) =>
                                    AnimatedOpacity(
                                  opacity: visible ? 1 : 0,
                                  duration: Duration(
                                      milliseconds: visible ? 120 : 350),
                                  child: AnimatedScale(
                                    scale: visible ? 1 : 0.92,
                                    duration:
                                        const Duration(milliseconds: 160),
                                    child: Center(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 14, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: isDark
                                              ? const Color(0xFF242038)
                                              : Colors.white,
                                          borderRadius:
                                              BorderRadius.circular(30),
                                          border: Border.all(
                                            color: const Color(0xFF7C5CFC)
                                                .withValues(alpha: 0.35),
                                          ),
                                          boxShadow: const [
                                            BoxShadow(
                                                color: Colors.black26,
                                                blurRadius: 10),
                                          ],
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(Icons.zoom_in_rounded,
                                                size: 16,
                                                color: Color(0xFF7C5CFC)),
                                            const SizedBox(width: 6),
                                            Text(
                                              '${(controller.zoom * 100).round()}%',
                                              style: TextStyle(
                                                fontFamily: 'Cairo',
                                                fontWeight: FontWeight.bold,
                                                fontSize: 14,
                                                color: isDark
                                                    ? Colors.white
                                                    : Colors.black,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // Scroll bar on the right edge, above the flip
                          // button (see _kFlipButtonHeight). Only the thumb
                          // takes touches; the rest of the strip lets them
                          // through to the page.
                          if (!_isRecordingLecture && totalPages > 0 && !_showPageThumbs)
                            Positioned(
                              top: lockScroll ? 40 : 10,
                              bottom: 12 + _kFlipButtonHeight + 10,
                              right: 0,
                              width: 26,
                              child: ValueListenableBuilder<bool>(
                                valueListenable: _scrollUiVisible,
                                builder: (context, visible, child) =>
                                    IgnorePointer(
                                  ignoring: !visible,
                                  child: AnimatedOpacity(
                                    opacity: visible ? 1 : 0,
                                    duration: Duration(
                                        milliseconds: visible ? 150 : 350),
                                    child: child,
                                  ),
                                ),
                                child: LayoutBuilder(
                                  builder: (context, track) =>
                                      ValueListenableBuilder<(double, double)>(
                                    valueListenable: _scrollMetrics,
                                    builder: (context, m, _) =>
                                        _buildScrollBar(
                                            isDark, track.maxHeight, m.$1, m.$2),
                                  ),
                                ),
                              ),
                            ),
                          // Flip button, fixed in the bottom-right corner.
                          if (!_isRecordingLecture && totalPages > 0 && !_showPageThumbs)
                            Positioned(
                              right: 4,
                              bottom: 12,
                              width: 34,
                              height: _kFlipButtonHeight,
                              child: AnimatedBuilder(
                                animation: Listenable.merge(
                                    [_scrollUiVisible, _penResting]),
                                builder: (context, child) {
                                  final visible = _scrollUiVisible.value ||
                                      (lockScroll && _penResting.value);
                                  return IgnorePointer(
                                    ignoring: !visible,
                                    child: AnimatedOpacity(
                                      opacity: visible ? 1 : 0,
                                      duration: Duration(
                                          milliseconds: visible ? 150 : 350),
                                      child: child,
                                    ),
                                  );
                                },
                                child: _buildFlipButton(
                                  isDark: isDark,
                                  currentPageNum: currentPageNum,
                                  totalPages: totalPages,
                                ),
                              ),
                            ),
                          // Page thumbnails panel (right side), slides in
                          // from the edge.
                          Positioned(
                            top: 0,
                            bottom: 0,
                            right: 0,
                            width: PdfPageThumbsPanel.widthFor(context),
                            child: IgnorePointer(
                              ignoring: !_showPageThumbs,
                              child: AnimatedSlide(
                                offset: _showPageThumbs
                                    ? Offset.zero
                                    : const Offset(1.05, 0),
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutCubic,
                                // Built only while open: a closed panel
                                // renders no thumbnails.
                                child: _showPageThumbs
                                    ? PdfPageThumbsPanel(
                                        isDark: isDark,
                                        totalPages: totalPages,
                                        currentIndex: _currentPageIndex,
                                        controller: _thumbScroll,
                                        thumbFor: _thumbFor,
                                        onPageTap: _scrollToPage,
                                      )
                                    : const SizedBox.expand(),
                              ),
                            ),
                          ),
                          // Pen mode active indicator on small phones
                          if (lockScroll)
                            Positioned(
                              top: 8,
                              right: 8,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF5B35F5),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.lock, color: Colors.white, size: 12),
                                    SizedBox(width: 4),
                                    Text(
                                      'وضع الرسم',
                                      style: TextStyle(
                                        fontFamily: 'Cairo',
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          // 3D viewer layer (one shared WebView, outside the
                          // InteractiveViewer). Empty for PDFs without boxes.
                          if (_anatomy3d != null && _anatomy3d!.hasWidgets)
                            Positioned.fill(
                              child: AnatomyOverlayLayer(
                                session: _anatomy3d!..dark = isDark,
                                isDark: isDark,
                                resolveInlineRect: _anatomyInlineRect,
                                onGoToPage: (page) => _scrollToPage(page - 1),
                              ),
                            ),
                        ],
                      ),)
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildPdfPageCanvas(int index, bool isDark, bool isSmallPhone) {
    final pageNum = index + 1;
    final pageSize = _pageSizes[pageNum] ?? _pageSizes[1] ?? const Size(595, 842);
    final double pdfW = pageSize.width;
    final double pdfH = pageSize.height;
    final double aspect = pdfW / pdfH;

    // Sliding Window: Only mount full image & heavy layers for active window (2 pages above, 8 pages below)
    final bool isWithinWindow = (pageNum >= _currentPageIndex - 1 && pageNum <= _currentPageIndex + 9);

    if (!isWithinWindow) {
      return AspectRatio(
        aspectRatio: aspect,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF1E1B2E) : Colors.white,
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 4)],
          ),
        ),
      );
    }

    final cachedBytes = _pageCache[pageNum];

    if (cachedBytes == null) {
      _ensurePageLoaded(pageNum);
      return AspectRatio(
        aspectRatio: aspect,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF1E1B2E) : Colors.white,
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 4)],
          ),
          child: const Center(
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF7C5CFC)),
            ),
          ),
        ),
      );
    }

    // O(1) instant lookup for lecturer strokes on this page
    final List<SlideStroke> pageLecturerStrokes = _activeLectureRecording != null
        ? (_activeLectureRecording!.strokesData[pageNum] ?? const [])
        : (_lectureStrokesByPage[pageNum] ?? const []);

    final provider = Provider.of<AppProvider>(context, listen: false);

    // O(1) instant lookup for sound annotations on this page
    final pageSounds = _soundsByPage[pageNum] ?? const [];

    return AspectRatio(
      aspectRatio: aspect,
      child: FittedBox(
        fit: BoxFit.contain,
        child: SizedBox(
          key: _pageCanvasKeys.putIfAbsent(
              pageNum, () => GlobalKey(debugLabel: 'pdf_canvas_$pageNum')),
          width: pdfW,
          height: pdfH,
          child: Stack(
            children: [
              // 1. The rendered PDF page image (base resolution)
              Positioned.fill(
                child: Image.memory(
                  cachedBytes,
                  fit: BoxFit.fill,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.high,
                ),
              ),

              // 1a. Sharp zoom tile: only the visible area, at screen resolution
              if (_zoomTiles[pageNum] != null)
                Positioned.fromRect(
                  rect: _zoomTiles[pageNum]!.rect,
                  child: IgnorePointer(
                    child: RawImage(
                      image: _zoomTiles[pageNum]!.image,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),

              // 1b. Transparent text-selection overlay (PAN mode only — hidden
              //     when any drawing tool is active so strokes are not blocked)
              if (!_isDrawingTool && _pageTextLines.containsKey(pageNum))
                Positioned.fill(
                  child: PdfTextSelectionLayer(
                    pdfPageWidth: pdfW,
                    pdfPageHeight: pdfH,
                    textLines: _pageTextLines[pageNum]!,
                  ),
                ),

              // 2. Synchronized Lecturer Notes (Notability Effect: Dimmed when in future, vivid on reach, pulse highlight on seek)
              // Hidden during active recording to avoid old strokes showing during new session, or when student toggles annotations off
              if (_showLectureAnnotations && pageLecturerStrokes.isNotEmpty && !_isRecordingLecture)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: PdfLecturerNotesPainter(
                        strokes: pageLecturerStrokes,
                        currentAudioMs: _activeLectureRecording != null
                            ? _currentPosition.inMilliseconds
                            : null,
                        highlightedStrokeId: _highlightedStrokeId,
                        highlightProgress: _strokeHighlightController.value,
                      ),
                    ),
                  ),
                ),

              // 2b. Live Lecturer Notes drawn during active recording session
              if (_isRecordingLecture && (_recordingStrokes[pageNum]?.isNotEmpty ?? false))
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: PdfLecturerNotesPainter(
                        strokes: _recordingStrokes[pageNum]!,
                        currentAudioMs: null, // Full opacity
                      ),
                    ),
                  ),
                ),

              // 3. User Drawing layer & interactive gestures
              Positioned.fill(
                child: _PdfDrawingOverlay(
                  controller: controller,
                  index: index,
                  isDark: isDark,
                  isSmallPhone: isSmallPhone,
                  isRecordingLecture: _isRecordingLecture,
                  getAudioTimeMs: () => _recordNowMs,
                  onStrokeCompleted: (stroke) {
                    if (_isRecordingLecture) {
                      // Eraser strokes are kept too: the painter hides the
                      // strokes they touch from that moment (never draws them).
                      // A new list each time so the painter's erase cache
                      // and repaint see the change.
                      setState(() {
                        _recordingStrokes[pageNum] = [
                          ...?_recordingStrokes[pageNum],
                          stroke,
                        ];
                      });
                    }
                  },
                  onLaserDotMoved: (pos) => _onLaserDotMoved(pageNum, pos),
                  onLaserDotEnded: () => _onLaserDotEnded(pageNum),
                  onLaserTrailStarted: (pos) => _onLaserTrailStarted(pageNum, pos),
                  onLaserTrailMoved: (pos) => _onLaserTrailMoved(pageNum, pos),
                  onLaserTrailEnded: () => _onLaserTrailEnded(pageNum),
                  onTapCanvas: (localPos) {
                    if (_showLectureAnnotations && pageLecturerStrokes.isNotEmpty) {
                      final tapped = PdfLecturerNotesPainter.findTappedStroke(
                        pageLecturerStrokes,
                        localPos,
                      );
                      if (tapped != null && tapped.audioTimeMs != null) {
                        PdfLectureRecording? targetRec = _activeLectureRecording;
                        if (targetRec == null ||
                            !(targetRec.strokesData[pageNum]?.any((s) => s.id == tapped.id) ?? false)) {
                          targetRec = _lectureRecordings.where((r) =>
                              r.strokesData[pageNum]?.any((s) => s.id == tapped.id) ?? false).firstOrNull;
                        }
                        if (targetRec != null) {
                          _seekToLectureStroke(targetRec, tapped);
                        }
                      }
                    }
                  },
                  onLongPressCanvas: (localPos) {
                    if (_canManageLectures(provider) && !_isRecordingLecture) {
                      _promptStartLectureRecording(pageNum, localPos.dx, localPos.dy);
                    }
                  },
                ),
              ),

              // 4. Laser Pointer Layer (Pulsing Laser Dot & Vanishing Laser Trail)
              // Only shown if _showLectureAnnotations is true (or during active teacher interaction/recording)
              if (_showLectureAnnotations || _isRecordingLecture || _activeLectureRecording == null)
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: PdfLaserPainter(
                        activeLaserDot: (_liveLaserPage == pageNum) ? _liveLaserDot : null,
                        pulsePhase: _laserPulseController.value,
                        activeTrails: _activeLaserTrails.where((t) => t.pageNumber == pageNum).toList(),
                        currentTimestampMs: _activeLectureRecording != null
                            ? _currentPosition.inMilliseconds
                            : DateTime.now().millisecondsSinceEpoch,
                        currentDrawingTrail: (_liveLaserPage == pageNum) ? _currentDrawingTrail : null,
                        laserDotScale: _liveLaserScale,
                        currentTrailScale: _currentTrailScale,
                      ),
                    ),
                  ),
                ),

              // 5. Lecture Recording Overlays & Badges
              for (final rec in _lectureRecordings.where((r) => r.pageNumber == pageNum))
                _buildLectureRecordingOverlay(rec, pdfW, pdfH, _canManageLectures(provider)),

              // 6. Sound annotation overlays
              for (final sound in pageSounds)
                _buildSoundAnnotationOverlay(sound, pdfW, pdfH),

              // 7. 3D model boxes: "3D" badge (+ snapshot while live inline).
              //    The 2D image is the PDF itself, so nothing else is drawn.
              if (_anatomy3d != null)
                for (final box in _anatomy3d!.widgetsOnPage(pageNum))
                  Positioned.fromRect(
                    rect: box.rect,
                    child: PdfWidgetBox(
                      box: box,
                      session: _anatomy3d!,
                      screenScale: _lastPageWidth > 0 ? _lastPageWidth / pdfW : 1,
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }

  /// Right-edge scroll bar: a thin purple track with a purple thumb at
  /// [fraction] of the way down; its length shows how much of the document
  /// fits on screen ([ratio]). The thumb is 26 wide to grab, 7 wide to see.
  Widget _buildScrollBar(
      bool isDark, double trackH, double fraction, double ratio) {
    if (ratio >= 0.999 || trackH <= 0) return const SizedBox.shrink();
    const accent = Color(0xFF7C5CFC);
    final thumbH = (trackH * ratio).clamp(44.0, trackH).toDouble();
    final travel = trackH - thumbH;
    return Stack(children: [
      Positioned(
        top: 0,
        bottom: 0,
        right: 6,
        width: 5,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: accent.withValues(alpha: isDark ? 0.24 : 0.16),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
      ),
      Positioned(
        top: fraction * travel,
        height: thumbH,
        left: 0,
        right: 0,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onVerticalDragStart: (_) {
            _draggingScrollBar = true;
            _scrollUiTimer?.cancel();
            _scrollDragFraction = _scrollMetrics.value.$1;
            _onStudentManualScrollStarted();
          },
          onVerticalDragUpdate: (d) {
            if (travel <= 0) return;
            _scrollDragFraction =
                (_scrollDragFraction + d.delta.dy / travel).clamp(0.0, 1.0);
            _scrollToFraction(_scrollDragFraction);
          },
          onVerticalDragEnd: (_) {
            _draggingScrollBar = false;
            _showScrollUi();
            _onStudentManualScrollEnded();
          },
          onVerticalDragCancel: () {
            _draggingScrollBar = false;
            _showScrollUi();
          },
          child: Align(
            alignment: Alignment.centerRight,
            child: Container(
              width: 7,
              margin: const EdgeInsets.only(right: 5),
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        ),
      ),
    ]);
  }

  /// Bottom-right flip button: ▲, page, line, total, ▼. Arrows flip one
  /// page; the button itself never moves.
  Widget _buildFlipButton({
    required bool isDark,
    required int currentPageNum,
    required int totalPages,
  }) {
    const accent = Color(0xFF7C5CFC);
    final fg = isDark ? Colors.white : const Color(0xFF1E1E50);
    final muted = isDark ? Colors.white60 : const Color(0xFF64748B);
    final canUp = _currentPageIndex > 0;
    final canDown = _currentPageIndex < totalPages - 1;

    Widget arrow(IconData icon, bool enabled, VoidCallback onTap) =>
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: SizedBox(
            height: 26,
            child: Icon(icon,
                size: 20,
                color: enabled ? accent : muted.withValues(alpha: 0.35)),
          ),
        );

    // The decorated box takes every touch on it, so taps between the
    // arrows never reach the page under the button.
    return Container(
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF242038) : Colors.white,
          borderRadius: BorderRadius.circular(17),
          border: Border.all(color: accent.withValues(alpha: 0.30)),
          boxShadow: const [
            BoxShadow(color: Colors.black26, blurRadius: 8),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            arrow(Icons.keyboard_arrow_up_rounded, canUp,
                () => _scrollToPage(_currentPageIndex - 1)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '$currentPageNum',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                    height: 1.2,
                    color: fg,
                  ),
                ),
              ),
            ),
            Container(
              width: 14,
              height: 1,
              color: muted.withValues(alpha: 0.5),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '$totalPages',
                  style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 10,
                    height: 1.2,
                    color: muted,
                  ),
                ),
              ),
            ),
            arrow(Icons.keyboard_arrow_down_rounded, canDown,
                () => _scrollToPage(_currentPageIndex + 1)),
          ],
        ),
    );
  }

  /// Screen rect (in the 3D overlay layer's coordinates) of a box, from its
  /// page canvas whose local coordinates are PDF points.
  /// Tablets: while a 3D box is open its tools sit in a rail on the left and
  /// the PDF moves aside (the rail has zero width otherwise).
  Widget _withAnatomyRail(bool isDark, Widget pdfArea) {
    final anatomy = _anatomy3d;
    if (anatomy == null || !anatomy.hasWidgets) return pdfArea;
    return Row(
      children: [
        Anatomy3DSideRail(session: anatomy, isDark: isDark),
        Expanded(child: pdfArea),
      ],
    );
  }

  /// PDF drawing tool -> 3D pen: inside the open 3D box it paints the model
  /// surface only (the PDF page under the box is not written on); outside
  /// the box the PDF pen draws on the page as usual.
  void _syncAnatomyPen() {
    final a = _anatomy3d;
    if (a == null) return;
    final t = controller.selectedTool;
    final tool = t == WorkspaceTool.pen
        ? 'pen'
        : t == WorkspaceTool.highlighter
            ? 'highlighter'
            : t == WorkspaceTool.eraser
                ? 'eraser'
                : null;
    final stylus = CapacitiveStylusService();
    final touchPaints = !mounted ||
        MediaQuery.sizeOf(context).width < 600 ||
        stylus.isTouchDrawingMode ||
        stylus.isFingerDrawingMode;
    a.setPenTool(
      tool,
      color: controller.selectedColor,
      size: (controller.strokeWidth * 2).clamp(2.0, 24.0).toDouble(),
      touchPaints: touchPaints,
    );
  }

  File? _lecture3DTrackFile(String recordingId) {
    final dir = _lecturesDirPath ?? _cacheDirPath;
    return dir == null ? null : File('$dir/lecture_${recordingId}_3d.json');
  }

  Future<void> _writeLecture3DTrack(String recordingId, List<Map<String, dynamic>> events) async {
    try {
      await _lecture3DTrackFile(recordingId)?.writeAsString(jsonEncode(events));
    } catch (_) {}
  }

  /// 3D track of a lecture: from the device, else from the server (then kept).
  Future<void> _loadLecture3DTrack(PdfLectureRecording rec) async {
    final a = _anatomy3d;
    if (a == null) return;
    a.setReplayTrack(null);
    if (!a.hasWidgets) return;
    List<Map<String, dynamic>>? events;
    try {
      final f = _lecture3DTrackFile(rec.id);
      if (f != null && await f.exists()) {
        final list = jsonDecode(await f.readAsString());
        if (list is List) {
          events = list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        }
      }
    } catch (_) {}
    if (events == null) {
      events = await a.fetchTrack(rec.id);
      if (events != null) unawaited(_writeLecture3DTrack(rec.id, events));
    }
    if (!mounted || _activeLectureRecording?.id != rec.id) return;
    a.setReplayTrack(events);
  }

  Rect? _anatomyInlineRect(Pdf3DWidget box, RenderBox layerBox) {
    final ro = _pageCanvasKeys[box.pageNumber]?.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
    try {
      final tl = ro.localToGlobal(box.rect.topLeft, ancestor: layerBox);
      final br = ro.localToGlobal(box.rect.bottomRight, ancestor: layerBox);
      return Rect.fromPoints(tl, br);
    } catch (_) {
      return null;
    }
  }

  /// Colour of the page around a 3D box (median of a ring just inside the
  /// box edge), so the inline viewer blends into the page/figure panel.
  Future<Color?> _anatomyPageColor(Pdf3DWidget box) async {
    final bytes = _pageCache[box.pageNumber];
    final pageSize = _pageSizes[box.pageNumber];
    if (bytes == null || pageSize == null) return null;
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 320);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    try {
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return null;
      final sx = img.width / pageSize.width;
      final sy = img.height / pageSize.height;
      final r = Rect.fromLTRB(box.rect.left * sx, box.rect.top * sy, box.rect.right * sx, box.rect.bottom * sy);
      final inset = math.max(2.0, r.shortestSide * 0.04);
      final ring = r.deflate(inset);
      if (ring.width < 2 || ring.height < 2) return null;
      final rs = <int>[], gs = <int>[], bs = <int>[];
      void sample(double x, double y) {
        final px = x.round().clamp(0, img.width - 1);
        final py = y.round().clamp(0, img.height - 1);
        final i = (py * img.width + px) * 4;
        rs.add(data.getUint8(i));
        gs.add(data.getUint8(i + 1));
        bs.add(data.getUint8(i + 2));
      }

      for (double x = ring.left; x <= ring.right; x += 2) {
        sample(x, ring.top);
        sample(x, ring.bottom);
      }
      for (double y = ring.top; y <= ring.bottom; y += 2) {
        sample(ring.left, y);
        sample(ring.right, y);
      }
      int median(List<int> v) => (v..sort())[v.length ~/ 2];
      return Color.fromARGB(255, median(rs), median(gs), median(bs));
    } finally {
      img.dispose();
      codec.dispose();
    }
  }
}

/// A sharp render of the visible part of one page while zoomed.
class _ZoomTile {
  _ZoomTile(this.image, this.rect);

  final ui.Image image;

  /// Area of the page covered by [image], in PDF points.
  final Rect rect;
}

class _PdfDrawingOverlay extends StatefulWidget {
  final SlideWorkspaceController controller;
  final int index;
  final bool isDark;
  final bool isSmallPhone;
  final bool isRecordingLecture;
  final int Function()? getAudioTimeMs;
  final ValueChanged<SlideStroke>? onStrokeCompleted;
  final ValueChanged<Offset>? onLaserDotMoved;
  final VoidCallback? onLaserDotEnded;
  final ValueChanged<Offset>? onLaserTrailStarted;
  final ValueChanged<Offset>? onLaserTrailMoved;
  final VoidCallback? onLaserTrailEnded;
  final ValueChanged<Offset>? onTapCanvas;
  final ValueChanged<Offset>? onLongPressCanvas;

  const _PdfDrawingOverlay({
    required this.controller,
    required this.index,
    required this.isDark,
    required this.isSmallPhone,
    this.isRecordingLecture = false,
    this.getAudioTimeMs,
    this.onStrokeCompleted,
    this.onLaserDotMoved,
    this.onLaserDotEnded,
    this.onLaserTrailStarted,
    this.onLaserTrailMoved,
    this.onLaserTrailEnded,
    this.onTapCanvas,
    this.onLongPressCanvas,
  });

  @override
  State<_PdfDrawingOverlay> createState() => _PdfDrawingOverlayState();
}

class _PdfDrawingOverlayState extends State<_PdfDrawingOverlay> {
  final GlobalKey _canvasKey = GlobalKey();
  int? _activePointer;
  PointerDeviceKind? _activeKind;
  int _touchEpochAtStart = 0; // finger drawing mode: see CapacitiveStylusService

  SlideWorkspaceController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(_PdfDrawingOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (widget.index < 0 || widget.index >= controller.slides.length) {
      return const SizedBox.shrink();
    }
    final slide = controller.slides[widget.index];
    final isCurrent = widget.index == controller.currentIndex;

    final canDraw = _canDraw;
    return GestureDetector(
      behavior: canDraw ? HitTestBehavior.deferToChild : HitTestBehavior.translucent,
      onTapUp: (details) {
        if (!canDraw) {
          widget.onTapCanvas?.call(details.localPosition);
        }
      },
      onLongPressStart: (details) {
        if (!canDraw) {
          widget.onLongPressCanvas?.call(details.localPosition);
        }
      },
      child: Listener(
        behavior: canDraw ? HitTestBehavior.opaque : HitTestBehavior.translucent,
        onPointerDown: canDraw
            ? (event) {
                unawaited(_handlePointerDown(event));
              }
            : null,
        onPointerMove: canDraw ? _handlePointerMove : null,
        onPointerUp: canDraw ? _handlePointerUp : null,
        onPointerCancel: canDraw ? _handlePointerUp : null,
        child: Stack(
          key: _canvasKey,
          fit: StackFit.expand,
          children: [
            // Transparent layer to guarantee full pointer hit testing across whole canvas when drawing tool is active
            if (canDraw)
              const Positioned.fill(
                child: ColoredBox(color: Colors.transparent),
              ),
            // Render existing user strokes (keep visible during lecture recording, only skip during passive replay)
            for (final obj in (slide.strokes.toList()
              ..sort((a, b) {
                final cmp = a.zIndex.compareTo(b.zIndex);
                if (cmp != 0) return cmp;
                return a.creationTime.compareTo(b.creationTime);
              })))
              if (obj is SlideStroke && obj.audioTimeMs != null)
                const SizedBox.shrink()
              else
                WorkspaceRendererRegistry.render(
                  context: context,
                  object: obj,
                  controller: controller,
                  isSelected: isCurrent && controller.selectedObjectId == obj.id,
                  onSelected: () {
                    if (widget.index != controller.currentIndex) {
                      controller.goToSlide(widget.index, clearHistory: false);
                    }
                    controller.selectObject(obj.id);
                  },
                  onUpdate: (updated) {
                    controller.onInteractionFinished(updated);
                  },
                  onDelete: () {
                    controller.deleteWorkspaceObject(obj.id);
                    controller.selectObject(null);
                  },
                ),
            // Render active live strokes drawing
            if (isCurrent)
              IgnorePointer(
                child: RepaintBoundary(
                  child: CustomPaint(
                    painter: DrawingLayerPainter(
                      strokes: const [],
                      activeStroke: controller.activeStroke,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _handlePointerDown(PointerDownEvent event) async {
    if (!_canDraw || !_isPrimaryMouseButton(event)) return;

    final fingerDrawing = (MediaQuery.sizeOf(context).width < 600 ||
            CapacitiveStylusService().isTouchDrawingMode) &&
        event.kind == PointerDeviceKind.touch;

    // Capacitive stylus: a touch that passes the classifier counts as stylus
    final capStylusService = CapacitiveStylusService();
    final isCapacitiveStylus = event.kind == PointerDeviceKind.touch &&
        capStylusService.classifyTouchAsStylus(event);

    if (!_isStylus(event.kind) &&
        !isCapacitiveStylus &&
        event.kind != PointerDeviceKind.mouse &&
        !fingerDrawing) {
      return;
    }

    // Finger drawing mode: only one touch may draw. A second finger or the
    // palm drops the touch stroke instead of leaving a scribble.
    if (event.kind == PointerDeviceKind.touch &&
        capStylusService.isFingerDrawingMode &&
        capStylusService.hasOtherTouches(event.pointer)) {
      _cancelTouchStroke();
      return;
    }

    if (widget.index != controller.currentIndex) {
      controller.goToSlide(widget.index, clearHistory: false);
      final repo = controller.repository as _PdfSlideRepository;
      repo.mainRepository.savePdfLastOpenedPage(repo.pdfId, repo.stationId, widget.index + 1);
    }

    // Laser pointer tools bypass normal stroke drawing
    if (controller.selectedTool == WorkspaceTool.laserDot) {
      final pt = _toSlidePoint(event.position);
      _activePointer = event.pointer;
      _activeKind = event.kind;
      _touchEpochAtStart = capStylusService.multiTouchEpoch;
      widget.onLaserDotMoved?.call(pt);
      return;
    }
    if (controller.selectedTool == WorkspaceTool.laserTrail) {
      final pt = _toSlidePoint(event.position);
      _activePointer = event.pointer;
      _activeKind = event.kind;
      _touchEpochAtStart = capStylusService.multiTouchEpoch;
      widget.onLaserTrailStarted?.call(pt);
      return;
    }

    // Treat capacitive stylus or true stylus as high-priority input
    final incomingIsStylus = _isStylus(event.kind) ||
        (event.kind == PointerDeviceKind.touch &&
            CapacitiveStylusService().classifyTouchAsStylus(event));
    final activeIsStylus = _isStylus(_activeKind) ||
        (event.kind == PointerDeviceKind.touch &&
            CapacitiveStylusService().classifyTouchAsStylus(event));
    if (_activePointer != null) {
      if (incomingIsStylus && !activeIsStylus) {
        if (capStylusService.isFingerDrawingMode &&
            _activeKind == PointerDeviceKind.touch) {
          _cancelTouchStroke(); // palm under the pencil: drop it
        } else {
          await controller.endStroke();
        }
      } else {
        return;
      }
    }

    _activePointer = event.pointer;
    _activeKind = event.kind;
    _touchEpochAtStart = capStylusService.multiTouchEpoch;
    final audioTime = widget.isRecordingLecture ? widget.getAudioTimeMs?.call() : null;
    controller.startStroke(
      _toSlidePoint(event.position),
      event.kind,
      pressure: event.pressure,
      audioTimeMs: audioTime,
    );
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointer) return;
    if (_touchStrokeInterrupted) {
      _cancelTouchStroke();
      return;
    }
    if (controller.selectedTool == WorkspaceTool.laserDot) {
      widget.onLaserDotMoved?.call(_toSlidePoint(event.position));
      return;
    }
    if (controller.selectedTool == WorkspaceTool.laserTrail) {
      widget.onLaserTrailMoved?.call(_toSlidePoint(event.position));
      return;
    }
    controller.appendStrokePoint(_toSlidePoint(event.position), event.pressure);
  }

  void _handlePointerUp(PointerEvent event) {
    if (event.pointer != _activePointer) return;
    if (_touchStrokeInterrupted) {
      _cancelTouchStroke();
      return;
    }
    _activePointer = null;
    _activeKind = null;

    if (controller.selectedTool == WorkspaceTool.laserDot) {
      widget.onLaserDotEnded?.call();
      return;
    }
    if (controller.selectedTool == WorkspaceTool.laserTrail) {
      widget.onLaserTrailEnded?.call();
      return;
    }

    final currentStroke = controller.activeStroke.value;
    if (currentStroke != null && widget.onStrokeCompleted != null) {
      widget.onStrokeCompleted!(currentStroke);
    }
    unawaited(controller.endStroke());
  }

  bool get _canDraw =>
      controller.selectedTool == WorkspaceTool.pen ||
      controller.selectedTool == WorkspaceTool.highlighter ||
      controller.selectedTool == WorkspaceTool.eraser ||
      controller.selectedTool == WorkspaceTool.laserDot ||
      controller.selectedTool == WorkspaceTool.laserTrail;

  /// Finger drawing mode: another touch landed while this touch stroke was
  /// in progress (possibly on another page).
  bool get _touchStrokeInterrupted =>
      _activeKind == PointerDeviceKind.touch &&
      CapacitiveStylusService().isFingerDrawingMode &&
      CapacitiveStylusService().multiTouchEpoch != _touchEpochAtStart;

  /// Drops the current touch stroke (or laser) without saving it.
  void _cancelTouchStroke() {
    if (_activePointer == null || _activeKind != PointerDeviceKind.touch) {
      return;
    }
    _activePointer = null;
    _activeKind = null;
    if (controller.selectedTool == WorkspaceTool.laserDot) {
      widget.onLaserDotEnded?.call();
    } else if (controller.selectedTool == WorkspaceTool.laserTrail) {
      widget.onLaserTrailEnded?.call();
    } else {
      controller.cancelStroke();
    }
  }

  bool _isPrimaryMouseButton(PointerDownEvent event) =>
      event.kind != PointerDeviceKind.mouse ||
      event.buttons == kPrimaryMouseButton;

  bool _isStylus(PointerDeviceKind? kind) =>
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;
  // Note: capacitive stylus (PointerDeviceKind.touch) is classified separately.

  Offset _toSlidePoint(Offset globalPosition) {
    final box = _canvasKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.globalToLocal(globalPosition) ?? Offset.zero;
  }
}

class _PdfSlideRepository extends SupabaseSlideWorkspaceRepository {
  final String pdfId;
  final String stationId;
  final SupabaseSlideWorkspaceRepository mainRepository;
  final Function(int pageNum, List<WorkspaceObject> strokes)? onLocalStrokesUpdated;

  _PdfSlideRepository({
    required this.pdfId,
    required this.stationId,
    required this.mainRepository,
    this.onLocalStrokesUpdated,
  });

  @override
  Future<void> saveSlideStrokes(String slideId, List<WorkspaceObject> strokes, {bool isExamMode = false}) async {
    final parts = slideId.split('_page_');
    if (parts.length >= 2) {
      final pageNum = int.tryParse(parts[1]);
      if (pageNum != null) {
        final cleanStrokes = strokes
            .where((s) => !(s is SlideStroke && s.audioTimeMs != null))
            .toList();
        onLocalStrokesUpdated?.call(pageNum, cleanStrokes);
        try {
          await mainRepository.savePdfAnnotations(pdfId, stationId, pageNum, cleanStrokes);
        } catch (e) {
          debugPrint('Offline/Network saving PDF annotations error: $e');
        }
      }
    }
  }
}

class _TranslationBounds {
  final double min;
  final double max;

  const _TranslationBounds(this.min, this.max);

  double get center => (min + max) / 2;
}

_TranslationBounds _translationBounds(
  double contentExtent,
  double viewportExtent,
  double scale,
) {
  final scaledExtent = contentExtent * scale;
  if (scaledExtent <= viewportExtent) {
    final centered = (viewportExtent - scaledExtent) / 2;
    return _TranslationBounds(centered, centered);
  }
  return _TranslationBounds(viewportExtent - scaledExtent, 0.0);
}

/// Pointers that went down inside a scrolling area placed in the PDF (the
/// course practice page): the PDF does not pan with them.
class WorkspacePanBlock {
  WorkspacePanBlock._();
  static final Set<int> _pointers = {};

  /// Call from a Listener.onPointerDown inside the scrolling area.
  static void block(int pointer) {
    _pointers.add(pointer);
    if (_pointers.length > 20) _pointers.remove(_pointers.first);
  }

  static bool take(int pointer) => _pointers.remove(pointer);
}

class WorkspaceScrollGestureRecognizer extends OneSequenceGestureRecognizer {
  WorkspaceScrollGestureRecognizer({
    this.onStart,
    this.onUpdate,
    this.onEnd,
    this.onStylusDetected,
  });

  VoidCallback? onStart;
  ValueChanged<Offset>? onUpdate;
  ValueChanged<Velocity>? onEnd;
  VoidCallback? onStylusDetected;

  final Map<int, VelocityTracker> _velocityTrackers = {};
  final Set<int> _touchPointers = {};
  bool _hasStarted = false;
  bool _isRejected = false;
  Offset? _lastPosition;

  @override
  void addPointer(PointerDownEvent event) {
    // Started inside a scrolling part of the practice page: that part
    // scrolls, not the PDF.
    if (WorkspacePanBlock.take(event.pointer)) return;
    if (event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus ||
        (event.kind == PointerDeviceKind.touch &&
            CapacitiveStylusService().classifyTouchAsStylus(event))) {
      onStylusDetected?.call();
      _isRejected = true;
      resolve(GestureDisposition.rejected);
      return;
    }

    startTrackingPointer(event.pointer, event.transform);
    _velocityTrackers[event.pointer] = VelocityTracker.withKind(event.kind);
    _touchPointers.add(event.pointer);

    if (_touchPointers.length > 1) {
      _isRejected = true;
      resolve(GestureDisposition.rejected);
    }
  }

  @override
  void handleEvent(PointerEvent event) {
    final tracker = _velocityTrackers[event.pointer];
    if (tracker != null && event is PointerMoveEvent) {
      tracker.addPosition(event.timeStamp, event.position);
    }

    if (event is PointerMoveEvent && _touchPointers.length == 1) {
      final Offset currentPos = event.position;
      if (_lastPosition != null) {
        final Offset delta = currentPos - _lastPosition!;
        if (!_hasStarted) {
          _hasStarted = true;
          onStart?.call();
        }
        onUpdate?.call(delta);
      }
      _lastPosition = currentPos;
    }

    if (event is PointerUpEvent || event is PointerCancelEvent) {
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    if (_hasStarted && !_isRejected) {
      final tracker = _velocityTrackers[pointer];
      final velocity = tracker?.getVelocity() ?? Velocity.zero;
      onEnd?.call(velocity);
    }
    _reset();
  }

  void _reset() {
    _hasStarted = false;
    _isRejected = false;
    _lastPosition = null;
    _touchPointers.clear();
    _velocityTrackers.clear();
  }

  @override
  String get debugDescription => 'WorkspaceScrollGestureRecognizer';
}
