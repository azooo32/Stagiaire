import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/models/question.dart';
import '../../../../core/providers/app_provider.dart';
import '../../../../core/utils/connectivity_helper.dart';
import '../../data/exam_repository.dart';
import '../../domain/exam_models.dart';
import '../../domain/exam_picker.dart';
import '../widgets/exam_palette.dart';
import 'exam_screen.dart';

/// Choose sources, topics, number of questions and time, then start.
class ExamSetupScreen extends StatefulWidget {
  final String subjectName;
  final List<Question> questions;

  const ExamSetupScreen({
    super.key,
    required this.subjectName,
    required this.questions,
  });

  @override
  State<ExamSetupScreen> createState() => _ExamSetupScreenState();
}

class _ExamSetupScreenState extends State<ExamSetupScreen> {
  static const String _sep = '\u0000';

  final ExamRepository _repo = ExamRepository();

  late final Set<String> _sources;
  late final Set<String> _topicKeys; // "topic<sep>subTopic"
  final Set<String> _expanded = {};

  int _count = 0;
  final TextEditingController _nameCtl = TextEditingController();
  int _minutes = 0;
  bool _minutesTouched = false;
  bool _countTouched = false;
  bool _online = true;
  bool _starting = false;
  bool _focusMistakes = false;

  /// Earlier exams of this subject (repeats and mistakes come from here).
  late final List<ExamSession> _history;

  /// Questions whose latest exam answer was wrong or empty.
  late final Set<int> _mistakeIds;

  List<Question> get _all => widget.questions;

  static String _topicOf(Question q) => (q.topic?.trim().isNotEmpty ?? false)
      ? q.topic!.trim()
      : 'غير محدد';
  static String _subOf(Question q) => (q.subTopic?.trim().isNotEmpty ?? false)
      ? q.subTopic!.trim()
      : 'غير محدد';
  static String _srcOf(Question q) => (q.ref ?? '').trim();
  static String _key(Question q) => '${_topicOf(q)}$_sep${_subOf(q)}';

  @override
  void initState() {
    super.initState();
    _sources = _all.map(_srcOf).toSet();
    _topicKeys = _all.map(_key).toSet();
    _history = _repo.listForSubject(widget.subjectName);
    _mistakeIds = ExamPicker.latestMistakes(_history, _all);
    _normalize();
    _checkOnline();
  }

  Future<void> _checkOnline() async {
    final online = await hasInternetConnection();
    if (!mounted) return;
    setState(() => _online = online);
  }

  // ── Pool ────────────────────────────────────────────────────────────────

  /// Questions matching the chosen sources and topics. Images never exclude
  /// a question: they load when the question opens, as in practice.
  List<Question> get _pool => _all
      .where((q) =>
          _sources.contains(_srcOf(q)) && _topicKeys.contains(_key(q)))
      .toList();

  int _defaultMinutes(int count) {
    final rounded = ((count + 4) ~/ 5) * 5;
    return rounded < 5 ? 5 : rounded;
  }

  /// Keeps count / minutes valid after the pool changed.
  void _normalize() {
    final max = _pool.length;
    if (max == 0) {
      _count = 0;
    } else if (!_countTouched) {
      _count = max < 20 ? max : 20;
    } else {
      _count = _count.clamp(1, max);
    }
    if (!_minutesTouched) _minutes = _defaultMinutes(_count);
  }

  void _update(VoidCallback change) {
    setState(() {
      change();
      _normalize();
    });
  }

  // ── Start ───────────────────────────────────────────────────────────────

