import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:provider/provider.dart';

import '../../../../core/providers/app_provider.dart';
import '../../../../core/services/activation_contact.dart';
import '../../domain/course_models.dart';
import '../widgets/course_bundle_card.dart';
import '../widgets/course_explore_card.dart';
import '../widgets/course_palette.dart';
import '../widgets/course_storage_image.dart';
import 'course_view_screen.dart';

/// One bundle: its covers, name and description, the price with the
/// saving, the courses in it (each opens its own page) and the activation
/// button. After activation the student simply has the courses.
class BundleViewScreen extends StatelessWidget {
  final CourseBundle bundle;

  /// Its courses as the explore tab loaded them, in the bundle's order.
  final List<StudentCourse> courses;

  const BundleViewScreen({
    super.key,
    required this.bundle,
    required this.courses,
  });

  /// Telegram with the message written: bundle, its courses and the price
  /// the button shows.
  Future<void> _activate() => openActivation(
        message: bundleActivationMessage(
          bundle: bundle.title,
          courses: [for (final c in courses) c.course.title],
          price: formatCoursePrice(bundle.myPrice),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final dark = Provider.of<AppProvider>(context).isDarkTheme;
    final pal = CoursePalette(dark);
    final wide = MediaQuery.sizeOf(context).width > 600;
    final pdfs = courses.fold<int>(0, (s, c) => s + c.pdfCount);
    final voiceMs = courses.fold<int>(0, (s, c) => s + c.voiceMs);

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: pal.appBar(bundle.title),
      bottomNavigationBar: _buyBar(pal),
      body: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: wide ? 760 : double.infinity),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              _summary(pal, pdfs: pdfs, voiceMs: voiceMs),
              const SizedBox(height: 20),
              Row(children: [
                Text('كورسات الحزمة',
                    style: pal.style(16, weight: FontWeight.w700)),
                const SizedBox(width: 6),
                Text('(${bundle.courseCount})',
                    style: pal.style(14, color: pal.muted)),
              ]),
              const SizedBox(height: 10),
              for (final c in courses) _courseRow(context, pal, c),
              if (courses.length < bundle.courseCount)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'بعض كورسات الحزمة غير متاحة للعرض حالياً.',
                    style: pal.style(12, color: pal.muted),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Covers, name, description, numbers and the price.
  Widget _summary(CoursePalette pal,
      {required int pdfs, required int voiceMs}) {
    final accent = homeAccent(pal.dark);
    final ink = pal.dark ? pal.text : const Color(0xFF1E1E50);
    Widget fact(IconData icon, String text) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: pal.muted),
            const SizedBox(width: 4),
            Text(text,
                textDirection: textDirectionOf(text),
                style:
                    pal.style(14, weight: FontWeight.w500, color: pal.muted)),
          ],
        );
    return Container(
      decoration: homeCardDecoration(pal, radius: 20),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          height: 150,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                accent.withValues(alpha: pal.dark ? 0.32 : 0.16),
                accent.withValues(alpha: pal.dark ? 0.10 : 0.03),
              ],
            ),
          ),
          child: BundleCovers(
              courses: courses, total: bundle.courseCount, height: 150),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(bundle.title,
                  textDirection: textDirectionOf(bundle.title),
                  textAlign: TextAlign.start,
                  style: pal.style(18, weight: FontWeight.w700, color: ink)),
              if (bundle.description.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(bundle.description.trim(),
                    textDirection: textDirectionOf(bundle.description),
                    textAlign: TextAlign.start,
                    style: pal
                        .style(14, weight: FontWeight.w400, color: pal.muted)
                        .copyWith(height: 1.6)),
              ],
              const SizedBox(height: 10),
              Wrap(spacing: 14, runSpacing: 6, children: [
                fact(Icons.inventory_2_outlined,
                    bundleCountText(bundle.courseCount)),
                fact(Icons.picture_as_pdf_outlined, '$pdfs PDF'),
                if (voiceMs > 0)
                  fact(Icons.headphones_outlined, formatVoiceDuration(voiceMs)),
              ]),
              const SizedBox(height: 14),
              // Price: bundle price, the courses' total struck, the saving.
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: pal.cardAlt,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(formatCoursePrice(bundle.price),
                            style: pal.style(24,
                                weight: FontWeight.w700, color: ink)),
                        if (bundle.saving > 0)
                          Text(
                            'بدل ${formatCoursePrice(bundle.listTotal)} · توفّر ${formatCoursePrice(bundle.saving)}',
                            style: pal.style(12,
                                weight: FontWeight.w500, color: pal.muted),
                          ),
                      ],
                    ),
                  ),
                  if (bundle.savingPercent > 0)
                    bundleSavingPill(bundle, size: 13),
                ]),
              ),
              // A second discount, only for him: the courses he has.
              if (bundle.reducedForMe) ...[
                const SizedBox(height: 10),
                _secondDiscount(pal),
              ],
            ],
          ),
        ),
      ]),
    );
  }

  /// "خصم إضافي لك": he has some of the courses, so instead of the bundle
  /// price he pays less (the bundle price minus those courses' shares).
  Widget _secondDiscount(CoursePalette pal) {
    final off = bundle.price - bundle.myPrice;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bundleGreen.withValues(alpha: pal.dark ? 0.18 : 0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: bundleGreen.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.local_offer_rounded,
              size: 18, color: bundleGreenText(pal.dark)),
          const SizedBox(width: 6),
          Text('خصم إضافي لك',
              style: pal.style(14,
                  weight: FontWeight.w700, color: bundleGreenText(pal.dark))),
        ]),
        const SizedBox(height: 6),
        Text(
          'تملك ${bundle.ownedCount} من ${bundle.courseCount} كورسات هذه الحزمة، فبدل أن تدفع ${formatCoursePrice(bundle.price)} لديك خصم ثانٍ ${formatCoursePrice(off)}.',
          style: pal
              .style(14, weight: FontWeight.w500, color: pal.text)
              .copyWith(height: 1.6),
        ),
        const SizedBox(height: 8),
        Row(children: [
          Text('ستدفع',
              style: pal.style(14, weight: FontWeight.w500, color: pal.muted)),
          const SizedBox(width: 8),
          Text(formatCoursePrice(bundle.myPrice),
              style: pal.style(18,
                  weight: FontWeight.w700, color: bundleGreenText(pal.dark))),
        ]),
      ]),
    );
  }

  /// One course of the bundle: cover, name, lecturer, numbers; opens it.
  Widget _courseRow(BuildContext context, CoursePalette pal, StudentCourse c) {
    final ink = pal.dark ? pal.text : const Color(0xFF1E1E50);
    final facts = [
      '${c.pdfCount} PDF',
      if (c.voiceMs > 0) formatVoiceDuration(c.voiceMs),
    ].join('  ·  ');
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: homeCardDecoration(pal),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => CourseViewScreen(course: c),
          )),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 92,
                  height: 92 / kCourseCoverRatio,
                  child: CourseStorageImage(
                    path: c.course.coverPath,
                    placeholder:
                        CoverPlaceholder(seed: c.course.id, iconSize: 50),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: Text(
                        c.course.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textDirection: textDirectionOf(c.course.title),
                        textAlign: TextAlign.start,
                        style:
                            pal.style(14, weight: FontWeight.w700, color: ink),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(c.lecturerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: pal.style(12,
                            weight: FontWeight.w600,
                            color: pal.dark
                                ? const Color(0xFFB9A9FF)
                                : homeAccent(false))),
                    const SizedBox(height: 2),
                    Text(facts,
                        textDirection: TextDirection.ltr,
                        style: pal.style(12,
                            weight: FontWeight.w600, color: pal.muted)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (c.hasAccess)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color:
                        bundleGreen.withValues(alpha: pal.dark ? 0.22 : 0.10),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text('تملكه',
                      style: pal.style(12,
                          weight: FontWeight.w700,
                          color: bundleGreenText(pal.dark))),
                )
              else
                Icon(Icons.chevron_left_rounded, color: pal.muted),
            ]),
          ),
        ),
      ),
    );
  }

  /// Fixed at the bottom: the activation button (Telegram, as for one
  /// course), or a note when the student already has every course.
  Widget _buyBar(CoursePalette pal) {
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        decoration: BoxDecoration(
          color: pal.card,
          border: Border(top: BorderSide(color: pal.border)),
        ),
        child: SizedBox(
          height: 50,
          child: bundle.ownsAll
              ? Center(
                  child: Text('تملك كل كورسات هذه الحزمة',
                      style: pal.style(14,
                          weight: FontWeight.w700,
                          color: bundleGreenText(pal.dark))),
                )
              : FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: CoursePalette.primary,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: _activate,
                  icon: const FaIcon(FontAwesomeIcons.telegram, size: 18),
                  label: Text(
                    'تفعيل الحزمة · ${formatCoursePrice(bundle.myPrice)}',
                    style: const TextStyle(
                        fontFamily: 'Cairo',
                        fontSize: 16,
                        fontWeight: FontWeight.w700),
                  ),
                ),
        ),
      ),
    );
  }
}
