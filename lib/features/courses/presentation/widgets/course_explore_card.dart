import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show NumberFormat;

import '../../domain/course_models.dart';
import 'course_palette.dart';
import 'course_storage_image.dart';

const Color _green = Color(0xFF22A66A);

// The look of the home-screen cards (الرئيسية): accent purple, dark navy
// text, a faint purple border and grey track lines.
Color homeAccent(bool dark) =>
    dark ? const Color(0xFF6C58E8) : const Color(0xFF6B4EFF);
Color _ink(CoursePalette pal) => pal.dark ? pal.text : const Color(0xFF1E1E50);
Color _line(CoursePalette pal) =>
    pal.dark ? pal.border : const Color(0xFFE2E2E9);

/// Card border and shadow, as on the home subject cards.
BoxDecoration homeCardDecoration(CoursePalette pal, {double radius = 16}) =>
    BoxDecoration(
      color: pal.card,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color:
            pal.dark ? pal.border : homeAccent(false).withValues(alpha: 0.12),
        width: 1.2,
      ),
      boxShadow: [
        BoxShadow(
          color: pal.dark
              ? Colors.black.withValues(alpha: 0.16)
              : homeAccent(false).withValues(alpha: 0.02),
          blurRadius: 5,
          offset: const Offset(0, 2),
        ),
      ],
    );
const Color _star = Color(0xFFF5A623);

/// Cover height = card width / this.
const double kCourseCoverRatio = 1.9;

/// Right-to-left for Arabic text, left-to-right for English (course names).
TextDirection textDirectionOf(String text) {
  for (final r in text.runes) {
    if ((r >= 0x0590 && r <= 0x08FF) || (r >= 0xFB1D && r <= 0xFEFC)) {
      return TextDirection.rtl;
    }
    if ((r >= 0x41 && r <= 0x5A) || (r >= 0x61 && r <= 0x7A)) {
      return TextDirection.ltr;
    }
  }
  return TextDirection.rtl;
}

/// "د. سارة الخفاجي" -> "سارة الخفاجي" (short labels, initials).
String stripLecturerTitle(String name) => name
    .replaceFirst(
        RegExp(r'^\s*(د\.?|دكتور|الدكتور|Dr\.?)\s+', caseSensitive: false), '')
    .trim();

/// "45m", "3h", "3h 20m": voice length on a narrow card.
String formatVoiceShort(int ms) {
  final minutes = (ms / 60000).ceil();
  if (minutes < 60) return '${minutes}m';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '${h}h' : '${h}h ${m}m';
}

/// "وفّر 20%" in green on the top corner of a cover (course discount and
/// bundle saving look the same). 4.5:1 contrast for the white text.
Widget savingPill(int percent, {double size = 12}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFF15803D),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text('وفّر \u2066$percent%\u2069', // "20%" kept in order
          style: TextStyle(
              fontFamily: 'Cairo',
              fontSize: size,
              fontWeight: FontWeight.w700,
              color: Colors.white)),
    );

/// "ينتهي اليوم"، "ينتهي غداً"، "ينتهي بعد 3 أيام" for a discount's end.
String offerEndsText(DateTime end) {
  final now = DateTime.now();
  final days = DateTime(end.year, end.month, end.day)
      .difference(DateTime(now.year, now.month, now.day))
      .inDays;
  if (days <= 0) return 'ينتهي الخصم اليوم';
  if (days == 1) return 'ينتهي الخصم غداً';
  if (days == 2) return 'ينتهي الخصم بعد يومين';
  if (days <= 10) return 'ينتهي الخصم بعد $days أيام';
  return 'ينتهي الخصم بعد $days يوماً';
}

/// "25,000 د.ع"
String formatCoursePrice(num price) =>
    '${NumberFormat.decimalPattern('en').format(price)} د.ع';

/// Cover background used when the lecturer has not set a cover: a gradient
/// picked from the course id, so cards without covers still look different.
class CoverPlaceholder extends StatelessWidget {
  final String seed;
  final double iconSize;
  const CoverPlaceholder({super.key, required this.seed, this.iconSize = 120});