  Future<void> _start() async {
    if (_starting) return;
    final pool = _pool;
    if (pool.isEmpty || _count < 1) return;
    final chosen = ExamPicker.pick(
      pool: pool,
      count: _count,
      history: _history,
      topicOf: _topicOf,
      focusMistakes: _focusMistakes,
    );
    final ids = chosen.map((q) => q.id).toList();

    setState(() => _starting = true);
    final exam = ExamSession(
      id: ExamSession.newId(),
      userId: _repo.userId,
      subject: widget.subjectName,
      questionIds: ids,
      durationSeconds: _minutes * 60,
      startedAt: DateTime.now(),
      config: {
        if (_nameCtl.text.trim().isNotEmpty) 'name': _nameCtl.text.trim(),
        'sources': _sources.toList(),
        'topics': _topicKeys.map((k) => k.replaceAll(_sep, ' / ')).toList(),
        'pool_size': pool.length,
        if (_focusMistakes) 'focus_mistakes': true,
      },
    );
    await _repo.save(exam);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(
      builder: (_) => ExamScreen(
        exam: exam,
        questions: examQuestionsFor(exam, _all),
      ),
    ));
  }

  // ── Widgets ─────────────────────────────────────────────────────────────

  Widget _section(ExamPalette pal, String title, Widget child,
      {Widget? trailing}) {
    final icon = switch (title) {
      'المصادر' => Icons.library_books_rounded,
      'المواضيع' => Icons.account_tree_rounded,
      'عدد الأسئلة' => Icons.format_list_numbered_rounded,
      'وقت الاختبار' => Icons.timer_rounded,
      'اسم الاختبار' => Icons.edit_rounded,
      'ركّز على أخطائي' => Icons.replay_rounded,
      _ => Icons.tune_rounded,
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: pal.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: ExamPalette.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, size: 18, color: ExamPalette.primary),
            ),
            const SizedBox(width: 10),
            Expanded(
                child: Text(title,
                    style: pal.style(15, weight: FontWeight.w800))),
            if (trailing != null) trailing,
          ]),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }

  Widget _nameSection(ExamPalette pal) {
    return _section(
      pal,
      'اسم الاختبار',
      TextField(
        controller: _nameCtl,
        maxLength: 40,
        textInputAction: TextInputAction.done,
        style: pal.style(15, weight: FontWeight.w600),
        decoration: InputDecoration(
          hintText: 'اختياري، الافتراضي: ${ExamSession.defaultName}',
          hintStyle: pal.style(13, color: pal.muted),
          counterText: '',
          filled: true,
          fillColor: pal.cardAlt,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: pal.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: pal.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide:
                const BorderSide(color: ExamPalette.primary, width: 1.6),
          ),
        ),
      ),
    );
  }

  Widget _sourcesSection(ExamPalette pal) {
    final counts = <String, int>{};
    for (final q in _all) {
      counts[_srcOf(q)] = (counts[_srcOf(q)] ?? 0) + 1;
    }
    final keys = counts.keys.toList()..sort();
    final allOn = _sources.length == keys.length;
    return _section(
      pal,
      'المصادر',
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final src in keys)
            FilterChip(
              selected: _sources.contains(src),
              showCheckmark: false,
              padding:
                  const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              materialTapTargetSize: MaterialTapTargetSize.padded,
              selectedColor: ExamPalette.primary,
              backgroundColor: pal.cardAlt,
              side: BorderSide(color: pal.border),
              label: Text(
                '${src.isEmpty ? 'أخرى' : src.toUpperCase()}  ·  ${counts[src]}',
                style: pal.style(12,
                    weight: FontWeight.w700,
                    color: _sources.contains(src) ? Colors.white : pal.text),
              ),
              onSelected: (on) => _update(() {
                on ? _sources.add(src) : _sources.remove(src);
              }),
            ),
        ],
      ),
      trailing: TextButton(
        onPressed: () => _update(() {
          allOn ? _sources.clear() : _sources.addAll(keys);
        }),
        child: Text(allOn ? 'إلغاء الكل' : 'تحديد الكل',
            style: pal.style(12, color: ExamPalette.primary)),
      ),
    );
  }

  Widget _topicsSection(ExamPalette pal) {
    // topic -> subTopic -> questions, restricted to the chosen sources
    final tree = <String, Map<String, int>>{};
    for (final q in _all.where((q) => _sources.contains(_srcOf(q)))) {
      final subs = tree.putIfAbsent(_topicOf(q), () => {});
      subs[_subOf(q)] = (subs[_subOf(q)] ?? 0) + 1;
    }
    final topics = tree.keys.toList()..sort();
    final everyKey = [
      for (final t in topics)
        for (final s in tree[t]!.keys) '$t$_sep$s',
    ];
    final allOn = everyKey.isNotEmpty && everyKey.every(_topicKeys.contains);

    return _section(
      pal,
      'المواضيع',
      topics.isEmpty
          ? Text('اختر مصدراً واحداً على الأقل',
              style: pal.style(13, color: pal.muted))
          : Column(children: [
              for (final topic in topics) _topicTile(pal, topic, tree[topic]!),
            ]),
      trailing: TextButton(
        onPressed: everyKey.isEmpty
            ? null
            : () => _update(() {
                  allOn
                      ? _topicKeys.removeAll(everyKey)
                      : _topicKeys.addAll(everyKey);
                }),
        child: Text(allOn ? 'إلغاء الكل' : 'تحديد الكل',
            style: pal.style(12, color: ExamPalette.primary)),
      ),
    );
  }

  Widget _topicTile(ExamPalette pal, String topic, Map<String, int> subs) {
    final keys = [for (final s in subs.keys) '$topic$_sep$s'];
    final selectedCount = keys.where(_topicKeys.contains).length;
    final bool? state = selectedCount == keys.length
        ? true
        : (selectedCount == 0 ? false : null);
    final total = subs.values.fold<int>(0, (a, b) => a + b);
    final open = _expanded.contains(topic);
    final hasRealSubs = !(subs.length == 1 && subs.keys.first == 'غير محدد');

    return Column(children: [
      InkWell(
        onTap: hasRealSubs
            ? () => setState(
                () => open ? _expanded.remove(topic) : _expanded.add(topic))
            : () => _update(() {
                  state == true
                      ? _topicKeys.removeAll(keys)
                      : _topicKeys.addAll(keys);
                }),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Checkbox(
              tristate: true,
              value: state,
              activeColor: ExamPalette.primary,
              onChanged: (_) => _update(() {
                state == true
                    ? _topicKeys.removeAll(keys)
                    : _topicKeys.addAll(keys);
              }),
            ),
            Expanded(
              child: Text(topic,
                  style: pal.style(14, weight: FontWeight.w700)),
            ),
            Text('$total', style: pal.style(12, color: pal.muted)),
            if (hasRealSubs)
              Icon(open ? Icons.expand_less : Icons.expand_more,
                  color: pal.muted),
          ]),
        ),
      ),
      if (open && hasRealSubs)
        for (final sub in subs.keys.toList()..sort())
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 28),
            child: InkWell(
              onTap: () => _update(() {
                final k = '$topic$_sep$sub';
                _topicKeys.contains(k)
                    ? _topicKeys.remove(k)
                    : _topicKeys.add(k);
              }),
              child: Row(children: [
                Checkbox(
                  value: _topicKeys.contains('$topic$_sep$sub'),
                  activeColor: ExamPalette.primary,
                  visualDensity: VisualDensity.compact,
                  onChanged: (_) => _update(() {
                    final k = '$topic$_sep$sub';
                    _topicKeys.contains(k)
                        ? _topicKeys.remove(k)
                        : _topicKeys.add(k);
                  }),
                ),
                Expanded(
                    child: Text(sub, style: pal.style(13, color: pal.text))),
                Text('${subs[sub]}', style: pal.style(12, color: pal.muted)),
                const SizedBox(width: 8),
              ]),
            ),
          ),
    ]);
  }

  /// "ركّز على أخطائي": put earlier mistakes (inside the current choice of
  /// sources and topics) first. Off when there are none.
  Widget _focusSection(ExamPalette pal) {
    final available = _pool.where((q) => _mistakeIds.contains(q.id)).length;
    final on = _focusMistakes && available > 0;
    return _section(
      pal,
      'ركّز على أخطائي',
      Text(
        available > 0
            ? '$available سؤالاً أخطأت فيها أو تركتها في اختباراتك السابقة. عند التشغيل تأتي أولاً، ويكمل الباقي من أسئلة أخرى.'
            : 'لا توجد أخطاء سابقة ضمن المصادر والمواضيع المختارة.',
        style: pal.style(12.5, color: pal.muted),
      ),
      trailing: Switch(
        value: on,
        activeThumbColor: Colors.white,
        activeTrackColor: ExamPalette.primary,
        onChanged: available > 0
            ? (v) => setState(() => _focusMistakes = v)
            : null,
      ),
    );
  }

  Widget _stepper(ExamPalette pal,
      {required int value,
      required String unit,
      required VoidCallback? onMinus,
      required VoidCallback? onPlus}) {
    Widget btn(IconData icon, VoidCallback? onTap) => IconButton.filledTonal(
          onPressed: onTap,
          icon: Icon(icon, size: 26),
          iconSize: 26,
          style: IconButton.styleFrom(
            minimumSize: const Size(52, 52),
            backgroundColor: ExamPalette.primary.withValues(alpha: 0.12),
            foregroundColor: ExamPalette.primary,
          ),
        );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        btn(Icons.remove, onMinus),
        Container(
          width: 120,
          alignment: Alignment.center,
          child: Text.rich(TextSpan(children: [
            TextSpan(
                text: '$value',
                style: pal.style(26, weight: FontWeight.w900)),
            TextSpan(text: '  $unit', style: pal.style(13, color: pal.muted)),
          ])),
        ),
        btn(Icons.add, onPlus),
      ],
    );
  }

  Widget _countSection(ExamPalette pal) {
    final max = _pool.length;
    return _section(
      pal,
      'عدد الأسئلة',
      max == 0
          ? Text('لا توجد أسئلة مطابقة للاختيار',
              style: pal.style(13, color: ExamPalette.wrong))
          : Column(children: [
              _stepper(
                pal,
                value: _count,
                unit: 'من $max',
                onMinus: _count > 1
                    ? () => _update(() {
                          _countTouched = true;
                          _count--;
                        })
                    : null,
                onPlus: _count < max
                    ? () => _update(() {
                          _countTouched = true;
                          _count++;
                        })
                    : null,
              ),
              if (max > 1)
                Slider(
                  min: 1,
                  max: max.toDouble(),
                  value: _count.clamp(1, max).toDouble(),
                  activeColor: ExamPalette.primary,
                  onChanged: (v) => _update(() {
                    _countTouched = true;
                    _count = v.round();
                  }),
                ),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final n in <int>{10, 20, 50, 100, max}
                    .where((n) => n <= max && n >= 1))
                  ActionChip(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                    label: Text(n == max ? 'الكل ($n)' : '$n',
                        style: pal.style(13,
                            weight: FontWeight.w700,
                            color: _count == n ? Colors.white : pal.text)),
                    backgroundColor:
                        _count == n ? ExamPalette.primary : pal.cardAlt,
                    side: BorderSide(
                        color: _count == n ? ExamPalette.primary : pal.border),
                    onPressed: () => _update(() {
                      _countTouched = true;
                      _count = n;
                    }),
                  ),
              ]),
            ]),
    );
  }

  Widget _timeSection(ExamPalette pal) {
    return _section(
      pal,
      'وقت الاختبار',
      Column(children: [
        _stepper(
          pal,
          value: _minutes,
          unit: 'دقيقة',
          onMinus: _minutes > 5
              ? () => _update(() {
                    _minutesTouched = true;
                    _minutes = (_minutes - 5).clamp(5, 600);
                  })
              : null,
          onPlus: _minutes < 600
              ? () => _update(() {
                    _minutesTouched = true;
                    _minutes = (_minutes + 5).clamp(5, 600);
                  })
              : null,
        ),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final m in const [15, 30, 45, 60, 90, 120, 180])
            ActionChip(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              label: Text('$m د',
                  style: pal.style(13,
                      weight: FontWeight.w700,
                      color: _minutes == m ? Colors.white : pal.text)),
              backgroundColor:
                  _minutes == m ? ExamPalette.primary : pal.cardAlt,
              side: BorderSide(
                  color: _minutes == m ? ExamPalette.primary : pal.border),
              onPressed: () => _update(() {
                _minutesTouched = true;
                _minutes = m;
              }),
            ),
        ]),
      ]),
    );
  }

  @override
  void dispose() {
    _nameCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);
    final pal = ExamPalette(provider.isDarkTheme);
    final canStart = !_starting && _count >= 1 && _pool.isNotEmpty;

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: AppBar(
        backgroundColor: ExamPalette.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text('إنشاء اختبار',
            style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.w800,
                color: Colors.white)),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(14),
                  children: [
                    if (!_online)
                      Container(
                        margin: const EdgeInsets.only(bottom: 14),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: ExamPalette.unsure.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(children: [
                          const Icon(Icons.wifi_off_rounded,
                              color: ExamPalette.unsure),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'أنت غير متصل. يمكنك بدء الاختبار، لكن الصور التي لم تُفتح من قبل لن تظهر حتى يعود الاتصال.',
                              style: pal.style(12, weight: FontWeight.w600),
                            ),
                          ),
                        ]),
                      ),
                    _nameSection(pal),
                    _sourcesSection(pal),
                    _topicsSection(pal),
                    _focusSection(pal),
                    _countSection(pal),
                    _timeSection(pal),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                decoration: BoxDecoration(
                  color: pal.card,
                  border: Border(top: BorderSide(color: pal.border)),
                ),
                child: SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: ExamPalette.primary,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: pal.idle,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: _starting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.play_arrow_rounded),
                    label: Text(
                      canStart || _starting
                          ? 'ابدأ الاختبار  ·  $_count سؤال  ·  $_minutes د'
                          : 'ابدأ الاختبار',
                      style: pal.style(15,
                          weight: FontWeight.w800, color: Colors.white),
                    ),
                    onPressed: canStart ? _start : null,
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
