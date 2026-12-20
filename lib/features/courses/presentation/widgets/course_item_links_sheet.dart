import 'package:flutter/material.dart';

import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import 'course_palette.dart';

/// Manages the MCQ of one PDF (the practice card after its last page).
/// A link opens exactly the linked bank part (whole subject, one title,
/// one subtitle, or single picked questions) for the course's subscribers.
/// Returns true if anything changed, so the editor reloads.
Future<bool> showCourseItemLinksSheet(
  BuildContext context, {
  required bool dark,
  required Course course,
  required CourseItem item,
}) async {
  final changed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: CoursePalette(dark).card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (_) => _LinksSheet(dark: dark, course: course, item: item),
  );
  return changed == true;
}

enum _Step { list, subject, title, subtitle, questions }

class _LinksSheet extends StatefulWidget {
  final bool dark;
  final Course course;
  final CourseItem item;
  const _LinksSheet(
      {required this.dark, required this.course, required this.item});

  @override
  State<_LinksSheet> createState() => _LinksSheetState();
}

class _LinksSheetState extends State<_LinksSheet> {
  final _repo = CoursesRepository();
  late List<CourseItemLink> _links = [...widget.item.links];
  bool _changed = false;
  bool _busy = false;
  _Step _step = _Step.list;

  List<Map<String, dynamic>> _subjects = const [];
  Map<String, dynamic>? _subject;
  // title name -> its rows (one per subtitle), in bank order
  Map<String, List<BankTitleRow>> _titles = const {};
  String? _title;

  // Picking single questions of [_title] (and [_pickSub] if set).
  String? _pickSub;
  List<BankQuestionPick> _picks = const [];
  final Set<int> _chosen = {};

  CoursePalette get pal => CoursePalette(widget.dark);