  static const List<List<Color>> _gradients = [
    [Color(0xFF7B5EFF), Color(0xFF4930B6)],
    [Color(0xFF14B8A6), Color(0xFF0F766E)],
    [Color(0xFF3B82F6), Color(0xFF1E40AF)],
    [Color(0xFFEC4899), Color(0xFF9D174D)],
    [Color(0xFFF59E0B), Color(0xFFB45309)],
    [Color(0xFF8B5CF6), Color(0xFF5B21B6)],
  ];

  @override
  Widget build(BuildContext context) {
    final g = _gradients[seed.hashCode.abs() % _gradients.length];
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: g,
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
      ),
      child: Stack(children: [
        PositionedDirectional(
          end: -iconSize * 0.18,
          bottom: -iconSize * 0.22,
          child: Icon(Icons.auto_stories_rounded,
              size: iconSize, color: Colors.white.withValues(alpha: 0.13)),
        ),
        PositionedDirectional(
          start: -iconSize * 0.25,
          top: -iconSize * 0.3,
          child: Container(
            width: iconSize * 0.9,
            height: iconSize * 0.9,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white.withValues(alpha: 0.07),
            ),
          ),
        ),
      ]),
    );
  }
}

/// Round lecturer photo; the first letter on the platform purple when there
/// is no photo. A ring (and shadow) only when [ringWidth] > 0.
class LecturerAvatar extends StatelessWidget {
  final String? photoPath;
  final String name;
  final double size;
  final Color ringColor;
  final double ringWidth;
  final bool dark;

  const LecturerAvatar({
    super.key,
    required this.photoPath,
    required this.name,
    this.size = 52,
    this.ringColor = Colors.white,
    this.ringWidth = 0,
    this.dark = false,
  });

  /// One Arabic letter (two would join into a word), two Latin letters.
  String get _initials {
    final parts = stripLecturerTitle(name)
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '؟';
    final first = String.fromCharCode(parts.first.runes.first);
    if (parts.length == 1 || textDirectionOf(first) == TextDirection.rtl) {
      return first.toUpperCase();
    }
    return (first + String.fromCharCode(parts[1].runes.first)).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final inner = size - ringWidth * 2;
    // Lavender circle with a purple letter, like the home card icons.
    final accent = homeAccent(dark);
    final fallback = Container(
      alignment: Alignment.center,
      color: dark ? const Color(0xFF2C2848) : const Color(0xFFF0EDFF),
      child: Text(
        _initials,
        style: TextStyle(
          fontFamily: 'Cairo',
          fontWeight: FontWeight.w800,
          fontSize: inner * 0.42,
          height: 1.1,
          color: dark ? const Color(0xFFB9A9FF) : accent,
        ),
      ),
    );
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(ringWidth),
      decoration: ringWidth > 0
          ? BoxDecoration(
              color: ringColor,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.12),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            )
          : null,
      child: ClipOval(
        child: SizedBox(
          width: inner,
          height: inner,
          child: CourseStorageImage(
            path: photoPath,
            placeholder: fallback,
            // Faces sit in the upper part of most photos.
            alignment: const Alignment(0, -0.35),
          ),
        ),
      ),
    );
  }
}

/// Five stars, with halves, for an average such as 4.3.
class CourseStars extends StatelessWidget {
  final double value;
  final double size;
  const CourseStars({super.key, required this.value, this.size = 14});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      textDirection: TextDirection.ltr,
      children: [
        for (var i = 1; i <= 5; i++)
          Icon(
            value >= i - 0.25
                ? Icons.star_rounded
                : value >= i - 0.75
                    ? Icons.star_half_rounded
                    : Icons.star_outline_rounded,
            size: size,
            color: _star,
          ),
      ],
    );
  }
}

/// The course card of the explore page: cover, the lecturer (photo +
/// name), the course name, tags, stars / voice / PDFs, then a footer with
/// the price or access and a "التفاصيل" button. Any tap opens the course.
class CourseExploreCard extends StatefulWidget {
  final StudentCourse data;
  final CoursePalette pal;
  final VoidCallback? onTap;

  /// In a grid row the card is stretched to the row's height; the numbers
  /// then stay at the bottom of every card.
  final bool fillHeight;

