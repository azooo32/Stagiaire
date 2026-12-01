import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../domain/anatomy_3d_models.dart';
import 'anatomy_3d_session.dart';

/// Layer inside a PDF page canvas (coordinates = PDF points), one per box.
///
/// 2D mode is the PDF itself, so normally this draws only a small "3D" badge.
/// While the box is live inline, the 2D figure is always covered with the
/// page colour (only the 3D model shows on the page, even with "no
/// background") and the viewer's last snapshot, which moves and zooms with
/// the page while the real WebView is hidden.
class PdfWidgetBox extends StatelessWidget {
  const PdfWidgetBox({super.key, required this.box, required this.session, this.screenScale = 1});

  final Pdf3DWidget box;
  final Anatomy3DSession session;

  /// Screen pixels per PDF point at zoom 100 % (the page fitted to the
  /// width). On a phone it is about 0.6, so the badge is sized from it.
  final double screenScale;

  /// When the floating window is allowed: a box narrower than this on
  /// screen opens as a floating window.
  static const double minInlineScreenWidth = 220;

  /// The "3D" badge is at least this tall on screen (PDF zoom 100 %), and its
  /// touch area at least [_minTouch], so it is easy to hit on a phone.
  static const double _minBadgeScreen = 26;
  static const double _minTouch = 44;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: session,
      builder: (context, _) {
        final live = session.isActive(box);
        final inline = live && session.mode == Anatomy3DMode.inline;
        final snap = inline ? session.snapshots[box.id] : null;
        // Part of the box the snapshot shows (a box bigger than the screen).
        final part = snap != null ? session.snapshotParts[box.id] : null;
        // Sizes in PDF points (this layer is inside the page canvas).
        final k = screenScale > 0 ? screenScale : 1.0;
        final badgeH = math.min(
          math.max((box.rect.shortestSide * 0.13).clamp(16.0, 26.0), _minBadgeScreen / k),
          box.rect.shortestSide * 0.4,
        );
        final touch = math.min(math.max(badgeH, _minTouch / k), box.rect.shortestSide * 0.5);
        final pad = (touch - badgeH) / 2;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            // Inline 3D replaces the 2D figure: the page colour covers it.
            if (inline)
              Positioned.fill(
                child: IgnorePointer(child: ColoredBox(color: session.inlineBackground(box))),
              ),
            if (snap != null && part == null)
              Positioned.fill(
                child: IgnorePointer(
                  child: Image.memory(snap, fit: BoxFit.fill, gaplessPlayback: true),
                ),
              ),
            if (snap != null && part != null)
              Positioned(
                left: box.rect.width * part.left,
                top: box.rect.height * part.top,
                width: box.rect.width * part.width,
                height: box.rect.height * part.height,
                child: IgnorePointer(
                  child: Image.memory(snap, fit: BoxFit.fill, gaplessPlayback: true),
                ),
              ),
            // Open in a floating window / fullscreen: mark which figure it is.
            if (live && !inline)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(color: const Color(0xFF5B35F5), width: 1.2),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
              ),
            if (!inline)
              // The touch area reaches past the badge (into the box), so a
              // finger that lands a little off it still opens the 3D.
              Positioned(
                top: math.max(0.0, 4 - pad),
                right: math.max(0.0, 4 - pad),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _onBadgeTap(context),
                  child: Padding(
                    padding: EdgeInsets.all(pad),
                    child: _Badge(height: badgeH, active: live),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  void _onBadgeTap(BuildContext context) {
    if (session.isActive(box)) {
      // Already open (floating/fullscreen): bring it back onto the page.
      session.setMode(Anatomy3DMode.inline);
      return;
    }
    var mode = Anatomy3DMode.inline;
    final ro = context.findRenderObject();
    if (Anatomy3DSession.floatingAllowed && ro is RenderBox && ro.hasSize) {
      final a = ro.localToGlobal(Offset.zero);
      final b = ro.localToGlobal(ro.size.bottomRight(Offset.zero));
      if ((b.dx - a.dx).abs() < minInlineScreenWidth) mode = Anatomy3DMode.floating;
    }
    session.open(box, as: mode);
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.height, required this.active});

  final double height;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      padding: EdgeInsets.symmetric(horizontal: height * 0.32),
      decoration: BoxDecoration(
        color: active ? const Color(0xFF2B8A6E) : const Color(0xFF5B35F5),
        borderRadius: BorderRadius.circular(height / 2),
        boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 3, offset: Offset(0, 1))],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.view_in_ar_rounded, color: Colors.white, size: height * 0.62),
          SizedBox(width: height * 0.15),
          Text(
            '3D',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: height * 0.48,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }
}
