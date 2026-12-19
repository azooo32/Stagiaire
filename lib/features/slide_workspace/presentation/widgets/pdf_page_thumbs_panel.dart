import 'package:flutter/material.dart';

/// Right-side panel of small PDF pages (button next to "⋮" in the PDF
/// header). Scrolls on its own, with a purple bar that can be dragged; the
/// current page has a purple frame; a tap goes to that page.
class PdfPageThumbsPanel extends StatelessWidget {
  final bool isDark;
  final int totalPages;

  /// 0-based index of the page on screen.
  final int currentIndex;
  final ScrollController controller;

  /// Image of page [pageNum] (1-based), [px] pixels wide; null = not ready.
  final Future<ImageProvider?> Function(int pageNum, int px) thumbFor;

  /// Called with the 0-based index of the tapped page.
  final ValueChanged<int> onPageTap;

  const PdfPageThumbsPanel({
    super.key,
    required this.isDark,
    required this.totalPages,
    required this.currentIndex,
    required this.controller,
    required this.thumbFor,
    required this.onPageTap,
  });

  static const Color _accent = Color(0xFF7C5CFC);

  /// Panel width: 104 on phones, 150 on tablets.
  static double widthFor(BuildContext context) =>
      MediaQuery.sizeOf(context).shortestSide < 600 ? 104 : 150;

  /// Height of one row: the page box (A4 shape) plus its number.
  static double extentFor(double width) => (width - 24) * 842 / 595 + 30;

  /// List padding above the first row.
  static const double topPadding = 8;

  @override
  Widget build(BuildContext context) {
    final width = widthFor(context);
    final extent = extentFor(width);
    final boxW = width - 24;
    final boxH = extent - 30;
    final px = (boxW * MediaQuery.devicePixelRatioOf(context)).round();
    final muted = isDark ? Colors.white60 : const Color(0xFF64748B);

    Widget placeholder(int pageNum) => Center(
          child: Text('$pageNum',
              style: TextStyle(
                  fontFamily: 'Cairo', fontSize: 13, color: muted)),
        );

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1F1B33) : const Color(0xFFF4F2FB),
        border: Border(
          left: BorderSide(
              color: isDark
                  ? const Color(0xFF3A3358)
                  : const Color(0xFFE2DDF3)),
        ),
        boxShadow: const [
          BoxShadow(
              color: Colors.black26, blurRadius: 12, offset: Offset(-2, 0)),
        ],
      ),
      child: RawScrollbar(
        controller: controller,
        thumbVisibility: true,
        interactive: true,
        thickness: 5,
        radius: const Radius.circular(3),
        thumbColor: _accent.withValues(alpha: 0.75),
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: ListView.builder(
          controller: controller,
          padding: const EdgeInsets.symmetric(vertical: topPadding),
          itemExtent: extent,
          itemCount: totalPages,
          itemBuilder: (context, index) {
            final pageNum = index + 1;
            final current = index == currentIndex;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onPageTap(index),
              child: Column(children: [
                Container(
                  width: boxW,
                  height: boxH,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: current
                          ? _accent
                          : (isDark
                              ? const Color(0xFF3A3358)
                              : const Color(0xFFDAD5EC)),
                      width: current ? 2.5 : 1,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: FutureBuilder<ImageProvider?>(
                    future: thumbFor(pageNum, px),
                    builder: (context, snap) {
                      final image = snap.data;
                      if (image == null) return placeholder(pageNum);
                      return Image(
                        image: image,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                        errorBuilder: (_, __, ___) => placeholder(pageNum),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 4),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                  decoration: BoxDecoration(
                    color: current ? _accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '$pageNum',
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontSize: 11,
                      height: 1.4,
                      fontWeight: current ? FontWeight.w700 : FontWeight.w500,
                      color: current ? Colors.white : muted,
                    ),
                  ),
                ),
              ]),
            );
          },
        ),
      ),
    );
  }
}
