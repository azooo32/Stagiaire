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

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            ExamHeroCard(
              dark: provider.isDarkTheme,
              questionCount: provider.questions.length,
              onCreate: _create,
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
                  Text('اضغط «إنشاء» لتبدأ أول اختبار',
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

/// Top card of the exams tab: one compact row, the same content as before
/// (icon, title, one line about the exam, "create" button). Built to the
/// ui-ux-pro-max rules: one primary action, 48dp touch target, 8dp spacing
/// steps (16 padding, 12 gaps), text 16/12 with 700 headings, no extra
/// decoration, a calmer gradient in dark mode.
class ExamHeroCard extends StatelessWidget {
  final bool dark;
  final int questionCount;
  final VoidCallback onCreate;
  const ExamHeroCard({
    super.key,
    required this.dark,
    required this.questionCount,
    required this.onCreate,
  });

  @override
  Widget build(BuildContext context) {
    final pal = ExamPalette(dark);
    final enabled = questionCount > 0;
    const white = Colors.white;
    final colors = dark
        ? const [Color(0xFF6047D6), Color(0xFF4930B6)]
        : const [Color(0xFF7B5EFF), ExamPalette.primary];

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: colors,
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: ExamPalette.primary.withValues(alpha: dark ? 0.18 : 0.28),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onCreate : null,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.assignment_rounded,
                    color: white, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text('اختبار بنمط الوزاري',
                          maxLines: 1,
                          style: pal.style(16,
                              weight: FontWeight.w700, color: white)),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      enabled
                          ? 'بوقت محدد، والأجوبة بعد التسليم'
                          : 'لا توجد أسئلة في هذه المادة بعد',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: pal.style(12,
                          weight: FontWeight.w500,
                          color: white.withValues(alpha: 0.85)),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              // The one primary action. Visual only: the whole card is the
              // tap area, so the target is far bigger than 48dp.
              Container(
                height: 48,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: enabled ? white : white.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.add_rounded,
                      size: 20,
                      color: enabled ? ExamPalette.primary : white),
                  const SizedBox(width: 4),
                  Text('إنشاء',
                      style: pal.style(14,
                          weight: FontWeight.w700,
                          color: enabled ? ExamPalette.primary : white)),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
