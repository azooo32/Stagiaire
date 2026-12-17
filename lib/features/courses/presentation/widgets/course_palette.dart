import 'package:flutter/material.dart';

import '../../../../core/theme/colors.dart';
import '../../domain/course_models.dart';

/// Colours shared by the course screens (light / dark), same family as the
/// rest of the app.
class CoursePalette {
  final bool dark;
  const CoursePalette(this.dark);

  static const Color primary = Color(0xFF5B3EEF);
  static const List<Color> header = [Color(0xFF7B5EFF), Color(0xFF5B3EEF)];
  static const List<Color> headerDark = [Color(0xFF6047D6), Color(0xFF4930B6)];

  Color get bg => dark ? AppColors.bg : const Color(0xFFF4F5FA);
  Color get card => dark ? AppColors.surface : Colors.white;
  Color get cardAlt => dark ? AppColors.surface2 : const Color(0xFFF1F5F9);
  Color get border => dark ? AppColors.border : const Color(0xFFE2E8F0);
  Color get text => dark ? AppColors.text : const Color(0xFF1E293B);
  Color get muted => dark ? AppColors.textMuted : const Color(0xFF64748B);

  /// Folder icons in the course tree: the platform purple, a bit lighter on
  /// the dark background so it stays visible.
  Color get folder => dark ? const Color(0xFF8B74FF) : primary;

  TextStyle style(double size,
          {FontWeight weight = FontWeight.w600, Color? color}) =>
      TextStyle(
        fontFamily: 'Cairo',
        fontSize: size,
        fontWeight: weight,
        color: color ?? text,
      );

  static Color statusColor(CourseStatus s) => switch (s) {
        CourseStatus.draft => const Color(0xFF64748B),
        CourseStatus.pendingReview => const Color(0xFFF59E0B),
        CourseStatus.published => const Color(0xFF22A66A),
        CourseStatus.archived => const Color(0xFF94A3B8),
      };

  Widget statusChip(CourseStatus s) {
    final c = statusColor(s);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
      ),
      child:
          Text(s.label, style: style(11.5, weight: FontWeight.w800, color: c)),
    );
  }

  Widget badge(String label, Color c) => Container(
        margin: const EdgeInsetsDirectional.only(end: 6),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(6),
        ),
        child:
            Text(label, style: style(10.5, weight: FontWeight.w700, color: c)),
      );

  PreferredSizeWidget appBar(String title, {List<Widget>? actions}) => AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: Colors.white,
        centerTitle: true,
        flexibleSpace: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: dark ? headerDark : header,
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
        ),
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontFamily: 'Cairo',
            fontWeight: FontWeight.w800,
            fontSize: 17,
            color: Colors.white,
          ),
        ),
        actions: actions,
      );
}

void showCourseSnack(BuildContext context, String text, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    backgroundColor: error ? const Color(0xFFE5484D) : null,
    content: Text(text, style: const TextStyle(fontFamily: 'Cairo')),
  ));
}

/// One-field dialog (folder name, lecture name). Returns null on cancel.
Future<String?> askCourseText(
  BuildContext context, {
  required String title,
  String initial = '',
  String hint = '',
  String confirm = 'حفظ',
}) {
  final ctrl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title,
          style: const TextStyle(
              fontFamily: 'Cairo', fontWeight: FontWeight.w800)),
      content: TextField(
        controller: ctrl,
        autofocus: true,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(hintText: hint),
        style: const TextStyle(fontFamily: 'Cairo'),
        onSubmitted: (v) {
          if (v.trim().isNotEmpty) Navigator.pop(ctx, v.trim());
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('إلغاء', style: TextStyle(fontFamily: 'Cairo')),
        ),
        FilledButton(
          onPressed: () {
            final v = ctrl.text.trim();
            if (v.isNotEmpty) Navigator.pop(ctx, v);
          },
          child: Text(confirm, style: const TextStyle(fontFamily: 'Cairo')),
        ),
      ],
    ),
  );
}

Future<bool> confirmCourseAction(
  BuildContext context, {
  required String title,
  required String message,
  String confirm = 'تأكيد',
  bool destructive = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title,
          style: const TextStyle(
              fontFamily: 'Cairo', fontWeight: FontWeight.w800)),
      content: Text(message,
          style: const TextStyle(fontFamily: 'Cairo', height: 1.6)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('إلغاء', style: TextStyle(fontFamily: 'Cairo')),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(backgroundColor: const Color(0xFFE5484D))
              : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirm, style: const TextStyle(fontFamily: 'Cairo')),
        ),
      ],
    ),
  );
  return ok == true;
}
