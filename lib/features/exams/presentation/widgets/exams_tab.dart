import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/providers/app_provider.dart';
import '../../data/exam_repository.dart';
import '../../domain/exam_models.dart';
import '../screens/exam_result_screen.dart';
import '../screens/exam_screen.dart';
import '../screens/exam_setup_screen.dart';
import 'exam_palette.dart';

/// "اختبارات" tab of the subject screen: create an exam and list the
/// student's previous ones.
class ExamsTab extends StatefulWidget {
  final String subjectName;
  const ExamsTab({super.key, required this.subjectName});

  @override
  State<ExamsTab> createState() => _ExamsTabState();
}

class _ExamsTabState extends State<ExamsTab> {
  final ExamRepository _repo = ExamRepository();

  @override
  void initState() {
    super.initState();
    _repo.changes.addListener(_onChanged);
    // Exams made on another device, and anything still waiting to upload.
    unawaited(_repo.refreshFromServer(widget.subjectName));
    unawaited(_repo.syncPending());
  }

  @override
  void dispose() {
    _repo.changes.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _create() {
    final provider = context.read<AppProvider>();
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ExamSetupScreen(
        subjectName: widget.subjectName,
        questions: provider.questions,
      ),
    ));
  }

  void _open(ExamSession exam) {
    final all = context.read<AppProvider>().questions;
    final questions = examQuestionsFor(exam, all);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => exam.isFinished
          ? ExamResultScreen(exam: exam, questions: questions)
          : ExamScreen(exam: exam, questions: questions),
    ));
  }

  Future<void> _confirmDelete(ExamPalette pal, ExamSession exam) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: pal.card,
          title: Text('حذف الاختبار؟',
              style: pal.style(17, weight: FontWeight.w800)),
          content: Text(
            'سيُحذف «${exam.name}» ونتيجته نهائياً ولا يمكن استرجاعه.',
            style: pal.style(14, color: pal.muted),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('إلغاء', style: pal.style(14)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('حذف',
                  style: pal.style(14,
                      weight: FontWeight.w800, color: ExamPalette.wrong)),
            ),
          ],
        ),
      ),
    );
    if (ok == true) await _repo.delete(exam);
  }

  Widget _card(ExamPalette pal, ExamSession exam) {
    final Color accent;
    final String badge;
    if (exam.isFinished) {
      accent = exam.percent >= 50 ? ExamPalette.answered : ExamPalette.wrong;
      badge = '${exam.percent.round()}%';
    } else {
      accent = ExamPalette.unsure;
      badge = 'متابعة';
    }
    final detail = exam.isFinished
        ? '${exam.score ?? 0} / ${exam.total}  ·  ${formatExamDuration(exam.usedSeconds)}'
        : exam.remainingSeconds() > 0
            ? 'المتبقي ${formatExamDuration(exam.remainingSeconds())}'
            : 'انتهى الوقت، اضغط للتسليم';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: exam.isFinished ? pal.border : accent.withValues(alpha: 0.6),
            width: exam.isFinished ? 1 : 1.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _open(exam),
          onLongPress: () => _confirmDelete(pal, exam),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: Row(children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    exam.isFinished
                        ? Icons.assignment_turned_in_rounded
                        : Icons.play_circle_fill_rounded,
                    color: accent,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(exam.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: pal.style(14, weight: FontWeight.w800)),
                      const SizedBox(height: 2),
                      Text('${exam.total} سؤال',
                          style: pal.style(12, weight: FontWeight.w600)),
                      const SizedBox(height: 3),
                      Text(detail, style: pal.style(12, color: pal.muted)),
                      const SizedBox(height: 2),
                      Text(formatExamDate(exam.startedAt),
                          textDirection: TextDirection.ltr,
                          style: pal.style(11, color: pal.muted)),
                    ],
                  ),
                ),
                if (exam.needsSync)
                  Tooltip(
                    message: 'بانتظار الرفع عند توفر الإنترنت',
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Icon(Icons.cloud_off_rounded,
                          size: 18, color: pal.muted),
                    ),
                  ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: exam.isFinished ? accent.withValues(alpha: 0.14) : accent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(badge,
                      style: pal.style(13,
                          weight: FontWeight.w800,
                          color: exam.isFinished ? accent : Colors.white)),
                ),
              ]),
            ),
            if (exam.isFinished)
              LinearProgressIndicator(
                value: (exam.percent / 100).clamp(0.0, 1.0),
                minHeight: 4,
                color: accent,
                backgroundColor: accent.withValues(alpha: 0.12),
              ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);
    final pal = ExamPalette(provider.isDarkTheme);
    final all = _repo.listForSubject(widget.subjectName);
    // Unfinished exams first so they are never buried.
    final exams = [
      ...all.where((e) => !e.isFinished),
      ...all.where((e) => e.isFinished),
    ];
    final hasQuestions = provider.questions.isNotEmpty;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF7B5EFF), Color(0xFF5B3EEF)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: ExamPalette.primary.withValues(alpha: 0.28),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    const Icon(Icons.assignment_rounded,
                        color: Colors.white, size: 22),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('اختبار بنمط الوزاري',
                          style: pal.style(17,
                              weight: FontWeight.w800, color: Colors.white)),
                    ),
                  ]),
                  const SizedBox(height: 6),
                  Text(
                    'اختر المصادر والمواضيع وعدد الأسئلة والوقت. لا تظهر الأجوبة إلا بعد الانتهاء.',
                    style: pal.style(12.5,
                        color: Colors.white.withValues(alpha: 0.88)),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: ExamPalette.primary,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(13)),
                      ),
                      icon: const Icon(Icons.add_rounded),
                      label: Text('إنشاء اختبار',
                          style: pal.style(15,
                              weight: FontWeight.w800,
                              color: ExamPalette.primary)),
                      onPressed: hasQuestions ? _create : null,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            Row(children: [
              Text('اختباراتي',
                  style: pal.style(15, weight: FontWeight.w800)),
              const SizedBox(width: 8),
              if (exams.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: ExamPalette.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text('${exams.length}',
                      style: pal.style(12,
                          weight: FontWeight.w800, color: ExamPalette.primary)),
                ),
            ]),
            if (exams.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Text('اضغط مطولاً على اختبار لحذفه',
                    style: pal.style(11.5, color: pal.muted)),
              ),
            const SizedBox(height: 2),
            if (exams.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 36),
                child: Column(children: [
                  Icon(Icons.assignment_outlined, size: 48, color: pal.muted),
                  const SizedBox(height: 10),
                  Text('لا توجد اختبارات بعد',
                      style: pal.style(14,
                          weight: FontWeight.w700, color: pal.muted)),
                  const SizedBox(height: 4),
                  Text('اضغط «إنشاء اختبار» لتبدأ أول اختبار',
                      style: pal.style(12, color: pal.muted)),
                ]),
              )
            else
              for (final exam in exams) _card(pal, exam),
          ],
        ),
      ),
    );
  }
}
