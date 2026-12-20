import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../domain/course_models.dart';
import 'course_explore_card.dart';
import 'course_palette.dart';
import 'course_storage_image.dart';

/// Green that keeps 4.5:1 contrast for small text and for white text on it
/// (the lighter #22A66A is only 3.1:1 on white).
const Color bundleGreen = Color(0xFF15803D);

/// Green for text: dark green on light pages, light green on dark ones.
Color bundleGreenText(bool dark) =>
    dark ? const Color(0xFF4ADE80) : bundleGreen;

/// Up to three course covers fanned out, the middle one in front; "+N" when
/// the bundle has more courses. With [floating] the covers drift slowly up
/// and down, each in its own time (still when the device asks for reduced
/// motion).
class BundleCovers extends StatefulWidget {
  final List<StudentCourse> courses;
  final int total;
  final double height;
  final bool floating;
  const BundleCovers({
    super.key,
    required this.courses,
    required this.total,
    required this.height,
    this.floating = false,
  });

  @override
  State<BundleCovers> createState() => _BundleCoversState();
}

class _BundleCoversState extends State<BundleCovers>
    with SingleTickerProviderStateMixin {
  /// One full up-and-down of every cover.
  late final AnimationController _float =
      AnimationController(vsync: this, duration: const Duration(seconds: 4));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(covariant BundleCovers old) {
    super.didUpdateWidget(old);
    if (old.floating != widget.floating) _syncMotion();
  }

  void _syncMotion() {
    final move = widget.floating && !MediaQuery.disableAnimationsOf(context);
    if (move && !_float.isAnimating) {
      _float.repeat();
    } else if (!move) {
      _float
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _float.dispose();
    super.dispose();
  }

  /// [child] drifting with cover [i]. Only moved, never painted again, so
  /// the endless motion stays cheap.
  Widget _drift(int i, Widget child, {double tilt = 0.014}) {
    if (!widget.floating) return child;
    final up = (widget.height * 0.035).clamp(3.5, 7.0);
    return AnimatedBuilder(
      animation: _float,
      builder: (_, c) {
        final a = 2 * math.pi * (_float.value + i / 3);
        return Transform.translate(
          offset: Offset(0, math.sin(a) * up),
          child: Transform.rotate(angle: math.cos(a) * tilt, child: c),
        );
      },
      child: RepaintBoundary(child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.total;
    final height = widget.height;
    final shown = widget.courses.take(3).toList();
    final n = shown.length;

    Widget cover(StudentCourse sc, double w, double h, {double turns = 0}) =>
        Transform.rotate(
          angle: turns,
          child: Container(
            width: w,
            height: h,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.white, width: 2),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.18),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: CourseStorageImage(
                path: sc.course.coverPath,
                placeholder:
                    CoverPlaceholder(seed: sc.course.id, iconSize: h * 0.9),
              ),
            ),
          ),
        );

    return SizedBox(
      height: height,
      child: LayoutBuilder(builder: (_, box) {
        // Covers shrink on narrow screens so the fan always fits, with
        // 16 free on each side.
        var h = height * 0.72;
        // Whole covers, in the shape they have on the explore card.
        var w = h * kCourseCoverRatio;
        final spread = 1 + 0.46 * (n - 1);
        final room = box.maxWidth - 32;
        if (w * spread > room && room > 0) {
          w = room / spread;
          h = w / kCourseCoverRatio;
        }
        final step = w * 0.46;
        final mid = box.maxWidth / 2 - w / 2;
        final top = (height - h) / 2;
        // Back to front: sides first, the middle one last (on top).
        final order = n == 3 ? [0, 2, 1] : List.generate(n, (i) => i);
        return Stack(clipBehavior: Clip.none, children: [
          for (final i in order)
            Positioned(
              left: mid + (i - (n - 1) / 2) * step,
              top: top + (n == 3 && i != 1 ? 6 : 0),
              child: _drift(
                i,
                cover(shown[i], w, h,
                    turns: n == 3 && i != 1 ? (i == 0 ? -0.07 : 0.07) : 0),
              ),
            ),
          if (total > 3)
            Positioned(
              left: mid + w / 2 + step - 14,
              top: top + h - 18,
              // Moves with the cover it sits on.
              child: _drift(
                n - 1,
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E1B3A),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.white, width: 1.5),
                  ),
                  child: Text('+${total - 3}',
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Colors.white)),
                ),
                tilt: 0,
              ),
            ),
        ]);
      }),
    );
  }
}

/// "كورسان"، "3 كورسات"، "12 كورساً".
String bundleCountText(int n) =>
    n == 2 ? 'كورسان' : (n <= 10 ? '$n كورسات' : '$n كورساً');

