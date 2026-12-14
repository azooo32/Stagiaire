import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/models/question.dart';
import '../../../../core/providers/app_provider.dart';
import '../../domain/exam_models.dart';
import '../widgets/exam_palette.dart';
import 'exam_screen.dart';

/// Score of a finished exam, with a button to review the correct answers.
class ExamResultScreen extends StatelessWidget {
  final ExamSession exam;
  final List<Question> questions;

  const ExamResultScreen({
    super.key,
    required this.exam,
    required this.questions,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ExamPalette(context.watch<AppProvider>().isDarkTheme);
    final score = exam.score ?? 0;
    final percent = exam.percent;
    final passed = percent >= 50;
    final ringColor = passed ? ExamPalette.answered : ExamPalette.wrong;
    final answered = exam.answeredCount;
    final timeUp = exam.usedSeconds >= exam.durationSeconds;

    Widget stat(String label, String value, Color color) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 14),
            decoration: BoxDecoration(
              color: pal.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: pal.border),
            ),
            child: Column(children: [
              Text(value,
                  style: pal.style(20, weight: FontWeight.w800, color: color)),
              const SizedBox(height: 2),
              Text(label, style: pal.style(11, color: pal.muted)),
            ]),
          ),
        );

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: ExamPalette.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text('نتيجة الاختبار',
            style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.w800,
                color: Colors.white)),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Text(exam.name,
                      textAlign: TextAlign.center,
                      style: pal.style(17, weight: FontWeight.w800)),
                ),
                if (timeUp)
                  Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: ExamPalette.unsure.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(children: [
                      const Icon(Icons.timer_off_outlined,
                          color: ExamPalette.unsure),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text('انتهى الوقت وتم تسليم الاختبار تلقائياً',
                            style: pal.style(13, weight: FontWeight.w700)),
                      ),
                    ]),
                  ),
                Center(
                  child: SizedBox(
                    width: 170,
                    height: 170,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        SizedBox(
                          width: 170,
                          height: 170,
                          child: CircularProgressIndicator(
                            value: percent / 100,
                            strokeWidth: 12,
                            backgroundColor: pal.idle.withValues(alpha: 0.5),
                            valueColor: AlwaysStoppedAnimation(ringColor),
                          ),
                        ),
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('${percent.round()}%',
                                style: pal.style(34,
                                    weight: FontWeight.w900, color: ringColor)),
                            Text('$score / ${exam.total}',
                                style: pal.style(15, color: pal.muted)),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                Row(children: [
                  stat('صحيحة', '$score', ExamPalette.answered),
                  const SizedBox(width: 10),
                  stat('خاطئة', '${answered - score}', ExamPalette.wrong),
                  const SizedBox(width: 10),
                  stat('بلا إجابة', '${exam.total - answered}', pal.muted),
                ]),
                const SizedBox(height: 10),
                Row(children: [
                  stat('الوقت المستخدم', formatExamDuration(exam.usedSeconds),
                      pal.text),
                  const SizedBox(width: 10),
                  stat('الوقت المحدد',
                      formatExamDuration(exam.durationSeconds), pal.text),
                ]),
                const SizedBox(height: 26),
                SizedBox(
                  height: 50,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: ExamPalette.primary,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.fact_check_outlined),
                    label: Text('مراجعة الأجوبة',
                        style: pal.style(15,
                            weight: FontWeight.w800, color: Colors.white)),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => ExamScreen(
                          exam: exam,
                          questions: questions,
                          reviewMode: true,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 48,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: pal.border),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text('إغلاق', style: pal.style(14)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
