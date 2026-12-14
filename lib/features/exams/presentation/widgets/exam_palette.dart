import 'package:flutter/material.dart';

import '../../../../core/theme/colors.dart';

/// Colours shared by the exam screens (light / dark).
class ExamPalette {
  final bool dark;
  const ExamPalette(this.dark);

  static const Color primary = Color(0xFF5B3EEF);
  static const Color answered = Color(0xFF22A66A); // solved
  static const Color unsure = Color(0xFFF59E0B); // marked "غير مؤكد"
  static const Color wrong = Color(0xFFE5484D);

  Color get bg => dark ? AppColors.bg : const Color(0xFFEEF1F6);
  Color get card => dark ? AppColors.surface : Colors.white;
  Color get cardAlt => dark ? AppColors.surface2 : const Color(0xFFF1F5F9);
  Color get border => dark ? AppColors.border : const Color(0xFFD9DEE7);
  Color get text => dark ? AppColors.text : const Color(0xFF1E293B);
  Color get muted => dark ? AppColors.textMuted : const Color(0xFF64748B);
  Color get idle => dark ? AppColors.surface3 : const Color(0xFFD5D9E0);

  TextStyle style(double size,
          {FontWeight weight = FontWeight.w600, Color? color}) =>
      TextStyle(
        fontFamily: 'Cairo',
        fontSize: size,
        fontWeight: weight,
        color: color ?? text,
      );
}

String formatExamDuration(int seconds) {
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

String formatExamDate(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}/${two(d.month)}/${two(d.day)}  ${two(d.hour)}:${two(d.minute)}';
}