/// "وفّر 20%" in green.
Widget bundleSavingPill(CourseBundle b, {double size = 12}) =>
    savingPill(b.savingPercent, size: size);

/// Bundle card of the explore tab's "الحزم" row: floating fanned covers,
/// name, courses and lecturers, price with the courses' total struck
/// through. A wide card (iPad) gets a taller band and larger text.
class CourseBundleCard extends StatelessWidget {
  final CourseBundle bundle;
  final List<StudentCourse> courses;
  final CoursePalette pal;
  final VoidCallback onTap;

  const CourseBundleCard({
    super.key,
    required this.bundle,
    required this.courses,
    required this.pal,
    required this.onTap,
  });

  static bool _isLarge(double width) => width >= 400;

  /// Height of the covers' band on a card of [width].
  static double _band(double width) =>
      _isLarge(width) ? (width * 0.38).clamp(150.0, 200.0) : 112;

  /// (padding, name and price size, small text size)
  static (double, double, double) _sizes(double width) =>
      _isLarge(width) ? (16, 18, 13) : (12, 16, 12);

  /// Lines of the name: a wide card fits it on one.
  static int _nameLines(double width) => _isLarge(width) ? 1 : 2;

  /// Card height at the user's text size (the row needs a fixed height).
  static double heightFor(BuildContext context, double width) {
    final s = MediaQuery.textScalerOf(context);
    final (pad, big, small) = _sizes(width);
    // Covers, padding, the name (one or two lines), the courses line and
    // the price line (Cairo's tall line height), gaps, the 1.2 border twice
    // and a little room.
    return _band(width) +
        pad * 2 +
        s.scale(big) * 1.3 * _nameLines(width) +
        4 +
        s.scale(small) * 1.6 +
        10 +
        s.scale(big) * 1.6 +
        8;
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (_, box) => _card(box.maxWidth));

  Widget _card(double width) {
    final accent = homeAccent(pal.dark);
    final ink = pal.dark ? pal.text : const Color(0xFF1E1E50);
    final band = _band(width);
    final (pad, big, small) = _sizes(width);
    final lecturers = {
      for (final c in courses)
        if (c.lecturerName.trim().isNotEmpty) c.lecturerName.trim()
    }.join('، ');
    final meta = [
      bundleCountText(bundle.courseCount),
      if (lecturers.isNotEmpty) lecturers,
    ].join(' · ');
    return Container(
      decoration: homeCardDecoration(pal, radius: _isLarge(width) ? 20 : 16),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Covers on a soft purple band.
              Container(
                height: band,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      accent.withValues(alpha: pal.dark ? 0.30 : 0.14),
                      accent.withValues(alpha: pal.dark ? 0.10 : 0.04),
                    ],
                  ),
                ),
                child: Stack(children: [
                  Positioned.fill(
                    child: BundleCovers(
                      courses: courses,
                      total: bundle.courseCount,
                      height: band,
                      floating: true,
                    ),
                  ),
                  if (bundle.savingPercent > 0)
                    PositionedDirectional(
                      top: 8,
                      end: 8,
                      child: bundleSavingPill(bundle),
                    ),
                ]),
              ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.all(pad),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        bundle.title,
                        maxLines: _nameLines(width),
                        overflow: TextOverflow.ellipsis,
                        textDirection: textDirectionOf(bundle.title),
                        textAlign: TextAlign.start,
                        style: pal
                            .style(big, weight: FontWeight.w700, color: ink)
                            .copyWith(height: 1.3),
                      ),
                      const SizedBox(height: 4),
                      // "تملك 1 من 4 · 4 كورسات · lecturers": what he has
                      // first, so it is never cut off.
                      Row(children: [
                        if (bundle.ownedCount > 0)
                          Text(
                            'تملك ${bundle.ownedCount} من ${bundle.courseCount}  ·  ',
                            style: pal.style(small,
                                weight: FontWeight.w700,
                                color: bundleGreenText(pal.dark)),
                          ),
                        Expanded(
                          child: Text(
                            meta,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: pal.style(small,
                                weight: FontWeight.w500, color: pal.muted),
                          ),
                        ),
                      ]),
                      const SizedBox(height: 10),
                      // A short name leaves room: the price stays at the bottom.
                      const Spacer(),
                      Row(children: [
                        // The bundle price for everyone; his own second
                        // discount is explained inside the bundle page.
                        Text(formatCoursePrice(bundle.price),
                            style: pal.style(big,
                                weight: FontWeight.w700, color: ink)),
                        if (bundle.saving > 0) ...[
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              formatCoursePrice(bundle.listTotal),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: pal
                                  .style(small,
                                      weight: FontWeight.w500, color: pal.muted)
                                  .copyWith(
                                      decoration: TextDecoration.lineThrough),
                            ),
                          ),
                        ],
                      ]),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
