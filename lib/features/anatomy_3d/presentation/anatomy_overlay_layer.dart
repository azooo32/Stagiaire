import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../domain/anatomy_3d_models.dart';
import 'anatomy_3d_session.dart';
import 'anatomy_3d_toolbar.dart';

/// Screen-level layer that hosts the ONE viewer WebView of the PDF screen,
/// outside the InteractiveViewer. Only the WebView's rect changes between
/// inline / floating / fullscreen, so the platform view is never recreated.
class AnatomyOverlayLayer extends StatefulWidget {
  const AnatomyOverlayLayer({
    super.key,
    required this.session,
    required this.resolveInlineRect,
    required this.isDark,
    this.onGoToPage,
  });

  final Anatomy3DSession session;

  /// Rect of [box] in this layer's coordinates, or null when its page is not
  /// laid out / not visible.
  final Rect? Function(Pdf3DWidget box, RenderBox layerBox) resolveInlineRect;
  final bool isDark;
  final ValueChanged<int>? onGoToPage;

  @override
  State<AnatomyOverlayLayer> createState() => _AnatomyOverlayLayerState();
}

class _AnatomyOverlayLayerState extends State<AnatomyOverlayLayer> {
  static const double _floatHeader = 34;
  static const _accent = Color(0xFF5B35F5);

  final _areaKey = GlobalKey(debugLabel: 'anatomy_overlay_area');
  final _webKey = GlobalKey(debugLabel: 'anatomy_webview');
  Rect? _inlineRect;
  Rect _lastWebRect = const Rect.fromLTWH(0, 0, 1, 1);
  bool _measureScheduled = false;
  Size _size = Size.zero;