  /// Narrow card (two per row on a phone): smaller text, no description,
  /// and the numbers on two lines.
  final bool compact;

  const CourseExploreCard({
    super.key,
    required this.data,
    required this.pal,
    this.onTap,
    this.fillHeight = false,
    this.compact = false,
  });

  @override
  State<CourseExploreCard> createState() => _CourseExploreCardState();
}

class _CourseExploreCardState extends State<CourseExploreCard> {
  bool _pressed = false;

  CoursePalette get pal => widget.pal;
  StudentCourse get d => widget.data;
  bool get _c => widget.compact;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(16);
    return AnimatedScale(
      scale: _pressed ? 0.98 : 1,
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      child: Container(
        decoration: homeCardDecoration(pal),
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            onHighlightChanged: (v) => setState(() => _pressed = v),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize:
                  widget.fillHeight ? MainAxisSize.max : MainAxisSize.min,
              children: [
                _cover(),
                widget.fillHeight ? Expanded(child: _body()) : _body(),
                _footer(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The cover only: price and access are in the card's footer.
  Widget _cover() {
    final c = d.course;
    return AspectRatio(
      aspectRatio: kCourseCoverRatio,
      child: Stack(fit: StackFit.expand, children: [
        CourseStorageImage(
          path: c.coverPath,
          placeholder: CoverPlaceholder(seed: c.id),
        ),
        // The discount on the cover, like the saving of a bundle.
        if (!d.hasAccess && c.offerActive)
          PositionedDirectional(
            top: 8,
            end: 8,
            child: savingPill(c.offerPercent, size: _c ? 11 : 12),
          ),
      ]),
    );
  }

  /// Footer status: "مشترك ✓" (green), the price, or "مقفل" (grey).
  Widget _status() {
    final c = d.course;
    final price = c.price;
    if (!d.hasAccess && c.offerActive) {
      // Discount: the old price struck, small, over the new one (the
      // percentage is on the cover).
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(formatCoursePrice(c.listPrice!),
              maxLines: 1,
              style: pal
                  .style(_s.stat - 1, weight: FontWeight.w500, color: pal.muted)
                  .copyWith(
                      decoration: TextDecoration.lineThrough, height: 1.1)),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(formatCoursePrice(price!),
                maxLines: 1,
                style: pal
                    .style(_s.stat + 1,
                        weight: FontWeight.w700, color: _ink(pal))
                    .copyWith(height: 1.2)),
          ),
        ],
      );
    }
    final (
      IconData? icon,
      String text,
      Color color,
      FontWeight weight
    ) = d.hasAccess
        ? (Icons.check_circle_rounded, 'مشترك', _green, FontWeight.w700)
        : (price != null && price > 0)
            ? (null, formatCoursePrice(price), _ink(pal), FontWeight.w700)
            : (Icons.lock_outline_rounded, 'مقفل', pal.muted, FontWeight.w600);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (icon != null) ...[
        Icon(icon, size: _s.statIcon, color: color),
        const SizedBox(width: 4),
      ],
      Flexible(
        child: Text(text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: pal.style(_s.stat + 1, weight: weight, color: color)),
      ),
    ]);
  }

  /// Purple text that stays readable on the dark card (contrast ≥ 4.5:1).
  Color get _accentText =>
      pal.dark ? const Color(0xFFB9A9FF) : homeAccent(false);

  Widget _body() {
    final c = d.course;
    final s = _s;
    final tags = <Widget>[
      if (d.hasBank) _tag('+Q Bank', homeAccent(pal.dark), Icons.help_rounded),
      if (d.freeCount > 0 && !d.hasAccess)
        _tag('${d.freeCount} Free', _green, Icons.card_giftcard_rounded),
    ];
    return Padding(
      padding: EdgeInsets.fromLTRB(s.pad, s.pad, s.pad, s.pad - 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: widget.fillHeight ? MainAxisSize.max : MainAxisSize.min,
        children: [
          // 1. Who teaches it (secondary).
          Row(children: [
            LecturerAvatar(
              photoPath: c.lecturerPhotoPath,
              name: d.lecturerName,
              size: s.avatar,
              dark: pal.dark,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                d.lecturerName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: pal.style(s.name,
                    weight: FontWeight.w600, color: _accentText),
              ),
            ),
          ]),
          SizedBox(height: s.gap),
          // 2. What it is (primary: the largest text on the card).
          Text(
            c.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            // English reads from the left, Arabic from the right.
            textDirection: textDirectionOf(c.title),
            textAlign: TextAlign.start,
            style: pal
                .style(s.title, weight: FontWeight.w700, color: _ink(pal))
                .copyWith(height: 1.3),
          ),
          // One-line preview; the course page shows the full text.
          if (c.description.isNotEmpty && !_c) ...[
            const SizedBox(height: 4),
            Text(
              c.description,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textDirection: textDirectionOf(c.description),
              textAlign: TextAlign.start,
              style:
                  pal.style(s.body, weight: FontWeight.w400, color: pal.muted),
            ),
          ],
          if (tags.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: tags),
          ],
          if (widget.fillHeight) const Spacer(),
          // 3. The numbers (tertiary).
          const SizedBox(height: 12),
          Divider(height: 1, thickness: 1, color: _line(pal)),
          const SizedBox(height: 8),
          _c ? _compactStats() : _stats(),
        ],
      ),
    );
  }

  /// Footer, 44dp tall: the price / access on one side, a "التفاصيل"
  /// button on the other that opens the course page (so does the rest of
  /// the card).
  Widget _footer() {
    return Container(
      height: 44,
      padding: EdgeInsets.symmetric(horizontal: _s.pad),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: _line(pal))),
      ),
      child: Row(children: [
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: _status(),
          ),
        ),
        const SizedBox(width: 8),
        Material(
          color: homeAccent(pal.dark).withValues(alpha: pal.dark ? 0.2 : 0.1),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          child: InkWell(
            customBorder:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            onTap: widget.onTap,
            child: Container(
              height: 32,
              padding: EdgeInsetsDirectional.only(
                  start: _c ? 10 : 12, end: _c ? 6 : 8),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('التفاصيل',
                    style: pal.style(_c ? 12 : 13,
                        weight: FontWeight.w600, color: _accentText)),
                const SizedBox(width: 2),
                // Points forward: left in Arabic, right in English.
                Icon(Icons.arrow_forward_ios_rounded,
                    size: 12, color: _accentText),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _tag(String text, Color color, IconData icon) {
    // The platform purple is too dark to read on the dark card.
    final fg = pal.dark && color == homeAccent(true) ? _accentText : color;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: _c ? 8 : 10, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: pal.dark ? 0.22 : 0.11),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: _s.tagIcon, color: fg),
        const SizedBox(width: 4),
        Text(text,
            textDirection: TextDirection.ltr,
            style: pal.style(_s.tag, weight: FontWeight.w600, color: fg)),
      ]),
    );
  }

  /// Stars | voice | PDFs, with thin lines between them.
  Widget _stats() {
    final textColor = _ink(pal);
    final s = _s;
    Widget stat(IconData icon, String text) {
      // English values read left to right: the icon sits on their left.
      return Row(
          mainAxisSize: MainAxisSize.min,
          textDirection: TextDirection.ltr,
          children: [
            Icon(icon, size: s.statIcon, color: homeAccent(pal.dark)),
            const SizedBox(width: 4),
            Text(text,
                textDirection: TextDirection.ltr,
                style: pal.style(s.stat,
                    weight: FontWeight.w600, color: textColor)),
          ]);
    }

    Widget line() => Container(width: 1, height: 16, color: _line(pal));

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        _rating(textColor, withLabel: true),
        line(),
        stat(Icons.headphones_outlined,
            d.voiceMs > 0 ? formatVoiceDuration(d.voiceMs) : '—'),
        line(),
        stat(Icons.description_outlined, '${d.pdfCount} PDF'),
      ],
    );
  }

  /// "★ 4.3", or "☆ لا تقييم" ("☆ —" on a narrow card).
  Widget _rating(Color textColor, {required bool withLabel}) {
    final avg = d.ratingAvg;
    final rated = avg != null && d.ratingCount > 0;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(rated ? Icons.star_rounded : Icons.star_outline_rounded,
          size: _s.statIcon, color: _star),
      const SizedBox(width: 4),
      Text(
        rated ? avg.toStringAsFixed(1) : (withLabel ? 'لا تقييم' : '—'),
        style: pal.style(_s.stat,
            weight: rated ? FontWeight.w700 : FontWeight.w500,
            color: rated ? textColor : pal.muted),
      ),
    ]);
  }
}

