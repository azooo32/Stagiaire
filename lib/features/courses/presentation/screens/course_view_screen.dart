import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/providers/app_provider.dart';
import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import '../course_pdf_opener.dart';
import '../course_practice_navigator.dart';
import '../widgets/course_palette.dart';

/// A course as the student sees it: folders and lectures, read-only.
/// Without a subscription the tree can be browsed, free-preview lectures
/// open, the rest show a lock.
class CourseViewScreen extends StatefulWidget {
  final StudentCourse course;
  const CourseViewScreen({super.key, required this.course});

  @override
  State<CourseViewScreen> createState() => _CourseViewScreenState();
}

class _CourseViewScreenState extends State<CourseViewScreen> {
  final _repo = CoursesRepository();
  CourseTree _tree = const CourseTree(folders: [], items: []);
  final Set<String> _expanded = {};
  bool _loading = true;
  String? _error;

  Course get _course => widget.course.course;
  bool get _hasAccess => widget.course.hasAccess;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final tree = await _repo.fetchTree(_course.id);
      if (!mounted) return;
      setState(() {
        _tree = tree.visibleToStudents();
        _error = null;
        // A course with one top folder opens it right away.
        final top = _tree.childFolders(null);
        if (top.length == 1 && _tree.childItems(null).isEmpty) {
          _expanded.add(top.first.id);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = courseErrorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openItem(CourseItem item) async {
    if (!_hasAccess && !item.isFreePreview) {
      _showLocked();
      return;
    }
    await CoursePdfOpener.open(
      context,
      item: item,
      canManageLectures: false,
      practiceLinks: CoursePracticeNavigator.linksFor(item, hasAccess: _hasAccess),
      onPracticeLink: (link) => CoursePracticeNavigator.open(context, link),
    );
  }

  void _showLocked() {
    final dark = Provider.of<AppProvider>(context, listen: false).isDarkTheme;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: CoursePalette(dark).card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('المحاضرة مغلقة',
            textAlign: TextAlign.center,
            style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold)),
        content: const Text(
          'هذه المحاضرة تتطلب الاشتراك بالكورس. يرجى التواصل مع الإدارة لتفعيل الاشتراك.',
          textAlign: TextAlign.center,
          style: TextStyle(fontFamily: 'Cairo'),
        ),
        actionsAlignment: MainAxisAlignment.spaceEvenly,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق',
                style: TextStyle(fontFamily: 'Cairo', color: Colors.grey)),
          ),
          ElevatedButton.icon(
            onPressed: () async {
              final url = Uri.parse('https://t.me/Subscribemoh');
              try {
                await launchUrl(url, mode: LaunchMode.externalApplication);
              } catch (_) {}
            },
            icon: const FaIcon(FontAwesomeIcons.telegram, size: 16, color: Colors.white),
            label: const Text('تفعيل الاشتراك',
                style: TextStyle(
                    fontFamily: 'Cairo', fontWeight: FontWeight.bold, color: Colors.white)),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF229ED9),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = Provider.of<AppProvider>(context).isDarkTheme;
    final pal = CoursePalette(dark);
    return Scaffold(
      backgroundColor: pal.bg,
      appBar: pal.appBar(_course.title),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 40),
          children: [
            _header(pal),
            const SizedBox(height: 14),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(_error!, textAlign: TextAlign.center, style: pal.style(13.5, color: pal.muted)),
              )
            else if (_tree.items.isEmpty)
              Padding(
                padding: const EdgeInsets.all(40),
                child: Text('لا توجد محاضرات بعد',
                    textAlign: TextAlign.center, style: pal.style(14, color: pal.muted)),
              )
            else
              Container(
                decoration: BoxDecoration(
                  color: pal.card,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: pal.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(children: _rows(pal, null, 0)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _header(CoursePalette pal) {
    final sc = widget.course;
    return Container(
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
            const Icon(Icons.person_outline_rounded, size: 18, color: CoursePalette.primary),
            const SizedBox(width: 6),
            Expanded(
              child: Text(sc.lecturerName, style: pal.style(14, weight: FontWeight.w700)),
            ),
            _hasAccess
                ? pal.badge('مشترك', const Color(0xFF22A66A))
                : pal.badge('مقفل', const Color(0xFF94A3B8)),
          ]),
          const SizedBox(height: 6),
          Text('${_course.stage} · ${_tree.items.length} محاضرة',
              style: pal.style(12.5, color: pal.muted)),
          if (_course.description.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(_course.description, style: pal.style(13.5, weight: FontWeight.w500)),
          ],
          if (!_hasAccess) ...[
            const SizedBox(height: 10),
            Text(
              _tree.items.any((i) => i.isFreePreview)
                  ? 'يمكنك فتح المحاضرات المجانية. باقي المحاضرات تُفتح بعد الاشتراك.'
                  : 'تُفتح المحاضرات بعد الاشتراك بالكورس.',
              style: pal.style(12.5, weight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed: _showLocked,
                icon: const Icon(Icons.lock_open_rounded, size: 18),
                label: const Text('تفعيل الاشتراك', style: TextStyle(fontFamily: 'Cairo')),
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _rows(CoursePalette pal, String? parentId, int depth) {
    final out = <Widget>[];
    for (final f in _tree.childFolders(parentId)) {
      out.add(_folderRow(pal, f, depth));
      if (_expanded.contains(f.id)) out.addAll(_rows(pal, f.id, depth + 1));
    }
    for (final item in _tree.childItems(parentId)) {
      out.add(_itemRow(pal, item, depth));
    }
    return out;
  }

  EdgeInsetsGeometry _indent(int depth) =>
      EdgeInsetsDirectional.only(start: 12.0 + depth * 22.0, end: 14);

  Widget _folderRow(CoursePalette pal, CourseFolder f, int depth) {
    final open = _expanded.contains(f.id);
    return InkWell(
      onTap: () => setState(() => open ? _expanded.remove(f.id) : _expanded.add(f.id)),
      child: Container(
        padding: _indent(depth),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.border, width: 0.6))),
        child: Row(children: [
          Icon(open ? Icons.expand_more_rounded : Icons.chevron_left_rounded, color: pal.muted),
          const SizedBox(width: 2),
          Icon(open ? Icons.folder_open_rounded : Icons.folder_rounded, color: const Color(0xFFF5A623)),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 13),
              child: Text(f.title, style: pal.style(14.5, weight: FontWeight.w700)),
            ),
          ),
          Text('${_tree.itemCountUnder(f.id)}', style: pal.style(12, color: pal.muted)),
        ]),
      ),
    );
  }

  Widget _itemRow(CoursePalette pal, CourseItem item, int depth) {
    final open = _hasAccess || item.isFreePreview;
    return InkWell(
      onTap: () => _openItem(item),
      child: Container(
        padding: _indent(depth),
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.border, width: 0.6))),
        child: Row(children: [
          const SizedBox(width: 26),
          Icon(Icons.picture_as_pdf_rounded,
              color: open ? const Color(0xFFE5484D) : pal.muted),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: pal.style(14,
                          weight: FontWeight.w600,
                          color: open ? pal.text : pal.muted)),
                  if ((item.isFreePreview && !_hasAccess) || item.links.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Wrap(children: [
                        if (item.isFreePreview && !_hasAccess)
                          pal.badge('مجانية', const Color(0xFF22A66A)),
                        if (item.links.isNotEmpty)
                          pal.badge('فيها أسئلة للتدرّب', CoursePalette.primary),
                      ]),
                    ),
                ],
              ),
            ),
          ),
          Icon(open ? Icons.chevron_left_rounded : Icons.lock_outline_rounded,
              color: pal.muted, size: 20),
        ]),
      ),
    );
  }
}
