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
/// the bundle has more courses.
class BundleCovers extends StatelessWidget {
  final List<StudentCourse> courses;
  final int total;
  final double height;
  const BundleCovers({
    super.key,
    required this.courses,
    required this.total,
    required this.height,
  });

  @override
  Widget build(BuildContext context) {
    final shown = courses.take(3).toList();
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
        var w = h * 1.6;
        final spread = 1 + 0.46 * (n - 1);
        final room = box.maxWidth - 32;
        if (w * spread > room && room > 0) {
          w = room / spread;
          h = w / 1.6;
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
              child: cover(shown[i], w, h,
                  turns: n == 3 && i != 1 ? (i == 0 ? -0.07 : 0.07) : 0),
            ),
          if (total > 3)
            Positioned(
              left: mid + w / 2 + step - 14,
              top: top + h - 18,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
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

/// Bundle card of the explore tab's "الحزم" row: fanned covers, name,
/// courses and lecturers, price with the courses' total struck through.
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

  /// Card height at the user's text size (the row needs a fixed height).
  static double heightFor(BuildContext context) {
    final s = MediaQuery.textScalerOf(context);
    // Covers, padding, the name on up to two lines, the courses line and
    // the price line (Cairo's tall line height), gaps, the 1.2 border twice
    // and a little room.
    return 112 +
        24 +
        s.scale(16) * 1.3 * 2 +
        4 +
        s.scale(12) * 1.6 +
        10 +
        s.scale(16) * 1.6 +
        8;
  }

  @override
  Widget build(BuildContext context) {
    final accent = homeAccent(pal.dark);
    final ink = pal.dark ? pal.text : const Color(0xFF1E1E50);
    final lecturers = {
      for (final c in courses)
        if (c.lecturerName.trim().isNotEmpty) c.lecturerName.trim()
    }.join('، ');
    final meta = [
      bundleCountText(bundle.courseCount),
      if (lecturers.isNotEmpty) lecturers,
    ].join(' · ');
    return Container(
      decoration: homeCardDecoration(pal),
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
                height: 112,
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
                      height: 112,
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
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      bundle.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textDirection: textDirectionOf(bundle.title),
                      textAlign: TextAlign.start,
                      style: pal
                          .style(16, weight: FontWeight.w700, color: ink)
                          .copyWith(height: 1.3),
                    ),
                    const SizedBox(height: 4),
                    // "تملك 1 من 4 · 4 كورسات · lecturers": what he has
                    // first, so it is never cut off.
                    Row(children: [
                      if (bundle.ownedCount > 0)
                        Text(
                          'تملك ${bundle.ownedCount} من ${bundle.courseCount}  ·  ',
                          style: pal.style(12,
                              weight: FontWeight.w700,
                              color: bundleGreenText(pal.dark)),
                        ),
                      Expanded(
                        child: Text(
                          meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: pal.style(12,
                              weight: FontWeight.w500, color: pal.muted),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 10),
                    Row(children: [
                      // The bundle price for everyone; his own second
                      // discount is explained inside the bundle page.
                      Text(formatCoursePrice(bundle.price),
                          style: pal.style(16,
                              weight: FontWeight.w700, color: ink)),
                      if (bundle.saving > 0) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            formatCoursePrice(bundle.listTotal),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: pal
                                .style(12,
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
            ],
          ),
        ),
      ),
    );
  }
}
