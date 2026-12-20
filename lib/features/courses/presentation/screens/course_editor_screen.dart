import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/providers/app_provider.dart';
import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import '../course_pdf_opener.dart';
import '../widgets/course_form_sheet.dart';
import '../widgets/course_item_links_sheet.dart';
import '../widgets/course_palette.dart';
import '../widgets/course_cover.dart';
import '../widgets/course_explore_card.dart';
import '../widgets/course_practice_page.dart';
import '../widgets/course_price_sheet.dart';

/// Lecturer's editor for one course: nested folders, PDF lectures, bank
/// links, and sending the course for the owner's review.
///
/// Before the first publish folders and lectures can be deleted. After it
/// they can only be hidden, so students never lose notes on a lecture.
class CourseEditorScreen extends StatefulWidget {
  final Course course;
  const CourseEditorScreen({super.key, required this.course});

  @override
  State<CourseEditorScreen> createState() => _CourseEditorScreenState();
}

class _CourseEditorScreenState extends State<CourseEditorScreen> {
  static const int _maxPdfBytes = 100 * 1024 * 1024; // bucket limit

  final _repo = CoursesRepository();
  late Course _course = widget.course;
  CourseTree _tree = const CourseTree(folders: [], items: []);
  final Set<String> _expanded = {};
  bool _loading = true;
  String? _busy; // text of a running long job (uploads)
  StudentCourse? _card; // how students see the course in the explorer

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final results = await Future.wait([
        _repo.fetchCourse(_course.id),
        _repo.fetchTree(_course.id),
      ]);
      if (!mounted) return;
      setState(() {
        final c = results[0] as Course?;
        if (c != null) _course = c;
        _tree = results[1] as CourseTree;
      });
    } catch (e) {
      if (mounted) showCourseSnack(context, courseErrorText(e), error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    _loadCardPreview();
  }

  /// Only for the preview: a failure here hides nothing else.
  Future<void> _loadCardPreview() async {
    try {
      final card = await _repo.fetchCardPreview(_course);
      if (mounted) setState(() => _card = card);
    } catch (_) {}
  }

  /// Runs one change, shows Supabase's (Arabic) error if any, then reloads.
  Future<void> _act(Future<void> Function() job, {String? done}) async {
    try {
      await job();
      if (done != null && mounted) showCourseSnack(context, done);
    } catch (e) {
      if (mounted) showCourseSnack(context, courseErrorText(e), error: true);
    }
    await _reload();
  }

  bool get _isOwner => Provider.of<AppProvider>(context, listen: false).isOwner;
  bool get _dark =>
      Provider.of<AppProvider>(context, listen: false).isDarkTheme;

  // ── Course-level actions ────────────────────────────────────────────────

  Future<void> _editCourse() async {
    final form =
        await showCourseFormSheet(context, dark: _dark, course: _course);
    if (form == null) return;
    await _act(
      () => _repo.updateCourse(
        course: _course,
        title: form.title,
        description: form.description,
        stages: form.stages,
        specialty: form.specialty,
        universities: form.universities,
      ),
      done: 'تم حفظ التعديلات',
    );
  }

  Future<void> _pickCover() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
    );
    final path = res?.files.single.path;
    if (path == null || !mounted) return;
    // Made small before upload; this only stops huge files.
    if ((res!.files.single.size) > 20 * 1024 * 1024) {
      showCourseSnack(context, 'الصورة أكبر من 20 ميغا', error: true);
      return;
    }
    setState(() => _busy = 'جاري رفع صورة الغلاف...');
    await _act(() async {
      final newPath = await _repo.setCover(_course, File(path));
      CourseCover.forget(newPath);
      CourseCover.forget(_course.coverPath);
    }, done: 'تم تغيير الغلاف');
    if (mounted) setState(() => _busy = null);
  }

  Future<void> _pickLecturerPhoto() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['jpg', 'jpeg', 'png', 'webp'],
    );
    final path = res?.files.single.path;
    if (path == null || !mounted) return;
    // Made small before upload; this only stops huge files.
    if ((res!.files.single.size) > 20 * 1024 * 1024) {
      showCourseSnack(context, 'الصورة أكبر من 20 ميغا', error: true);
      return;
    }
    setState(() => _busy = 'جاري رفع صورة المحاضر...');
    await _act(() async {
      final newPath = await _repo.setLecturerPhoto(_course, File(path));
      CourseCover.forget(newPath);
      CourseCover.forget(_course.lecturerPhotoPath);
    }, done: 'تم تغيير صورة المحاضر');
    if (mounted) setState(() => _busy = null);
  }

  Future<void> _submitForReview() async {
    if (_tree.items.isEmpty) {
      showCourseSnack(context, 'أضف محاضرة واحدة على الأقل قبل الإرسال');
      return;
    }
    final ok = await confirmCourseAction(
      context,
      title: 'إرسال للمراجعة',
      message:
          'سيراجع مالك المنصة الكورس ويحدد سعره ثم ينشره للطلاب. يمكنك الاستمرار في التعديل أثناء المراجعة.',
      confirm: 'إرسال',
    );
    if (!ok) return;
    await _act(() => _repo.setStatus(_course.id, CourseStatus.pendingReview),
        done: 'تم الإرسال للمراجعة');
  }

  Future<void> _withdrawReview() =>
      _act(() => _repo.setStatus(_course.id, CourseStatus.draft),
          done: 'أُعيد الكورس إلى المسودة');

  Future<void> _ownerSetStatus(CourseStatus status) async {
    final text = switch (status) {
      CourseStatus.published =>
        'سيظهر الكورس لطلاب ${_course.stagesLabel} في الجامعات المحددة، ويستطيع باقي الطلاب الوصول إليه من البحث.',
      CourseStatus.archived =>
        'يختفي الكورس عن الطلاب الجدد، ويبقى مفتوحاً لمن اشترك حتى ينتهي اشتراكه.',
      _ => 'تغيير حالة الكورس.',
    };
    final ok = await confirmCourseAction(context,
        title: status.label, message: text, confirm: status.label);
    if (!ok) return;
    await _act(() => _repo.setStatus(_course.id, status), done: 'تم');
  }

  // ── Folders ─────────────────────────────────────────────────────────────

  /// Folders may go 3 deep (folder › folder › folder, then PDFs), so the
  /// student never has a long path to walk.
  static const int maxFolderLevels = 3;

  /// 1 for a top folder, 2 for a folder inside it, and so on.
  int _folderLevel(String folderId) {
    final byId = {for (final f in _tree.folders) f.id: f};
    var level = 0;
    String? id = folderId;
    while (id != null && level <= maxFolderLevels + 5) {
      level++;
      id = byId[id]?.parentId;
    }
    return level;
  }

  Future<void> _newFolder(String? parentId) async {
    if (parentId != null && _folderLevel(parentId) >= maxFolderLevels) {
      showCourseSnack(context,
          'أقصى عمق $maxFolderLevels مستويات من الفولدرات. ارفع الملفات هنا مباشرة.',
          error: true);
      return;
    }
    final name = await askCourseText(context,
        title: 'فولدر جديد',
        hint: 'مثلاً: المحاضرات النظرية',
        confirm: 'إنشاء');
    if (name == null) return;
    if (parentId != null) _expanded.add(parentId);
    await _act(() => _repo.createFolder(
          courseId: _course.id,
          parentId: parentId,
          title: name,
          orderIndex: _tree.childFolders(parentId).length,
        ));
  }

  Future<void> _folderMenu(CourseFolder f, String action) async {
    switch (action) {
      case 'add_folder':
        await _newFolder(f.id);
      case 'upload':
        await _uploadInto(f.id);
      case 'rename':
        final name = await askCourseText(context,
            title: 'إعادة تسمية الفولدر', initial: f.title);
        if (name != null && name != f.title) {
          await _act(() => _repo.renameFolder(f.id, name));
        }
      case 'up':
      case 'down':
        await _move(
          'course_folders',
          _tree.childFolders(f.parentId).map((x) => x.id).toList(),
          f.id,
          action == 'up',
        );
      case 'hide':
      case 'show':
        await _act(() => _repo.setFolderHidden(f.id, action == 'hide'));
      case 'delete':
        final count = _tree.itemCountUnder(f.id);
        final ok = await confirmCourseAction(
          context,
          title: 'حذف الفولدر',
          message: count == 0
              ? 'سيُحذف الفولدر "${f.title}" وكل ما تحته.'
              : 'سيُحذف الفولدر "${f.title}" وكل ما تحته، ومعه $count محاضرة وملفاتها وتسجيلاتها. لا يمكن التراجع.',
          confirm: 'حذف',
          destructive: true,
        );
        if (ok)
          await _act(() => _repo.deleteFolder(_tree, f), done: 'تم الحذف');
    }
  }

  // ── Lectures ────────────────────────────────────────────────────────────

  Future<List<File>> _pickPdfs({required bool multiple}) async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
      allowMultiple: multiple,
    );
    if (res == null) return const [];
    final files = <File>[];
    for (final f in res.files) {
      if (f.path == null) continue;
      if (f.size > _maxPdfBytes) {
        if (mounted) {
          showCourseSnack(
              context, 'الملف "${f.name}" أكبر من 100 ميغا ولم يُرفع',
              error: true);
        }
        continue;
      }
      files.add(File(f.path!));
    }
    return files;
  }

  String _titleFromFile(File f) {
    final name =
        f.uri.pathSegments.isEmpty ? 'محاضرة' : f.uri.pathSegments.last;
    final dot = name.toLowerCase().lastIndexOf('.pdf');
    return Uri.decodeComponent(dot > 0 ? name.substring(0, dot) : name).trim();
  }

  Future<void> _uploadInto(String? folderId) async {
    final files = await _pickPdfs(multiple: true);
    if (files.isEmpty || !mounted) return;
    if (folderId != null) _expanded.add(folderId);
    var done = 0;
    String? lastId;
    final failures = <String>[];
    for (var i = 0; i < files.length; i++) {
      final title = _titleFromFile(files[i]);
      setState(() => _busy = 'جاري رفع ${i + 1} من ${files.length}: $title');
      try {
        lastId = await _repo.uploadPdf(
          courseId: _course.id,
          folderId: folderId,
          file: files[i],
          title: title.isEmpty ? 'محاضرة ${i + 1}' : title,
        );
        done++;
      } catch (e) {
        failures.add('$title: ${courseErrorText(e)}');
      }
    }
    if (mounted) setState(() => _busy = null);
    if (mounted) {
      if (failures.isEmpty) {
        showCourseSnack(
            context, done == 1 ? 'تم رفع المحاضرة' : 'تم رفع $done محاضرات');
      } else {
        showCourseSnack(
            context, 'لم يُرفع ${failures.length}: ${failures.first}',
            error: true);
      }
    }
    await _reload();
    // One new lecture: offer to choose its MCQ right away.
    if (done == 1 && files.length == 1 && lastId != null && mounted) {
      final add = await confirmCourseAction(
        context,
        title: 'أسئلة MCQ',
        message:
            'هل تريد إضافة أسئلة MCQ لهذه المحاضرة الآن؟ تظهر للطالب بعد آخر صفحة. يمكنك إضافتها لاحقاً من قائمة المحاضرة.',
        confirm: 'إضافة أسئلة',
      );
      final item = _tree.items.where((i) => i.id == lastId);
      if (add && item.isNotEmpty && mounted) {
        final changed = await showCourseItemLinksSheet(context,
            dark: _dark, course: _course, item: item.first);
        if (changed) await _reload();
      }
    }
  }

  Future<void> _itemMenu(CourseItem item, String action) async {
    switch (action) {
      case 'open':
        await _openPdf(item);
      case 'links':
        final changed = await showCourseItemLinksSheet(context,
            dark: _dark, course: _course, item: item);
        if (changed) await _reload();
      case 'rename':
        final name = await askCourseText(context,
            title: 'إعادة تسمية المحاضرة', initial: item.title);
        if (name != null && name != item.title) {
          await _act(() => _repo.renameItem(item, name));
        }
      case 'replace':
        final ok = await confirmCourseAction(
          context,
          title: 'استبدال الملف',
          message:
              'اختر النسخة الجديدة من الملف. تبقى ملاحظات الطلاب وتسجيلاتك مرتبطة بالمحاضرة، لكنها مرسومة على مواضع الصفحات القديمة، فاستبدله بنسخة بنفس ترتيب الصفحات.',
          confirm: 'اختيار الملف',
        );
        if (!ok) return;
        final files = await _pickPdfs(multiple: false);
        if (files.isEmpty || !mounted) return;
        setState(() => _busy = 'جاري رفع النسخة الجديدة...');
        await _act(() => _repo.replaceItemPdf(item, files.first),
            done: 'تم استبدال الملف');
        if (mounted) setState(() => _busy = null);
      case 'free_on':
      case 'free_off':
        await _act(
            () => _repo.setItemFreePreview(item.id, action == 'free_on'));
      case 'move':
        await _moveItemToFolder(item);
      case 'up':
      case 'down':
        await _move(
          'course_items',
          _tree.childItems(item.folderId).map((x) => x.id).toList(),
          item.id,
          action == 'up',
        );
      case 'hide':
      case 'show':
        await _act(() => _repo.setItemHidden(item.id, action == 'hide'));
      case 'delete':
        final ok = await confirmCourseAction(
          context,
          title: 'حذف المحاضرة',
          message:
              'سيُحذف "${item.title}" وملفه وتسجيلاتك عليه. لا يمكن التراجع.',
          confirm: 'حذف',
          destructive: true,
        );
        if (ok) await _act(() => _repo.deleteItem(item), done: 'تم الحذف');
    }
  }

  /// The lecturer sees the lecture as students do, practice page included.
  Future<void> _openPdf(CourseItem item) => CoursePdfOpener.open(
        context,
        item: item,
        canManageLectures: true,
        trailingBuilder: CoursePractice.trailing(item, true, _course.universities),
      );

  Future<void> _moveItemToFolder(CourseItem item) async {
    final options = <MapEntry<String?, String>>[
      const MapEntry(null, 'الصفحة الرئيسية للكورس'),
      for (final f in _tree.folders) MapEntry(f.id, _tree.folderPath(f.id)),
    ]..sort((a, b) =>
        a.key == null ? -1 : (b.key == null ? 1 : a.value.compareTo(b.value)));
    final target = await showDialog<MapEntry<String?, String>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('نقل إلى',
            style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.w800)),
        children: [
          for (final o in options)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, o),
              child: Row(children: [
                Icon(
                    o.key == null ? Icons.home_outlined : Icons.folder_outlined,
                    size: 20,
                    color:
                        o.key == item.folderId ? CoursePalette.primary : null),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(o.value,
                      style: TextStyle(
                          fontFamily: 'Cairo',
                          fontWeight: o.key == item.folderId
                              ? FontWeight.w800
                              : FontWeight.w500)),
                ),
              ]),
            ),
        ],
      ),
    );
    if (target == null || target.key == item.folderId) return;
    if (target.key != null) _expanded.add(target.key!);
    await _act(() => _repo.moveItem(
        item.id, target.key, _tree.childItems(target.key).length));
  }

  Future<void> _move(String table, List<String> ids, String id, bool up) async {
    final i = ids.indexOf(id);
    final j = up ? i - 1 : i + 1;
    if (i < 0 || j < 0 || j >= ids.length) return;
    final next = [...ids];
    next[i] = ids[j];
    next[j] = ids[i];
    await _act(() => _repo.saveOrder(table, next));
  }

  // ── UI ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final dark = Provider.of<AppProvider>(context).isDarkTheme;
    final pal = CoursePalette(dark);

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: pal.appBar(_course.title, actions: [
        IconButton(
          tooltip: 'صورة الغلاف',
          icon: const Icon(Icons.image_outlined),
          onPressed: _busy == null ? _pickCover : null,
        ),
        IconButton(
          tooltip: 'صورة المحاضر',
          icon: const Icon(Icons.account_circle_outlined),
          onPressed: _busy == null ? _pickLecturerPhoto : null,
        ),
        IconButton(
          tooltip: 'تعديل بيانات الكورس',
          icon: const Icon(Icons.edit_outlined),
          onPressed: _busy == null ? _editCourse : null,
        ),
        // Price, minimum and discount: the owner (admins set discounts
        // from the course page).
        if (_isOwner)
          IconButton(
            tooltip: 'السعر والخصم',
            icon: const Icon(Icons.sell_outlined),
            onPressed: _busy == null
                ? () async {
                    final saved = await showCoursePriceSheet(context,
                        course: _course, dark: _dark, isOwner: true);
                    if (saved) {
                      await _reload();
                      if (mounted)
                        showCourseSnack(context, 'تم حفظ السعر والخصم');
                    }
                  }
                : null,
          ),
        if (_isOwner)
          PopupMenuButton<CourseStatus>(
            tooltip: 'حالة الكورس',
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: _ownerSetStatus,
            itemBuilder: (_) => [
              if (_course.status != CourseStatus.published)
                const PopupMenuItem(
                    value: CourseStatus.published,
                    child: Text('نشر للطلاب',
                        style: TextStyle(fontFamily: 'Cairo'))),
              if (_course.status != CourseStatus.archived &&
                  _course.wasPublished)
                const PopupMenuItem(
                    value: CourseStatus.archived,
                    child:
                        Text('أرشفة', style: TextStyle(fontFamily: 'Cairo'))),
            ],
          ),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _reload,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 120),
                children: [
                  _header(pal),
                  const SizedBox(height: 14),
                  _cardPreview(pal),
                  const SizedBox(height: 14),
                  if (_tree.folders.isEmpty && _tree.items.isEmpty)
                    _emptyTree(pal)
                  else
                    Container(
                      decoration: BoxDecoration(
                        color: pal.card,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: pal.border),
                      ),
                      clipBehavior: Clip.antiAlias,
                      // Folder and lecture names are English: the tree reads
                      // left to right (icon on the left, then the name).
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: Column(children: _rows(pal, null, 0)),
                      ),
                    ),
                ],
              ),
            ),
      bottomNavigationBar: _bottomBar(pal),
    );
  }

  Widget _header(CoursePalette pal) {
    final status = _course.status;
    Widget? action;
    String note;
    switch (status) {
      case CourseStatus.draft:
        note = 'الكورس مسودة ولا يراه الطلاب.';
        action = FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: CoursePalette.primary),
          onPressed: _busy == null ? _submitForReview : null,
          icon: const Icon(Icons.send_rounded, size: 18),
          label: const Text('إرسال للمراجعة',
              style:
                  TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.w700)),
        );
      case CourseStatus.pendingReview:
        note = 'بانتظار موافقة مالك المنصة على النشر.';
        action = OutlinedButton(
          onPressed: _busy == null ? _withdrawReview : null,
          child: const Text('سحب من المراجعة',
              style: TextStyle(fontFamily: 'Cairo')),
        );
      case CourseStatus.published:
        note = 'منشور للطلاب. الإضافات تظهر لهم مباشرة، والحذف صار إخفاءً.';
      case CourseStatus.archived:
        note =
            'مؤرشف: لا يراه الطلاب الجدد، ويبقى للمشتركين حتى ينتهي اشتراكهم.';
    }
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
            CourseCover(path: _course.coverPath, size: 44),
            const SizedBox(width: 10),
            pal.statusChip(status),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                  '${_course.stagesLabel} · ${_tree.items.length} محاضرة',
                  style: pal.style(13, color: pal.muted)),
            ),
          ]),
          const SizedBox(height: 8),
          Text(_course.universities.join('، '),
              style:
                  pal.style(12.5, weight: FontWeight.w500, color: pal.muted)),
          if (_course.description.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(_course.description,
                style: pal.style(13.5, weight: FontWeight.w500)),
          ],
          const SizedBox(height: 10),
          Text(note, style: pal.style(12.5, weight: FontWeight.w600)),
          if (action != null) ...[
            const SizedBox(height: 10),
            Align(alignment: AlignmentDirectional.centerStart, child: action),
          ],
        ],
      ),
    );
  }

  /// The explore card exactly as students will see it, with the two
  /// pictures that make it: the cover behind and the lecturer's photo.
  Widget _cardPreview(CoursePalette pal) {
    final card = _card ??
        StudentCourse(
          course: _course,
          lecturerName: 'المحاضر',
          hasAccess: false,
          pdfCount: _tree.items.where((i) => !i.isHidden).length,
          voiceMs: _tree.items.fold<int>(0, (sum, i) => sum + i.voiceMs),
        );
    Widget pick(String label, IconData icon, VoidCallback onTap) => Expanded(
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: CoursePalette.primary,
              side: BorderSide(color: pal.border),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: _busy == null ? onTap : null,
            icon: Icon(icon, size: 18),
            label: Text(label,
                style: const TextStyle(
                    fontFamily: 'Cairo', fontWeight: FontWeight.w700)),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: pal.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('بطاقة الكورس في صفحة الاستكشاف',
              style: pal.style(14.5, weight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text('هكذا يراها الطلاب: صورة الغلاف في الخلفية وصورتك أمامها.',
              style: pal.style(12, weight: FontWeight.w500, color: pal.muted)),
          const SizedBox(height: 12),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              // No onTap: a preview only, it opens nothing.
              child: CourseExploreCard(
                // A new key after a picture change re-reads both images.
                key: ValueKey(
                    '${_course.coverPath}|${_course.lecturerPhotoPath}'),
                data: StudentCourse(
                  course: _course,
                  lecturerName: card.lecturerName,
                  hasAccess: false,
                  pdfCount: card.pdfCount,
                  freeCount: card.freeCount,
                  voiceMs: card.voiceMs,
                  hasBank: card.hasBank,
                  ratingAvg: card.ratingAvg,
                  ratingCount: card.ratingCount,
                ),
                pal: pal,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(children: [
            pick('صورة الغلاف', Icons.image_outlined, _pickCover),
            const SizedBox(width: 10),
            pick('صورة المحاضر', Icons.account_circle_outlined,
                _pickLecturerPhoto),
          ]),
        ],
      ),
    );
  }

  Widget _emptyTree(CoursePalette pal) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
        child: Column(children: [
          Icon(Icons.folder_open_rounded,
              size: 52, color: CoursePalette.primary.withValues(alpha: 0.5)),
          const SizedBox(height: 10),
          Text('الكورس فارغ', style: pal.style(16, weight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(
            'أنشئ فولدرات لتقسيم المحاضرات، أو ارفع ملفات PDF مباشرة. يمكن إنشاء فولدر داخل فولدر.',
            textAlign: TextAlign.center,
            style: pal.style(13, weight: FontWeight.w500, color: pal.muted),
          ),
        ]),
      );

  Widget? _bottomBar(CoursePalette pal) {
    if (_loading) return null;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: pal.card,
          border: Border(top: BorderSide(color: pal.border)),
        ),
        child: _busy != null
            ? Row(children: [
                const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.5)),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(_busy!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: pal.style(13)),
                ),
              ])
            : Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _newFolder(null),
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: const Text('فولدر جديد',
                        style: TextStyle(
                            fontFamily: 'Cairo', fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                        backgroundColor: CoursePalette.primary),
                    onPressed: () => _uploadInto(null),
                    icon: const Icon(Icons.upload_file_rounded),
                    label: const Text('رفع PDF',
                        style: TextStyle(
                            fontFamily: 'Cairo', fontWeight: FontWeight.w700)),
                  ),
                ),
              ]),
      ),
    );
  }

  List<Widget> _rows(CoursePalette pal, String? parentId, int depth) {
    final out = <Widget>[];
    final folders = _tree.childFolders(parentId);
    final items = _tree.childItems(parentId);
    for (var i = 0; i < folders.length; i++) {
      final f = folders[i];
      out.add(_folderRow(pal, f, depth, i == 0, i == folders.length - 1));
      if (_expanded.contains(f.id)) out.addAll(_rows(pal, f.id, depth + 1));
    }
    for (var i = 0; i < items.length; i++) {
      out.add(_itemRow(pal, items[i], depth, i == 0, i == items.length - 1));
    }
    return out;
  }

  EdgeInsetsGeometry _indent(int depth) =>
      EdgeInsetsDirectional.only(start: 12.0 + depth * 22.0, end: 4);

  PopupMenuItem<String> _menuItem(String value, IconData icon, String label,
          {Color? color}) =>
      PopupMenuItem(
        value: value,
        child: Row(children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Text(label, style: TextStyle(fontFamily: 'Cairo', color: color)),
        ]),
      );

  Widget _folderRow(
      CoursePalette pal, CourseFolder f, int depth, bool first, bool last) {
    final open = _expanded.contains(f.id);
    final count = _tree.itemCountUnder(f.id);
    final published = _course.wasPublished;
    return Opacity(
      opacity: f.isHidden ? 0.5 : 1,
      child: InkWell(
        onTap: () =>
            setState(() => open ? _expanded.remove(f.id) : _expanded.add(f.id)),
        child: Container(
          padding: _indent(depth),
          decoration: BoxDecoration(
              border:
                  Border(bottom: BorderSide(color: pal.border, width: 0.6))),
          child: Row(children: [
            Icon(open ? Icons.expand_more_rounded : Icons.chevron_right_rounded,
                color: pal.muted),
            const SizedBox(width: 2),
            Icon(open ? Icons.folder_open_rounded : Icons.folder_rounded,
                color: pal.folder),
            const SizedBox(width: 10),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: Text(f.title,
                          style: pal.style(14.5, weight: FontWeight.w700)),
                    ),
                    if (f.isHidden) pal.badge('مخفي', pal.muted),
                    Text('$count', style: pal.style(12, color: pal.muted)),
                  ],
                ),
              ),
            ),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz_rounded, color: pal.muted),
              onSelected: (a) => _folderMenu(f, a),
              itemBuilder: (_) => [
                _menuItem('upload', Icons.upload_file_rounded, 'رفع PDF هنا'),
                // depth 0 = top folder: a folder inside is allowed down to
                // the 3rd level only.
                if (depth < maxFolderLevels - 1)
                  _menuItem('add_folder', Icons.create_new_folder_outlined,
                      'فولدر داخله'),
                _menuItem(
                    'rename', Icons.drive_file_rename_outline, 'إعادة تسمية'),
                if (!first)
                  _menuItem('up', Icons.arrow_upward_rounded, 'تحريك للأعلى'),
                if (!last)
                  _menuItem(
                      'down', Icons.arrow_downward_rounded, 'تحريك للأسفل'),
                if (published)
                  _menuItem(
                      f.isHidden ? 'show' : 'hide',
                      f.isHidden
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      f.isHidden ? 'إظهار للطلاب' : 'إخفاء عن الطلاب')
                else
                  _menuItem('delete', Icons.delete_outline_rounded, 'حذف',
                      color: const Color(0xFFE5484D)),
              ],
            ),
          ]),
        ),
      ),
    );
  }

  Widget _itemRow(
      CoursePalette pal, CourseItem item, int depth, bool first, bool last) {
    final published = _course.wasPublished;
    return Opacity(
      opacity: item.isHidden ? 0.5 : 1,
      child: InkWell(
        onTap: _busy == null ? () => _openPdf(item) : null,
        child: Container(
          padding: _indent(depth),
          decoration: BoxDecoration(
              border:
                  Border(bottom: BorderSide(color: pal.border, width: 0.6))),
          child: Row(children: [
            const SizedBox(width: 26),
            const Icon(Icons.picture_as_pdf_rounded, color: Color(0xFFE5484D)),
            const SizedBox(width: 10),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 11),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: pal.style(14, weight: FontWeight.w600)),
                    if (item.isFreePreview ||
                        item.isHidden ||
                        item.links.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Wrap(runSpacing: 4, children: [
                          if (item.isFreePreview)
                            pal.badge('مجاني', const Color(0xFF22A66A)),
                          if (item.isHidden) pal.badge('مخفي', pal.muted),
                          if (item.links.isNotEmpty)
                            pal.badge('${item.links.length} رابط بنك',
                                CoursePalette.primary),
                        ]),
                      ),
                  ],
                ),
              ),
            ),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz_rounded, color: pal.muted),
              enabled: _busy == null,
              onSelected: (a) => _itemMenu(item, a),
              itemBuilder: (_) => [
                _menuItem('open', Icons.mic_rounded, 'فتح وتسجيل الشرح'),
                _menuItem('links', Icons.quiz_outlined, 'أسئلة MCQ'),
                _menuItem(
                    'rename', Icons.drive_file_rename_outline, 'إعادة تسمية'),
                _menuItem('replace', Icons.swap_horiz_rounded, 'استبدال الملف'),
                item.isFreePreview
                    ? _menuItem('free_off', Icons.lock_outline_rounded,
                        'إلغاء المجانية')
                    : _menuItem(
                        'free_on', Icons.lock_open_rounded, 'جعلها مجانية'),
                _menuItem(
                    'move', Icons.drive_file_move_outline, 'نقل إلى فولدر'),
                if (!first)
                  _menuItem('up', Icons.arrow_upward_rounded, 'تحريك للأعلى'),
                if (!last)
                  _menuItem(
                      'down', Icons.arrow_downward_rounded, 'تحريك للأسفل'),
                if (published)
                  _menuItem(
                      item.isHidden ? 'show' : 'hide',
                      item.isHidden
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      item.isHidden ? 'إظهار للطلاب' : 'إخفاء عن الطلاب')
                else
                  _menuItem('delete', Icons.delete_outline_rounded, 'حذف',
                      color: const Color(0xFFE5484D)),
              ],
            ),
          ]),
        ),
      ),
    );
  }
}
