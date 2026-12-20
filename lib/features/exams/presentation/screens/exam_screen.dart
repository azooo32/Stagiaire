import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/models/question.dart';
import '../../../../core/utils/first_word_direction.dart';
import '../../../../core/providers/app_provider.dart';
import '../../../../core/widgets/formatted_explanation.dart';
import '../../../practice/presentation/screens/question_viewer_screen.dart'
    show CachedQuestionImage;
import '../../data/exam_repository.dart';
import '../../domain/exam_models.dart';
import '../widgets/exam_palette.dart';
import 'exam_result_screen.dart';

/// The exam's questions in exam order. Questions deleted since are skipped.
List<Question> examQuestionsFor(ExamSession exam, List<Question> all) {
  final byId = {for (final q in all) q.id: q};
  return [
    for (final id in exam.questionIds)
      if (byId[id] != null) byId[id]!,
  ];
}

/// Takes an exam, or (with [reviewMode]) shows a finished one with the
/// correct answers. No correct answer is ever shown while the exam is running.
class ExamScreen extends StatefulWidget {
  final ExamSession exam;
  final List<Question> questions;
  final bool reviewMode;

  const ExamScreen({
    super.key,
    required this.exam,
    required this.questions,
    this.reviewMode = false,
  });

  @override
  State<ExamScreen> createState() => _ExamScreenState();
}

class _ExamScreenState extends State<ExamScreen> {
  final ExamRepository _repo = ExamRepository();
  final Map<int, List<Map<String, dynamic>>> _images = {};

  Timer? _timer;
  int _index = 0;
  late int _remaining;
  bool _finishing = false;
  final ScrollController _stripCtl = ScrollController();
  bool _stripOpen = true;

  ExamSession get exam => widget.exam;
  bool get review => widget.reviewMode;
  List<Question> get qs => widget.questions;

