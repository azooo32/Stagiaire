import 'package:flutter/material.dart';

import '../domain/anatomy_3d_models.dart';
import 'anatomy_3d_session.dart';

/// Layer inside a PDF page canvas (coordinates = PDF points), one per box.
///
/// 2D mode is the PDF itself, so normally this draws only a small "3D" badge.
/// While the box is live inline, the 2D figure is covered with the page
/// colour (the viewer has no background of its own) and the viewer's last
/// snapshot, which moves and zooms with the page while the real WebView is
/// hidden.
class PdfWidgetBox extends StatelessWidget {
  const PdfWidgetBox({super.key, required this.box, required this.session});

  final Pdf3DWidget box;
  final Anatomy3DSession session;

  /// On phones a box narrower than this on screen opens as a floating window.
  static const double minInlineScreenWidth = 220;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: session,
      builder: (context, _) {
        final live = session.isActive(box);
        final inline = live && session.mode == Anatomy3DMode.inline;
        final snap = inline ? session.snapshots[box.id] : null;
        final badgeH = (box.rect.shortestSide * 0.13).clamp(16.0, 26.0);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            if (inline)
              Positioned.fill(
                child: IgnorePointer(child: ColoredBox(color: session.inlineBackground(box))),
              ),
            if (snap != null)
              Positioned.fill(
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
              Positioned(
                top: 4,
                right: 4,
                height: badgeH,
                child: _Badge(
                  height: badgeH,
                  active: live,
                  onTap: () => _onBadgeTap(context),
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
    if (ro is RenderBox && ro.hasSize) {
      final a = ro.localToGlobal(Offset.zero);
      final b = ro.localToGlobal(ro.size.bottomRight(Offset.zero));
      if ((b.dx - a.dx).abs() < minInlineScreenWidth) mode = Anatomy3DMode.floating;
    }
    session.open(box, as: mode);
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.height, required this.active, required this.onTap});

  final double height;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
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
      ),
    );
  }
}