/// Sizes of the two card widths, all from one type scale (12 / 14 / 16 /
/// 18) and the 4 / 8 spacing grid.
class _CardSizes {
  final double pad, gap, avatar, name, title, body, tag, tagIcon;
  final double stat, statIcon;
  const _CardSizes({
    required this.pad,
    required this.gap,
    required this.avatar,
    required this.name,
    required this.title,
    required this.body,
    required this.tag,
    required this.tagIcon,
    required this.stat,
    required this.statIcon,
  });

  /// Two cards per row on a phone (about 170dp wide).
  static const compact = _CardSizes(
    pad: 12,
    gap: 8,
    avatar: 24,
    name: 12,
    title: 16,
    body: 14,
    tag: 12,
    tagIcon: 14,
    stat: 12,
    statIcon: 16,
  );

  /// Tablet and wider cards.
  static const regular = _CardSizes(
    pad: 16,
    gap: 12,
    avatar: 32,
    name: 14,
    title: 18,
    body: 14,
    tag: 12,
    tagIcon: 16,
    stat: 14,
    statIcon: 18,
  );
}

/// The numbers of a narrow card on one line: stars · voice · PDFs.
extension on _CourseExploreCardState {
  _CardSizes get _s => _c ? _CardSizes.compact : _CardSizes.regular;