  @override
  void initState() {
    super.initState();
    _remaining = exam.remainingSeconds();
    if (!review) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_remaining <= 0) _finish(timeUp: true);
      });
      // The clock comes from startedAt, so closing the app never pauses it.
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _finishing) return;
        final left = exam.remainingSeconds();
        setState(() => _remaining = left);
        if (left <= 0) _finish(timeUp: true);
      });
    }
    _loadImages(0);
    _loadImages(1);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _stripCtl.dispose();
    super.dispose();
  }

  // ── Data ────────────────────────────────────────────────────────────────

  Future<void> _loadImages(int i) async {
    if (i < 0 || i >= qs.length) return;
    final id = qs[i].id;
    if (_images.containsKey(id)) return;
    _images[id] = const [];
    final list = await _repo.imagesFor(id);
    if (!mounted) return;
    setState(() => _images[id] = list);
  }

  void _go(int i) {
    if (i < 0 || i >= qs.length) return;
    setState(() => _index = i);
    _loadImages(i);
    _loadImages(i + 1);
    _revealCurrent();
  }

  static const double _cellW = 44, _cellH = 38, _gap = 8;

  /// Keeps the current question's square in the middle of the strip.
  void _revealCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_stripCtl.hasClients) return;
      final pos = _stripCtl.position;
      final target = (_index * (_cellH + _gap) -
              pos.viewportDimension / 2 +
              _cellH / 2)
          .clamp(0.0, pos.maxScrollExtent);
      _stripCtl.animateTo(target,
          duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
    });
  }

  void _select(Question q, int option) {
    if (review || _finishing) return;
    setState(() {
      if (exam.answers[q.id] == option) {
        exam.answers.remove(q.id); // tap again = clear the answer
      } else {
        exam.answers[q.id] = option;
      }
    });
    unawaited(_repo.save(exam));
  }

  void _toggleUnsure(Question q) {
    if (review || _finishing) return;
    setState(() {
      if (!exam.flagged.add(q.id)) exam.flagged.remove(q.id);
    });
    unawaited(_repo.save(exam));
  }

  // ── Finishing ───────────────────────────────────────────────────────────

  Future<bool> _askFinish() async {
    final answered = qs.where((q) => exam.answers.containsKey(q.id)).length;
    final unanswered = qs.length - answered;
    final unsure = qs.where((q) => exam.flagged.contains(q.id)).length;
    final pal = ExamPalette(context.read<AppProvider>().isDarkTheme);
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: pal.card,
          title: Text('إنهاء الاختبار؟',
              style: pal.style(17, weight: FontWeight.w800)),
          content: Text(
            'غير المحلولة: $unanswered\n'
            'المعلّمة "غير مؤكد": $unsure\n\n'
            'بعد الإنهاء لا يمكنك تعديل إجاباتك.',
            style: pal.style(14, color: pal.muted),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('متابعة الحل', style: pal.style(14)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('إنهاء',
                  style: pal.style(14,
                      weight: FontWeight.w800, color: ExamPalette.wrong)),
            ),
          ],
        ),
      ),
    );
    return result == true;
  }

  Future<void> _confirmFinish() async {
    if (_finishing) return;
    if (await _askFinish() && mounted) await _finish();
  }

  Future<bool> _confirmLeave() async {
    final pal = ExamPalette(context.read<AppProvider>().isDarkTheme);
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: pal.card,
          title: Text('الخروج من الاختبار؟',
              style: pal.style(17, weight: FontWeight.w800)),
          content: Text(
            'يُحفظ تقدّمك ويمكنك المتابعة لاحقاً، لكن الوقت يستمر بالنفاد.',
            style: pal.style(14, color: pal.muted),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('البقاء', style: pal.style(14)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child:
                  Text('خروج', style: pal.style(14, weight: FontWeight.w800)),
            ),
          ],
        ),
      ),
    );
    return result == true;
  }

  Future<void> _finish({bool timeUp = false}) async {
    if (_finishing || review) return;
    _finishing = true;
    _timer?.cancel();

    // A dialog or the grid sheet may be open on top of this screen.
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      Navigator.of(context).popUntil((r) => r == route);
    }

    var score = 0;
    for (final q in qs) {
      if (exam.answers[q.id] == q.correct) score++;
    }
    final now = DateTime.now();
    exam
      ..status = ExamSession.statusFinished
      ..finishedAt =
          (timeUp || now.isAfter(exam.deadline)) ? exam.deadline : now
      ..score = score
      ..synced = false;
    await _repo.save(exam);
    unawaited(_repo.syncPending());

    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(
      builder: (_) => ExamResultScreen(exam: exam, questions: qs),
    ));
  }

  // ── Navigation grid ─────────────────────────────────────────────────────

  Color? _cellColor(Question q) {
    if (review) {
      if (!exam.answers.containsKey(q.id)) return null;
      return exam.answers[q.id] == q.correct
          ? ExamPalette.answered
          : ExamPalette.wrong;
    }
    if (exam.flagged.contains(q.id)) return ExamPalette.unsure;
    if (exam.answers.containsKey(q.id)) return ExamPalette.answered;
    return null;
  }

  Widget _navGrid(ExamPalette pal, {VoidCallback? afterTap}) {
    return Wrap(
      spacing: _gap,
      runSpacing: _gap,
      children: [
        for (var i = 0; i < qs.length; i++) _navCell(pal, i, afterTap),
      ],
    );
  }

  Widget _navCell(ExamPalette pal, int i, VoidCallback? afterTap) {
    final fill = _cellColor(qs[i]);
    final current = i == _index;
    return GestureDetector(
      onTap: () {
        _go(i);
        afterTap?.call();
      },
      child: Container(
        width: _cellW,
        height: _cellH,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: fill ?? pal.idle.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: current ? ExamPalette.primary : Colors.transparent,
            width: 2.5,
          ),
        ),
        child: Text(
          '${i + 1}',
          style: pal.style(13,
              weight: FontWeight.w800,
              color: fill != null ? Colors.white : pal.text),
        ),
      ),
    );
  }

  Widget _legend(ExamPalette pal) {
    Widget dot(Color c, String label) => Padding(
          padding: const EdgeInsets.only(right: 14, bottom: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                  color: c, borderRadius: BorderRadius.circular(3)),
            ),
            const SizedBox(width: 6),
            Text(label, style: pal.style(11, color: pal.muted)),
          ]),
        );
    return Wrap(
        children: review
            ? [
                dot(ExamPalette.answered, 'صحيح'),
                dot(ExamPalette.wrong, 'خطأ'),
                dot(pal.idle, 'بلا إجابة'),
              ]
            : [
                dot(ExamPalette.answered, 'محلول'),
                dot(ExamPalette.unsure, 'غير مؤكد'),
                dot(pal.idle, 'غير محلول'),
              ]);
  }

  Widget _navPanelBody(ExamPalette pal, {VoidCallback? afterTap}) {
    final answered = qs.where((q) => exam.answers.containsKey(q.id)).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('Navigation', style: pal.style(17, weight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text(
          review
              ? '$answered / ${qs.length} answered'
              : '$answered / ${qs.length} solved',
          style: pal.style(12, color: pal.muted),
        ),
        const SizedBox(height: 12),
        Flexible(
          child: SingleChildScrollView(
            child: _navGrid(pal, afterTap: afterTap),
          ),
        ),
        if (!review) ...[
          const SizedBox(height: 12),
          _legend(pal),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: _barButton(
              pal,
              label: 'Finish',
              icon: Icons.flag_rounded,
              color: ExamPalette.wrong,
              filled: true,
              onTap: () {
                afterTap?.call();
                _confirmFinish();
              },
            ),
          ),
        ],
      ],
    );
  }

  /// Phone only: a single column of question squares beside the question.
  /// It scrolls with the student's progress; the button at its top opens all
  /// the squares as a grid.
  Widget _navStrip(ExamPalette pal) {
    if (!_stripOpen) {
      return Container(
        width: 28,
        margin: const EdgeInsets.fromLTRB(8, 12, 0, 12),
        decoration: BoxDecoration(
          color: pal.card,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: pal.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () {
            setState(() => _stripOpen = true);
            _revealCurrent();
          },
          child: const Center(
            child: Icon(Icons.chevron_right_rounded,
                size: 24, color: ExamPalette.primary),
          ),
        ),
      );
    }
    return Container(
      width: _cellW + 14,
      margin: const EdgeInsets.fromLTRB(8, 12, 0, 12),
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: pal.border),
      ),
      child: Column(children: [
        Material(
          color: ExamPalette.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => _openGridSheet(pal),
            child: const SizedBox(
              width: _cellW,
              height: _cellH,
              child: Icon(Icons.grid_view_rounded,
                  size: 22, color: ExamPalette.primary),
            ),
          ),
        ),
        const SizedBox(height: 4),
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _stripOpen = false),
          child: const SizedBox(
            width: _cellW,
            height: 28,
            child: Icon(Icons.chevron_left_rounded,
                size: 24, color: ExamPalette.primary),
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: ListView.separated(
            controller: _stripCtl,
            padding: const EdgeInsets.symmetric(horizontal: 5),
            itemCount: qs.length,
            separatorBuilder: (_, __) => const SizedBox(height: _gap),
            itemBuilder: (_, i) => _navCell(pal, i, null),
          ),
        ),
      ]),
    );
  }

  void _openGridSheet(ExamPalette pal) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: pal.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.ltr,
        child: SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.75),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: _navPanelBody(pal, afterTap: () => Navigator.pop(ctx)),
            ),
          ),
        ),
      ),
    );
  }

  // ── Widgets ─────────────────────────────────────────────────────────────

  Widget _barButton(
    ExamPalette pal, {
    required String label,
    required Color color,
    IconData? icon,
    bool trailingIcon = false,
    bool filled = false,
    VoidCallback? onTap,
  }) {
    final enabled = onTap != null;
    final fg = filled ? Colors.white : color;
    final content = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null && !trailingIcon) Icon(icon, size: 18, color: fg),
        if (icon != null && !trailingIcon) const SizedBox(width: 4),
        Flexible(
          child: Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: pal.style(14, weight: FontWeight.w800, color: fg)),
        ),
        if (icon != null && trailingIcon) const SizedBox(width: 4),
        if (icon != null && trailingIcon) Icon(icon, size: 18, color: fg),
      ],
    );
    return Opacity(
      opacity: enabled ? 1 : 0.4,
      child: Material(
        color: filled ? color : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            height: 46,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                  color: filled ? color : color.withValues(alpha: 0.6)),
            ),
            child: content,
          ),
        ),
      ),
    );
  }

  static const Color _badgeBlue = Color(0xFF0B72B9);
  static const Color _selectedGreen = Color(0xFF86C184);
  static const Color _selectedGreenDark = Color(0xFF5CAA5A);
  static const Color _wrongRed = Color(0xFFE05555);
  static const Color _wrongRedDark = Color(0xFFB83A3A);

  Widget _option(ExamPalette pal, Question q, int i) {
    final selected = exam.answers[q.id] == i;
    var border = pal.border;
    var fill = pal.card;
    var letterBg = pal.idle;
    var letterFg = pal.text;
    IconData? mark;

    // Solid rows with white text. The letter box is a darker shade.
    var solid = false;
    if (review) {
      if (i == q.correct) {
        border = _selectedGreenDark;
        fill = _selectedGreen;
        letterBg = _selectedGreenDark;
        letterFg = Colors.white;
        mark = Icons.check_circle_rounded;
        solid = true;
      } else if (selected) {
        border = _wrongRedDark;
        fill = _wrongRed;
        letterBg = _wrongRedDark;
        letterFg = Colors.white;
        mark = Icons.cancel_rounded;
        solid = true;
      }
    } else if (selected) {
      border = _selectedGreenDark;
      fill = _selectedGreen;
      letterBg = _selectedGreenDark;
      letterFg = Colors.white;
      solid = true;
    }
    final solidSelected = solid;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: review ? null : () => _select(q, i),
        child: Container(
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
                color: border, width: selected || mark != null ? 1.6 : 1),
          ),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  width: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: letterBg,
                    borderRadius:
                        const BorderRadius.horizontal(left: Radius.circular(7)),
                  ),
                  child: Text(String.fromCharCode(65 + i),
                      style: pal.style(15,
                          weight: FontWeight.w800, color: letterFg)),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 13),
                    child: Text(q.options[i],
                        textAlign: TextAlign.left,
                        style: pal.style(15,
                            weight: solidSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: solidSelected ? Colors.white : null)),
                  ),
                ),
                if (mark != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Icon(mark, size: 22, color: Colors.white),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _imageBox(ExamPalette pal, Map<String, dynamic> record) {
    final url = ExamRepository.extractImageUrl(record);
    if (url.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      constraints: const BoxConstraints(maxHeight: 280, minHeight: 60),
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: pal.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: CachedQuestionImage(
        url: url,
        fit: BoxFit.contain,
        error: Padding(
          padding: const EdgeInsets.all(18),
          child: Text('الصورة غير متاحة بدون إنترنت',
              style: pal.style(12, color: Colors.black54)),
        ),
      ),
    );
  }

  Widget _statusChip(ExamPalette pal, Question q) {
    final a = exam.answers[q.id];
    final String label;
    final Color color;
    if (a == null) {
      label = 'Unanswered';
      color = pal.muted;
    } else if (a == q.correct) {
      label = 'Correct';
      color = ExamPalette.answered;
    } else {
      label = 'Wrong';
      color = ExamPalette.wrong;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(label,
          style: pal.style(12, weight: FontWeight.w800, color: color)),
    );
  }

  Widget _questionCard(ExamPalette pal) {
    final q = qs[_index];
    final images = _images[q.id] ?? const <Map<String, dynamic>>[];
    final questionImages =
        images.where((i) => i['is_question_image'] == true).toList();
    final explanationImages =
        images.where((i) => i['is_question_image'] != true).toList();
    final isLast = _index == qs.length - 1;

    return Container(
      margin: const EdgeInsets.all(12),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: pal.border),
      ),
      child: Column(
        children: [
          Container(height: 3, color: ExamPalette.primary),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(
                    color: _badgeBlue,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text('Question #${_index + 1}',
                      style: pal.style(14,
                          weight: FontWeight.w800, color: Colors.white)),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: review
                        ? _statusChip(pal, q)
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                  _hms((exam.durationSeconds - _remaining)
                                      .clamp(0, exam.durationSeconds)),
                                  style: pal.style(13,
                                      weight: FontWeight.w800,
                                      color: pal.text)),
                              const SizedBox(height: 2),
                              Text(formatExamDate(exam.startedAt),
                                  style: pal.style(12, color: pal.muted)),
                            ],
                          ),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: pal.border),
          Expanded(
            child: SingleChildScrollView(
              key: ValueKey(q.id),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: double.infinity,
                    child: Text(q.text,
                        textAlign: TextAlign.start,
                        textDirection: firstWordDirection(q.text),
                        style: pal
                            .style(16, weight: FontWeight.w500)
                            .copyWith(height: 1.65)),
                  ),
                  const SizedBox(height: 14),
                  for (final image in questionImages) _imageBox(pal, image),
                  for (var i = 0; i < q.options.length; i++) _option(pal, q, i),
                  if (review) ...[
                    const SizedBox(height: 8),
                    if (q.explanation.trim().isNotEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: pal.cardAlt,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Explanation',
                                style: pal.style(14, weight: FontWeight.w800)),
                            const SizedBox(height: 6),
                            FormattedExplanation(
                              q.explanation,
                              baseFontSize: 15,
                              textColor: pal.text,
                              mutedColor: pal.muted,
                              boldRanges: q.explanationBoldRanges,
                              underlineRanges: q.explanationUnderlineRanges,
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 10),
                    for (final image in explanationImages)
                      _imageBox(pal, image),
                  ],
                ],
              ),
            ),
          ),
          Divider(height: 1, color: pal.border),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: _barButton(
                    pal,
                    label: 'Previous',
                    icon: Icons.chevron_left_rounded,
                    color: pal.muted,
                    onTap: _index > 0 ? () => _go(_index - 1) : null,
                  ),
                ),
                if (!review) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: _barButton(
                      pal,
                      label: 'غير مؤكد',
                      icon: Icons.flag_rounded,
                      color: ExamPalette.unsure,
                      filled: exam.flagged.contains(q.id),
                      onTap: () => _toggleUnsure(q),
                    ),
                  ),
                ],
                const SizedBox(width: 8),
                Expanded(
                  child: (!review && isLast)
                      ? _barButton(
                          pal,
                          label: 'Finish',
                          icon: Icons.flag_circle_rounded,
                          color: ExamPalette.wrong,
                          filled: true,
                          onTap: _confirmFinish,
                        )
                      : _barButton(
                          pal,
                          label: 'Next',
                          icon: Icons.chevron_right_rounded,
                          trailingIcon: true,
                          color: _badgeBlue,
                          filled: true,
                          onTap: isLast ? null : () => _go(_index + 1),
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 3661 -> "1h 1m 1s".
  String _hms(int seconds) =>
      '${seconds ~/ 3600}h ${(seconds % 3600) ~/ 60}m ${seconds % 60}s';

  Widget _timerChip(ExamPalette pal) {
    final urgent = _remaining <= 300;
    final fg = urgent ? const Color(0xFFFFB4B4) : Colors.white;
    return Padding(
      padding: const EdgeInsets.only(left: 4, right: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.timer_outlined, size: 18, color: fg),
          const SizedBox(width: 5),
          Text(formatExamDuration(_remaining),
              style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.w800,
                fontSize: 15,
                color: fg,
                fontFeatures: const [FontFeature.tabularFigures()],
              )),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);
    final pal = ExamPalette(provider.isDarkTheme);
    final wide = MediaQuery.of(context).size.width >= 760;

    if (qs.isEmpty) {
      return Scaffold(
        backgroundColor: pal.bg,
        appBar: AppBar(
          backgroundColor: ExamPalette.primary,
          foregroundColor: Colors.white,
        ),
        body: Center(
          child: Text('أسئلة هذا الاختبار غير متوفرة',
              style: pal.style(15, color: pal.muted)),
        ),
      );
    }

    final scaffold = Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: _badgeBlue,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(review ? 'Review  ·  ${exam.name}' : exam.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.w800,
                fontSize: 17,
                color: Colors.white)),
        actions: [
          if (!review) _timerChip(pal),
          Padding(
            padding: const EdgeInsets.only(left: 6, right: 16),
            child: ColorFiltered(
              colorFilter:
                  const ColorFilter.mode(Colors.white, BlendMode.srcIn),
              child: Image.asset('assets/app_logo.png', height: 30),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: wide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 300,
                    margin: const EdgeInsets.fromLTRB(12, 12, 0, 12),
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: pal.card,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: pal.border),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(height: 3, color: ExamPalette.answered),
                        Flexible(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: _navPanelBody(pal),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(child: _questionCard(pal)),
                ],
              )
            : Row(children: [
                _navStrip(pal),
                Expanded(child: _questionCard(pal)),
              ]),
      ),
    );

    return Directionality(
      textDirection: TextDirection.ltr,
      child: review
          ? scaffold
          : PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) async {
                if (didPop || _finishing) return;
                if (await _confirmLeave() && mounted) Navigator.pop(context);
              },
              child: scaffold,
            ),
    );
  }
}