  Future<void> _run(Future<void> Function() job) async {
    setState(() => _busy = true);
    try {
      await job();
    } catch (e) {
      if (mounted) showCourseSnack(context, courseErrorText(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Real rows (with their ids) from the server.
  Future<void> _reloadLinks() async {
    final tree = await _repo.fetchTree(widget.course.id);
    final item = tree.items.where((i) => i.id == widget.item.id);
    _links = item.isEmpty ? const [] : item.first.links;
  }

  Future<void> _openSubjects() => _run(() async {
        _subjects = await _repo.fetchCourseSubjects(widget.course);
        _step = _Step.subject;
      });

  Future<void> _pickSubject(Map<String, dynamic> s) => _run(() async {
        _subject = s;
        final rows =
            await _repo.fetchTitles(widget.course, (s['id'] as num).toInt());
        final grouped = <String, List<BankTitleRow>>{};
        for (final r in rows) {
          if (r.name.trim().isEmpty) continue;
          grouped.putIfAbsent(r.name, () => []).add(r);
        }
        _titles = grouped;
        _step = _Step.title;
      });

  Future<void> _save({
    required String type,
    String? title,
    String? subTitle,
    int? titleRowId,
  }) =>
      _run(() async {
        final subjectId = (_subject!['id'] as num).toInt();
        final exists = _links.any((l) =>
            l.subjectId == subjectId &&
            l.linkType == type &&
            (l.title ?? '') == (title ?? '') &&
            (l.subTitle ?? '') == (subTitle ?? ''));
        if (exists) {
          if (mounted) showCourseSnack(context, 'هذا الرابط موجود مسبقاً');
          _step = _Step.list;
          return;
        }
        await _repo.addLink(
          itemId: widget.item.id,
          linkType: type,
          subjectId: subjectId,
          title: title,
          subTitle: subTitle,
          titleRowId: titleRowId,
          orderIndex: _links.length,
        );
        _changed = true;
        await _reloadLinks();
        _step = _Step.list;
      });

  Set<int> get _linkedQuestionIds => {
        for (final l in _links)
          if (l.isQuestion && l.questionId != null) l.questionId!
      };

  Future<void> _openQuestions(String? subTitle) => _run(() async {
        _pickSub = subTitle;
        _chosen.clear();
        _picks = await _repo.fetchBankQuestionList(
          courseId: widget.course.id,
          subjectId: (_subject!['id'] as num).toInt(),
          title: _title!,
          subTitle: subTitle,
        );
        _step = _Step.questions;
      });

  Future<void> _saveQuestions() => _run(() async {
        final subjectId = (_subject!['id'] as num).toInt();
        var order = _links.length;
        for (final q in _picks.where((q) => _chosen.contains(q.id))) {
          final text = q.preview.trim();
          await _repo.addLink(
            itemId: widget.item.id,
            linkType: 'question',
            subjectId: subjectId,
            title: _title,
            subTitle: q.subTitle,
            questionId: q.id,
            label: text.length > 90 ? '${text.substring(0, 90)}…' : text,
            orderIndex: order++,
          );
        }
        _changed = true;
        _chosen.clear();
        await _reloadLinks();
        _step = _Step.list;
      });

  Future<void> _delete(CourseItemLink link) async {
    final ok = await confirmCourseAction(
      context,
      title: 'حذف الرابط',
      message:
          'سيُغلق هذا الجزء من البنك عن مشتركي الكورس الذين لا يملكون اشتراكاً بالبنك. تقدمهم يبقى محفوظاً.',
      confirm: 'حذف',
      destructive: true,
    );
    if (!ok) return;
    await _run(() async {
      await _repo.deleteLink(link.id);
      _changed = true;
      _links = _links.where((l) => l.id != link.id).toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_step != _Step.list) {
          setState(() => _step = switch (_step) {
                _Step.questions => _Step.subtitle,
                _Step.subtitle => _Step.title,
                _Step.title => _Step.subject,
                _ => _Step.list,
              });
        } else {
          Navigator.pop(context, _changed);
        }
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                  color: pal.border, borderRadius: BorderRadius.circular(4)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 16, 4),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(
                        _step == _Step.list
                            ? Icons.close_rounded
                            : Icons.arrow_back_rounded,
                        color: pal.text),
                    onPressed: () => Navigator.maybePop(context),
                  ),
                  Expanded(
                    child: Text(_heading,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: pal.style(16.5, weight: FontWeight.w800)),
                  ),
                  if (_busy)
                    const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2)),
                ],
              ),
            ),
            Flexible(child: _body()),
          ],
        ),
      ),
    );
  }

  String get _heading => switch (_step) {
        _Step.list => 'أسئلة MCQ: ${widget.item.title}',
        _Step.subject => 'اختر المادة (${widget.course.stagesLabel})',
        _Step.title => _subject?['name']?.toString() ?? '',
        _Step.subtitle => _title ?? '',
        _Step.questions => _pickSub ?? _title ?? '',
      };

  List<String> get _universities => widget.course.universities;

  String _count(int n) =>
      _universities.isEmpty || _repo.bankByUniversity
          ? '$n سؤال'
          : '$n سؤال (كل الجامعات)';

  /// Says whose questions the lists and their counts are.
  Widget _universityNote() => _universities.isEmpty
      ? const SizedBox.shrink()
      : Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text('أسئلة: ${_universities.join('، ')}',
              style: pal.style(12.5, weight: FontWeight.w500, color: pal.muted)),
        );

  Widget _tile({
    required IconData icon,
    required String title,
    String? subtitle,
    VoidCallback? onTap,
    Widget? trailing,
    Color? color,
  }) =>
      ListTile(
        leading: Icon(icon, color: color ?? CoursePalette.primary),
        title: Text(title, style: pal.style(14, weight: FontWeight.w700)),
        subtitle: subtitle == null
            ? null
            : Text(subtitle, style: pal.style(12, color: pal.muted)),
        trailing: trailing,
        onTap: _busy ? null : onTap,
      );

  Widget _body() {
    switch (_step) {
      case _Step.list:
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 20),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'تظهر هذه الأسئلة للطالب كبطاقة MCQ بعد آخر صفحة من المحاضرة. اربط مادة أو تايتل أو سب تايتل، أو اختر أسئلة محددة.',
                style:
                    pal.style(12.5, weight: FontWeight.w500, color: pal.muted),
              ),
            ),
            if (_links.isEmpty)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Center(
                    child: Text('لا توجد روابط بعد',
                        style: pal.style(13, color: pal.muted))),
              ),
            for (final l in _links)
              _tile(
                icon: l.isQuestion ? Icons.quiz_outlined : Icons.link_rounded,
                title: l.display,
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline_rounded,
                      color: Color(0xFFE5484D)),
                  onPressed: _busy ? null : () => _delete(l),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _openSubjects,
                icon: const Icon(Icons.add_link_rounded),
                label: Text('إضافة أسئلة',
                    style: pal.style(14, color: CoursePalette.primary)),
              ),
            ),
          ],
        );

      case _Step.subject:
        if (_subjects.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
                _universities.isEmpty
                    ? 'لا توجد بنوك لمرحلة ${widget.course.stagesLabel}'
                    : 'لا توجد أسئلة لـ ${widget.course.stagesLabel} في ${_universities.join('، ')}',
                style: pal.style(13, color: pal.muted)),
          );
        }
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 20),
          children: [
            _universityNote(),
            for (final s in _subjects)
              _tile(
                icon: Icons.menu_book_rounded,
                title: s['name']?.toString() ?? '',
                subtitle: '${s['total_questions'] ?? 0} سؤال',
                onTap: () => _pickSubject(s),
                trailing: const Icon(Icons.chevron_left_rounded),
              ),
          ],
        );

      case _Step.title:
        final total = _titles.values
            .expand((rows) => rows)
            .fold<int>(0, (a, r) => a + r.totalQuestions);
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 20),
          children: [
            _tile(
              icon: Icons.select_all_rounded,
              color: const Color(0xFF22A66A),
              title: 'ربط المادة كلها',
              subtitle: _count(total),
              onTap: () => _save(type: 'subject'),
            ),
            const Divider(height: 1),
            for (final entry in _titles.entries)
              _tile(
                icon: Icons.topic_outlined,
                title: entry.key,
                subtitle: _count(entry.value
                    .fold<int>(0, (a, r) => a + r.totalQuestions)),
                onTap: () => setState(() {
                  _title = entry.key;
                  _step = _Step.subtitle;
                }),
                trailing: const Icon(Icons.chevron_left_rounded),
              ),
          ],
        );

      case _Step.subtitle:
        final rows = _titles[_title] ?? const <BankTitleRow>[];
        final subs = rows.where((r) => r.subTitle.trim().isNotEmpty).toList();
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 20),
          children: [
            _tile(
              icon: Icons.select_all_rounded,
              color: const Color(0xFF22A66A),
              title: 'ربط التايتل كله',
              subtitle:
                  _count(rows.fold<int>(0, (a, r) => a + r.totalQuestions)),
              onTap: () => _save(
                type: 'title',
                title: _title,
                titleRowId: rows.isEmpty ? null : rows.first.id,
              ),
            ),
            _tile(
              icon: Icons.checklist_rounded,
              title: 'اختيار أسئلة محددة من التايتل',
              subtitle: 'تختار الأسئلة واحداً واحداً',
              onTap: () => _openQuestions(null),
              trailing: const Icon(Icons.chevron_left_rounded),
            ),
            if (subs.isNotEmpty) const Divider(height: 1),
            for (final r in subs)
              _tile(
                icon: Icons.subdirectory_arrow_left_rounded,
                title: r.subTitle,
                subtitle: _count(r.totalQuestions),
                onTap: () => _save(
                  type: 'subtitle',
                  title: _title,
                  subTitle: r.subTitle,
                  titleRowId: r.id,
                ),
                // Pick single questions of this subtitle instead.
                trailing: IconButton(
                  tooltip: 'اختيار أسئلة محددة',
                  icon: const Icon(Icons.checklist_rounded),
                  color: CoursePalette.primary,
                  onPressed: _busy ? null : () => _openQuestions(r.subTitle),
                ),
              ),
          ],
        );

      case _Step.questions:
        final linked = _linkedQuestionIds;
        if (_picks.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(24),
            child: Text('لا توجد أسئلة هنا',
                style: pal.style(13, color: pal.muted)),
          );
        }
        return Column(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final q in _picks)
                  CheckboxListTile(
                    value: linked.contains(q.id) || _chosen.contains(q.id),
                    onChanged: linked.contains(q.id) || _busy
                        ? null
                        : (v) => setState(() => v == true
                            ? _chosen.add(q.id)
                            : _chosen.remove(q.id)),
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(q.preview,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        textDirection: TextDirection.ltr,
                        style: pal.style(13, weight: FontWeight.w500)),
                    subtitle: Text(
                      [
                        if (linked.contains(q.id)) 'مضاف مسبقاً',
                        if ((q.subTitle ?? '').trim().isNotEmpty) q.subTitle!,
                        if ((q.source ?? '').trim().isNotEmpty) q.source!,
                      ].join('  ·  '),
                      style: pal.style(12, color: pal.muted),
                    ),
                  ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: CoursePalette.primary,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: _chosen.isEmpty || _busy ? null : _saveQuestions,
                  child: Text(
                    _chosen.isEmpty
                        ? 'اختر سؤالاً واحداً على الأقل'
                        : 'إضافة ${_chosen.length} سؤال',
                    style: const TextStyle(
                        fontFamily: 'Cairo', fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
          ),
        ]);
    }
  }
}