  Widget _compactStats() {
    final textColor = _ink(pal);
    Widget stat(IconData icon, String text) => Row(
          mainAxisSize: MainAxisSize.min,
          textDirection: TextDirection.ltr,
          children: [
            Icon(icon, size: _s.statIcon, color: homeAccent(pal.dark)),
            const SizedBox(width: 4),
            Text(text,
                textDirection: TextDirection.ltr,
                style: pal.style(_s.stat,
                    weight: FontWeight.w600, color: textColor)),
          ],
        );
    // Scales down only if a very long value would not fit.
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        _rating(textColor, withLabel: false),
        const SizedBox(width: 12),
        stat(Icons.headphones_outlined,
            d.voiceMs > 0 ? formatVoiceShort(d.voiceMs) : '—'),
        const SizedBox(width: 12),
        stat(Icons.picture_as_pdf_outlined, '${d.pdfCount}'),
      ]),
    );
  }
}

/// Grey card shapes shown while the list loads.
class CourseCardSkeleton extends StatefulWidget {
  final CoursePalette pal;
  const CourseCardSkeleton({super.key, required this.pal});

  @override
  State<CourseCardSkeleton> createState() => _CourseCardSkeletonState();
}

class _CourseCardSkeletonState extends State<CourseCardSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    Widget bar(double w, double h) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: pal.cardAlt,
            borderRadius: BorderRadius.circular(6),
          ),
        );
    return FadeTransition(
      opacity: Tween<double>(begin: 0.55, end: 1).animate(_c),
      child: Container(
        decoration: homeCardDecoration(pal),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            AspectRatio(
                aspectRatio: kCourseCoverRatio,
                child: Container(color: pal.cardAlt)),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                          color: pal.cardAlt, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                        child: FractionallySizedBox(
                            alignment: AlignmentDirectional.centerStart,
                            widthFactor: 0.6,
                            child: bar(double.infinity, 12))),
                  ]),
                  const SizedBox(height: 14),
                  FractionallySizedBox(
                      alignment: AlignmentDirectional.centerStart,
                      widthFactor: 0.85,
                      child: bar(double.infinity, 18)),
                  const SizedBox(height: 8),
                  FractionallySizedBox(
                      alignment: AlignmentDirectional.centerStart,
                      widthFactor: 0.6,
                      child: bar(double.infinity, 12)),
                  const SizedBox(height: 22),
                  bar(double.infinity, 14),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