  Anatomy3DSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    s.addListener(_onSession);
  }

  @override
  void didUpdateWidget(covariant AnatomyOverlayLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_onSession);
      widget.session.addListener(_onSession);
    }
  }

  @override
  void dispose() {
    s.removeListener(_onSession);
    super.dispose();
  }

  void _onSession() {
    if (!mounted) return;
    setState(() {});
  }

  /// The page transform is applied during this frame's build/layout, so the
  /// inline rect is measured after layout.
  void _scheduleMeasure() {
    if (_measureScheduled) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (!mounted) return;
      Rect? r;
      Rect? full;
      final active = s.active;
      if (s.mode == Anatomy3DMode.inline && active != null && !s.pageMoving) {
        final box = _areaKey.currentContext?.findRenderObject();
        if (box is RenderBox && box.hasSize) {
          full = widget.resolveInlineRect(active, box);
          if (full != null) r = _limitInline(full, box.size);
        }
      }
      // The viewer frames the whole box even when the WebView shows only the
      // visible part of it (zoomed page): the model and its labels scale with
      // the box instead of being re-framed into the screen.
      if (s.mode != Anatomy3DMode.inline) {
        s.setViewport(null, null);
      } else if (full != null && r != null) {
        s.setViewport(full, r);
      }
      if (r != _inlineRect) setState(() => _inlineRect = r);
    });
  }

  Rect? _limitInline(Rect r, Size size) {
    final bounds = Offset.zero & size;
    if (!r.overlaps(bounds)) return null;
    // A deeply zoomed box would make a huge WebGL canvas: keep only the
    // visible part.
    if (r.width > size.width * 1.05 || r.height > size.height * 1.05) {
      return r.intersect(bounds);
    }
    return r;
  }

  /// Height of the 3D toolbar drawn at the top of this layer.
  double get _toolbarH => Anatomy3DToolbar.heightFor(s);

  Rect _defaultFloating(Size size) {
    final phone = size.width < 600;
    final double w =
        (size.width * (phone ? 0.62 : 0.42)).clamp(200.0, 420.0).toDouble();
    final double h = (w * 1.3 + _floatHeader)
        .clamp(240.0, math.max(240.0, size.height - _toolbarH - 60))
        .toDouble();
    return Rect.fromLTWH(
      math.max(8.0, size.width - w - 12),
      math.max(_toolbarH + 8, size.height - h - 24),
      w,
      h,
    );
  }

  Rect _clampFloating(Rect r, Size size) {
    final double w =
        r.width.clamp(180.0, math.max(180.0, size.width - 8)).toDouble();
    final double h =
        r.height.clamp(200.0, math.max(200.0, size.height - 8)).toDouble();
    final double left = r.left
        .clamp(4.0 - w * 0.6, math.max(4.0, size.width - w * 0.4))
        .toDouble();
    final double top = r.top
        .clamp(_toolbarH, math.max(_toolbarH, size.height - _floatHeader))
        .toDouble();
    return Rect.fromLTWH(left, top, w, h);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      _size = constraints.biggest;
      final viewer = s.viewer;
      if (viewer == null || kIsWeb) return SizedBox.expand(key: _areaKey);
      _scheduleMeasure();

      Rect? webRect;
      final chrome = <Widget>[];
      final behind = <Widget>[];
      final active = s.active;

      switch (s.mode) {
        case Anatomy3DMode.inline:
          webRect = _inlineRect;
          break;
        case Anatomy3DMode.floating:
          final f =
              _clampFloating(s.floatingRect ?? _defaultFloating(_size), _size);
          webRect =
              Rect.fromLTRB(f.left, f.top + _floatHeader, f.right, f.bottom);
          // No background: only the model floats over the PDF (the header
          // keeps a small backing so it can still be dragged).
          if (!s.clearBackground) {
            behind.add(Positioned.fromRect(rect: f, child: _floatingFrame()));
          }
          chrome.add(_floatingHeader(f));
          chrome.add(_resizeHandle(f));
          break;
        case Anatomy3DMode.fullscreen:
          // No panel behind: the viewer is transparent and the PDF shows
          // through, as if the model were moved over the page itself.
          webRect = Rect.fromLTRB(0, _toolbarH, _size.width, _size.height);
          break;
        case Anatomy3DMode.closed:
          webRect = null;
          break;
      }

      if (active != null && s.mode != Anatomy3DMode.closed) {
        chrome.add(Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: Anatomy3DToolbar(
            session: s,
            isDark: widget.isDark,
            onShowAttribution: _showAttribution,
            onGoToPage: widget.onGoToPage,
          ),
        ));
      }

      final visible = webRect != null && !s.loading;
      if (webRect != null) _lastWebRect = webRect;

      // The whole box belongs to the 3D viewer: with the PDF pen on, a stroke
      // paints the model only and never reaches the PDF page under the box.
      return SizedBox.expand(
        key: _areaKey,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            ...behind,
            Positioned.fromRect(
              rect: _lastWebRect,
              child: IgnorePointer(
                ignoring: !visible,
                child: AnimatedOpacity(
                  opacity: visible ? 1 : 0,
                  duration: visible
                      ? const Duration(milliseconds: 150)
                      : Duration.zero,
                  child: KeyedSubtree(
                    key: _webKey,
                    child: WebViewWidget(
                      controller: viewer.web,
                      gestureRecognizers: {
                        Factory<OneSequenceGestureRecognizer>(
                            () => EagerGestureRecognizer()),
                      },
                    ),
                  ),
                ),
              ),
            ),
            if (webRect != null && s.loading)
              Positioned.fromRect(rect: webRect, child: _loadingBox()),
            ...chrome,
          ],
        ),
      );
    });
  }

  Color get _panel => widget.isDark ? const Color(0xFF242038) : Colors.white;
  Color get _fg => widget.isDark ? Colors.white : const Color(0xFF1D1B2E);

  String get _title => s.active?.titleFor('en') ?? '3D';

  Widget _loadingBox() {
    final inline = s.mode == Anatomy3DMode.inline;
    final box = s.active;
    final Color bg = s.needsDownload
        ? (inline && box != null ? s.inlineBackground(box) : _panel)
        : s.clearBackground || s.mode == Anatomy3DMode.fullscreen
            ? Colors.transparent
            : inline && box != null
                ? s.inlineBackground(box)
                : _panel;
    return ColoredBox(
      color: bg,
      child: Center(
        child: s.needsDownload
            ? _downloadCard()
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.4, color: _accent),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'جارٍ تحميل النموذج…',
                    textDirection: TextDirection.rtl,
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 12,
                      color: inline
                          ? const Color(0xFF6B6880)
                          : _fg.withValues(alpha: 0.7),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  /// The model is not on the device yet: one tap downloads it and keeps it.
  Widget _downloadCard() {
    final model = s.active?.model;
    final bytes = model?.sizeBytes;
    final size = bytes == null
        ? ''
        : bytes >= 1024 * 1024
            ? ' (${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB)'
            : ' (${(bytes / 1024).ceil()} KB)';
    final p = s.downloadProgress;
    final downloading = p != null;
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Container(
          width: 230,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: _panel,
            borderRadius: BorderRadius.circular(14),
            boxShadow: const [
              BoxShadow(
                  color: Color(0x22000000),
                  blurRadius: 12,
                  offset: Offset(0, 3))
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.view_in_ar_rounded, color: _accent, size: 28),
              const SizedBox(height: 6),
              Text(
                'نموذج ثلاثي الأبعاد',
                style: TextStyle(
                    fontFamily: 'Cairo',
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                    color: _fg),
              ),
              Text(
                'يُنزَّل مرة واحدة ويبقى محفوظاً على جهازك',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontFamily: 'Cairo',
                    fontSize: 11.5,
                    color: _fg.withValues(alpha: 0.65)),
              ),
              const SizedBox(height: 10),
              if (downloading)
                Column(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: p < 0 ? null : p,
                        minHeight: 6,
                        color: _accent,
                        backgroundColor: _accent.withValues(alpha: 0.15),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      p < 0
                          ? 'جارٍ التنزيل…'
                          : 'جارٍ التنزيل ${(p * 100).round()}%',
                      style: TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 12,
                          color: _fg.withValues(alpha: 0.75)),
                    ),
                  ],
                )
              else
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: _accent,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: s.startDownload,
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: Text('تنزيل$size',
                        style: const TextStyle(
                            fontFamily: 'Cairo', fontWeight: FontWeight.w700)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _floatingFrame() {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _panel,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [
          BoxShadow(
              color: Color(0x55000000), blurRadius: 18, offset: Offset(0, 6))
        ],
      ),
    );
  }

  Widget _headerIcon(IconData icon, String tip, VoidCallback onTap) {
    return IconButton(
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
      iconSize: 20,
      color: _fg,
      icon: Icon(icon),
      onPressed: onTap,
    );
  }

  Widget _floatingHeader(Rect f) {
    return Positioned(
      left: f.left,
      top: f.top,
      width: f.width,
      height: _floatHeader,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (d) {
          final cur = s.floatingRect ?? _defaultFloating(_size);
          s.floatingRect = _clampFloating(cur.shift(d.delta), _size);
          setState(() {});
        },
        child: Container(
          decoration: s.clearBackground
              ? BoxDecoration(
                  color: _panel.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: const [
                    BoxShadow(
                        color: Color(0x33000000),
                        blurRadius: 8,
                        offset: Offset(0, 2))
                  ],
                )
              : null,
          child: Row(
            children: [
              const SizedBox(width: 6),
              Icon(Icons.drag_indicator_rounded,
                  size: 18, color: _fg.withValues(alpha: 0.5)),
              Expanded(
                child: Text(
                  _title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 12.5, color: _fg),
                ),
              ),
              if (s.active != null)
                _headerIcon(
                    Icons.vertical_align_center_rounded, 'اذهب إلى الصفحة', () {
                  final page = s.active!.pageNumber;
                  widget.onGoToPage?.call(page);
                  s.setMode(Anatomy3DMode.inline);
                }),
              _headerIcon(Icons.close_rounded, 'إغلاق', s.close),
              const SizedBox(width: 2),
            ],
          ),
        ),
      ),
    );
  }

  Widget _resizeHandle(Rect f) {
    const size = 26.0;
    return Positioned(
      left: f.left - 4,
      top: f.bottom - size + 4,
      width: size,
      height: size,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (d) {
          final cur = s.floatingRect ?? _defaultFloating(_size);
          final next = Rect.fromLTRB(cur.left + d.delta.dx, cur.top, cur.right,
              cur.bottom + d.delta.dy);
          if (next.width < 180 || next.height < 200) return;
          s.floatingRect = _clampFloating(next, _size);
          setState(() {});
        },
        child: Center(
          child: Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: _accent,
              borderRadius: BorderRadius.circular(5),
            ),
            child: const Icon(Icons.open_in_full_rounded,
                size: 11, color: Colors.white),
          ),
        ),
      ),
    );
  }

  void _showAttribution() {
    final model = s.active?.model;
    if (model == null) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('المصدر والترخيص',
              style:
                  TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.w800)),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(model.titleFor('en'),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(model.attribution,
                      style: const TextStyle(fontSize: 12.5, height: 1.45)),
                ),
                const SizedBox(height: 10),
                const Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    'License: CC BY-SA 4.0 — creativecommons.org/licenses/by-sa/4.0',
                    style: TextStyle(fontSize: 12, color: Colors.black54),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child:
                    const Text('حسناً', style: TextStyle(fontFamily: 'Cairo'))),
          ],
        ),
      ),
    );
  }
}
