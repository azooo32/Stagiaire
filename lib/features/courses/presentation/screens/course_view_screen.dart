import 'dart:async';

import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/providers/app_provider.dart';
import '../../../../core/services/supabase_service.dart';
import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import '../course_pdf_opener.dart';
import '../widgets/course_explore_card.dart';
import '../widgets/course_palette.dart';
import '../widgets/course_practice_page.dart';
import '../widgets/course_price_sheet.dart';
import '../widgets/course_storage_image.dart';
import 'bundle_view_screen.dart';

/// A course as the student sees it: folders and lectures, read-only.
/// Without a subscription the tree can be browsed, free-preview lectures
/// open, the rest show a lock.
class CourseViewScreen extends StatefulWidget {
  final StudentCourse course;

  /// Shows this tree without asking Supabase (screenshots and tests).
  @visibleForTesting
  final CourseTree? initialTree;

  /// Shows these downloads as running (screenshots and tests).
  @visibleForTesting
  final Map<String, CourseDownload>? debugDownloads;

  const CourseViewScreen({
    super.key,
    required this.course,
    this.initialTree,
    this.debugDownloads,
  });

  @override
  State<CourseViewScreen> createState() => _CourseViewScreenState();
}

class _CourseViewScreenState extends State<CourseViewScreen> {
  final _repo = CoursesRepository();
  CourseTree _tree = const CourseTree(folders: [], items: []);

  /// List (cards) or grid (icons). Both open one folder at a time, with
  /// the path above. Remembered while the app runs.
  static bool _lastGridView = true;
  late bool _gridView = _lastGridView;

  /// The folders opened, top folder first (list and grid).
  final List<String> _path = [];

  /// Lectures already on the phone (item ids). Downloads themselves live in
  /// [CourseDownloads] (they go on after this page closes, in the
  /// background and with the app closed); the page only shows them. The
  /// last lecture tapped opens when its download ends, if he is still here.
  final Set<String> _onPhone = {};
  String? _openWhenDone;
  final List<StreamSubscription<String>> _subs = [];

  Map<String, CourseDownload> get _downloads => {
        ...CourseDownloads.instance.running,
        ...?widget.debugDownloads,
      };

  bool _loading = true;
  String? _error;
  late StudentCourse _sc = widget.course;
  bool _savingRating = false;
  bool _treeLoaded = false; // until then the header shows the card's numbers

  Course get _course => _sc.course;
  bool get _hasAccess => _sc.hasAccess;

  /// Subscribers rate; the course's own lecturer and the owner do not.
  bool get _canRate {
    if (!_hasAccess) return false;
    if (Provider.of<AppProvider>(context, listen: false).isOwner) return false;
    final uid = SupabaseService().client.auth.currentUser?.id;
    return uid != null && uid != _course.lecturerId;
  }

  Future<void> _rate(int stars) async {
    if (_savingRating || stars == _sc.myRating) return;
    final before = _sc;
    setState(() {
      _sc = _sc.withMyRating(stars);
      _savingRating = true;
    });
    try {
      await _repo.rateCourse(_course.id, stars);
      if (mounted) showCourseSnack(context, 'شكراً، تم حفظ تقييمك');
    } catch (e) {
      if (!mounted) return;
      setState(() => _sc = before);
      showCourseSnack(context, courseErrorText(e), error: true);
    } finally {
      if (mounted) setState(() => _savingRating = false);
    }
  }

  @override
  void initState() {
    super.initState();
    final dl = CourseDownloads.instance;
    dl.addListener(_onDownloadsChanged);
    _subs
      ..add(dl.completed.listen(_onDownloaded))
      ..add(dl.failed.listen(_onDownloadFailed));
    _load();
  }

  @override
  void dispose() {
    CourseDownloads.instance.removeListener(_onDownloadsChanged);
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  void _onDownloadsChanged() {
    if (mounted) setState(() {});
  }

  CourseItem? _itemById(String id) {
    for (final i in _tree.items) {
      if (i.id == id) return i;
    }
    return null;
  }

  Future<void> _onDownloaded(String itemId) async {
    final item = _itemById(itemId);
    if (item == null || !mounted) return;
    setState(() => _onPhone.add(itemId));
    // Opens only if it is still the lecture he wants and he is still here.
    if (_openWhenDone == itemId &&
        (ModalRoute.of(context)?.isCurrent ?? false)) {
      _openWhenDone = null;
      await CoursePdfOpener.openDownloaded(context,
          item: item, trailingBuilder: _practicePage(item));
    }
  }

  void _onDownloadFailed(String itemId) {
    if (_itemById(itemId) == null || !mounted) return;
    if (_openWhenDone == itemId) _openWhenDone = null;
    showCourseSnack(
        context, 'تعذّر تنزيل المحاضرة. تحقق من الاتصال وحاول مرة أخرى.',
        error: true);
  }

  Future<void> _load() async {
    try {
      final tree = widget.initialTree ?? await _repo.fetchTree(_course.id);
      if (!mounted) return;
      setState(() {
        _tree = tree.visibleToStudents();
        _treeLoaded = true;
        // A folder removed or hidden since: back to where it still exists.
        final ids = {for (final f in _tree.folders) f.id};
        final gone = _path.indexWhere((id) => !ids.contains(id));
        if (gone >= 0) _path.removeRange(gone, _path.length);
        _error = null;
      });
      unawaited(_checkOnPhone());
    } catch (e) {
      if (mounted) setState(() => _error = courseErrorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _checkOnPhone() async {
    final found = <String>{};
    try {
      // Lectures finished while the app was closed are renamed first.
      await CourseDownloads.instance.init();
      for (final item in _tree.items) {
        if (await CoursePdfOpener.isDownloaded(item)) found.add(item.id);
      }
    } catch (e) {
      // Only the download arrows depend on this; never break the page.
      debugPrint('[CourseView] could not check downloaded lectures: $e');
      return;
    }
    if (!mounted) return;
    setState(() => _onPhone
      ..clear()
      ..addAll(found));
  }

  Widget Function(BuildContext, double, double)? _practicePage(
          CourseItem item) =>
      CoursePractice.trailing(item, _hasAccess, _course.universities);

  /// On the phone: opens it. Not yet: downloads it (shown in its row, and
  /// in a notification outside the app), then opens it if he is still here.
  Future<void> _openItem(CourseItem item) async {
    if (!_hasAccess && !item.isFreePreview) {
      _showLocked();
      return;
    }
    if (CourseDownloads.instance.isRunning(item.id)) {
      showCourseSnack(context, 'جاري تنزيل المحاضرة، ستُفتح عند اكتماله');
      setState(() => _openWhenDone = item.id);
      return;
    }
    if (await CoursePdfOpener.isDownloaded(item)) {
      if (!mounted) return;
      setState(() => _onPhone.add(item.id));
      await CoursePdfOpener.openDownloaded(context,
          item: item, trailingBuilder: _practicePage(item));
      return;
    }
    if (!mounted) return;
    setState(() {
      _onPhone.remove(item.id);
      _openWhenDone = item.id;
    });
    final ok = await CourseDownloads.instance.start(item);
    if (!ok && mounted) {
      if (_openWhenDone == item.id) _openWhenDone = null;
      showCourseSnack(
          context, 'تعذّر بدء التنزيل. تحقق من الاتصال وحاول مرة أخرى.',
          error: true);
    }
  }

  Future<void> _editPrice() async {
    final provider = Provider.of<AppProvider>(context, listen: false);
    final saved = await showCoursePriceSheet(context,
        course: _course, dark: provider.isDarkTheme, isOwner: provider.isOwner);
    if (!saved || !mounted) return;
    final fresh = await _repo.fetchCourse(_course.id);
    if (fresh == null || !mounted) return;
    setState(() => _sc = StudentCourse(
          course: fresh,
          lecturerName: _sc.lecturerName,
          hasAccess: _sc.hasAccess,
          pdfCount: _sc.pdfCount,
          freeCount: _sc.freeCount,
          voiceMs: _sc.voiceMs,
          hasBank: _sc.hasBank,
          ratingAvg: _sc.ratingAvg,
          ratingCount: _sc.ratingCount,
          myRating: _sc.myRating,
        ));
    showCourseSnack(context, 'تم حفظ السعر والخصم');
  }

  /// The stop square in the circle.
  void _stopDownload(CourseItem item) {
    if (_openWhenDone == item.id) _openWhenDone = null;
    CourseDownloads.instance.stop(item);
  }

  /// "⬇ 3.2 / 8.5 MB" in the accent colour while a lecture downloads.
  Widget _downloadLine(CoursePalette pal, CourseDownload p, double size) {
    final c = pal.dark ? const Color(0xFFB9A9FF) : homeAccent(false);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.downloading_rounded, size: size + 3, color: c),
      const SizedBox(width: 4),
      Text(p.label,
          textDirection: TextDirection.ltr,
          style: pal.style(size, weight: FontWeight.w700, color: c)),
    ]);
  }

  /// The circle with the stop square; a 44 touch area.
  Widget _stopCircle(CoursePalette pal, CourseItem item, CourseDownload p,
      {double size = 32}) {
    return Tooltip(
      message: 'إيقاف التنزيل',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _stopDownload(item),
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: CourseDownloadCircle(
              progress: p,
              size: size,
              color: homeAccent(pal.dark),
              showStop: true,
            ),
          ),
        ),
      ),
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
            icon: const FaIcon(FontAwesomeIcons.telegram,
                size: 16, color: Colors.white),
            label: const Text('تفعيل الاشتراك',
                style: TextStyle(
                    fontFamily: 'Cairo',
                    fontWeight: FontWeight.bold,
                    color: Colors.white)),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF229ED9),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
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
    // Inside a folder, the back button first goes up one level.
    return PopScope(
      canPop: _path.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _path.removeLast());
      },
      child: Scaffold(
        backgroundColor: pal.bg,
        appBar: pal.appBar(_course.title, actions: [
          // Owner and admins: price and discount of this course.
          if (Provider.of<AppProvider>(context, listen: false).isAdminOrOwner)
            IconButton(
              tooltip: 'السعر والخصم',
              icon: const Icon(Icons.sell_outlined),
              onPressed: _editPrice,
            ),
        ]),
        body: RefreshIndicator(
          onRefresh: _load,
          child: LayoutBuilder(
            builder: (_, box) => ListView(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 40),
              children: [
                // A subscriber already knows the course: a slim bar. Others
                // get the full card with the subscribe button.
                _hasAccess ? _courseBar(pal) : _header(pal),
                const SizedBox(height: 16),
                _lecturesBar(pal),
                const SizedBox(height: 10),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(40),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(_error!,
                        textAlign: TextAlign.center,
                        style: pal.style(13.5, color: pal.muted)),
                  )
                else if (_tree.items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(40),
                    child: Text('لا توجد محاضرات بعد',
                        textAlign: TextAlign.center,
                        style: pal.style(14, color: pal.muted)),
                  )
                else if (_gridView)
                  _grid(pal, box.maxWidth - 28)
                else
                  // Folder and lecture names are English: the list reads
                  // left to right (icon on the left, then the name).
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: _listView(pal),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── Subscriber view: slim bar, list or grid of lectures ─────────────────

  /// The course in one low, soft line: cover with the lecturer's photo on
  /// its corner, the lecturer, the numbers, and the stars (tap to rate).
  Widget _courseBar(CoursePalette pal) {
    final accent = homeAccent(pal.dark);
    final voiceMs = _treeLoaded
        ? _tree.items.fold<int>(0, (sum, i) => sum + i.voiceMs)
        : _sc.voiceMs;
    final pdfs = _treeLoaded ? _tree.items.length : _sc.pdfCount;
    // LRI … PDI keeps "6 PDF" and "1 h 57 min" in order inside Arabic text.
    String ltr(String v) => '\u2066$v\u2069';
    final facts = [
      ltr('$pdfs PDF'),
      if (voiceMs > 0) ltr(formatVoiceDuration(voiceMs)),
      _course.stagesLabel,
    ].join('  ·  ');
    final avg = _sc.ratingAvg;
    final rated = avg != null && _sc.ratingCount > 0;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border:
            Border.all(color: accent.withValues(alpha: pal.dark ? 0.35 : 0.14)),
        gradient: LinearGradient(
          begin: AlignmentDirectional.centerStart
              .resolve(Directionality.of(context)),
          end: AlignmentDirectional.centerEnd
              .resolve(Directionality.of(context)),
          colors: [
            accent.withValues(alpha: pal.dark ? 0.22 : 0.10),
            pal.card,
          ],
        ),
      ),
      child: Row(children: [
        SizedBox(
          width: 60,
          height: 52,
          child: Stack(clipBehavior: Clip.none, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 52,
                height: 52,
                child: CourseStorageImage(
                  path: _course.coverPath,
                  placeholder: CoverPlaceholder(seed: _course.id, iconSize: 50),
                ),
              ),
            ),
            PositionedDirectional(
              end: 0,
              bottom: -4,
              child: LecturerAvatar(
                photoPath: _course.lecturerPhotoPath,
                name: _sc.lecturerName,
                size: 26,
                ringWidth: 2,
                ringColor: pal.card,
                dark: pal.dark,
              ),
            ),
          ]),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_sc.lecturerName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: pal.style(14, weight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(facts,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      pal.style(12, weight: FontWeight.w500, color: pal.muted)),
            ],
          ),
        ),
        const SizedBox(width: 8),
        // Stars: shows the average; a subscriber taps to give his own.
        Material(
          color: pal.card,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: _canRate ? () => _showRateSheet(pal) : null,
            child: Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: pal.border),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(
                  (_sc.myRating ?? 0) > 0 || rated
                      ? Icons.star_rounded
                      : Icons.star_outline_rounded,
                  size: 18,
                  color: const Color(0xFFF5A623),
                ),
                const SizedBox(width: 4),
                Text(
                  rated ? avg.toStringAsFixed(1) : 'قيّم',
                  style: pal.style(13, weight: FontWeight.w700),
                ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  /// Five big stars in a sheet; one tap saves.
  Future<void> _showRateSheet(CoursePalette pal) async {
    final stars = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text((_sc.myRating ?? 0) > 0 ? 'تقييمك للكورس' : 'قيّم الكورس',
                style: pal.style(17, weight: FontWeight.w800)),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              textDirection: TextDirection.ltr,
              children: [
                for (var i = 1; i <= 5; i++)
                  IconButton(
                    iconSize: 40,
                    tooltip: '$i',
                    onPressed: () => Navigator.pop(ctx, i),
                    icon: Icon(
                      i <= (_sc.myRating ?? 0)
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color: const Color(0xFFF5A623),
                    ),
                  ),
              ],
            ),
          ]),
        ),
      ),
    );
    if (stars != null && mounted) await _rate(stars);
  }

  /// Above the lectures: the title and the list / grid switch; inside a
  /// folder, the folder path on its own line under them.
  Widget _lecturesBar(CoursePalette pal) {
    final accent = homeAccent(pal.dark);
    Widget viewButton(IconData icon, bool grid, String tip) {
      final on = _gridView == grid;
      return Tooltip(
        message: tip,
        child: Material(
          color: on ? accent : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() {
              _gridView = grid;
              _lastGridView = grid;
            }),
            child: SizedBox(
              width: 40,
              height: 36,
              child: Icon(icon, size: 20, color: on ? Colors.white : pal.muted),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(
            child: Text('المحاضرات',
                style: pal.style(15, weight: FontWeight.w800)),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: pal.card,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: pal.border),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              viewButton(Icons.grid_view_rounded, true, 'شبكة'),
              viewButton(Icons.view_list_rounded, false, 'قائمة'),
            ]),
          ),
        ]),
        if (_path.isNotEmpty) ...[
          const SizedBox(height: 8),
          _breadcrumb(pal),
        ],
      ],
    );
  }

  /// "⌂ › Week 1 › Part 1.1", read left to right (folder names are
  /// English); a long path wraps onto more lines instead of hiding.
  /// Each step opens that folder; ⌂ goes back to all lectures.
  Widget _breadcrumb(CoursePalette pal) {
    final byId = {for (final f in _tree.folders) f.id: f};
    final accent = pal.dark ? const Color(0xFFB9A9FF) : homeAccent(false);
    final last = _path.length; // index of the open folder in the steps

    Widget step(int i) {
      final current = i == last;
      final onTap = current
          ? null
          : () => setState(() => _path.removeRange(i, _path.length));
      final Widget label;
      if (i == 0) {
        label = Icon(Icons.home_rounded, size: 20, color: accent);
      } else {
        final title = byId[_path[i - 1]]?.title ?? '';
        label = Text(
          title,
          textDirection: textDirectionOf(title),
          style: pal.style(current ? 14 : 13,
              weight: current ? FontWeight.w700 : FontWeight.w600,
              color: current ? pal.text : accent),
        );
      }
      final Widget button = InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36, minWidth: 36),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Center(widthFactor: 1, child: label),
          ),
        ),
      );
      return i == 0 ? Tooltip(message: 'كل المحاضرات', child: button) : button;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: pal.border),
      ),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (var i = 0; i <= last; i++) ...[
              if (i > 0)
                Icon(Icons.chevron_right_rounded, size: 18, color: pal.muted),
              step(i),
            ],
          ],
        ),
      ),
    );
  }

  /// Folders then lectures of the open folder, like a phone's file
  /// manager: the icon with its name under it, no box. 3 per row on a
  /// phone, more on a tablet (about 130dp each). Reads left to right.
  Widget _grid(CoursePalette pal, double width) {
    final parent = _path.isEmpty ? null : _path.last;
    final folders = _tree.childFolders(parent);
    final items = _tree.childItems(parent);
    if (folders.isEmpty && items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(40),
        child: Text('هذا الفولدر فارغ',
            textAlign: TextAlign.center,
            style: pal.style(14, color: pal.muted)),
      );
    }
    final cols = width < 600 ? 3 : (width / 130).floor().clamp(4, 9);
    // Icon + two lines of name + one small line, at the user's text size.
    final scale = MediaQuery.textScalerOf(context);
    final extent = _tileIcon +
        4 +
        scale.scale(13) * 1.25 * 2 +
        2 +
        scale.scale(11) * 1.6 +
        12;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: GridView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols,
          mainAxisExtent: extent,
          mainAxisSpacing: 8,
          crossAxisSpacing: 4,
        ),
        children: [
          for (final f in folders) _folderTile(pal, f),
          for (final i in items) _itemTile(pal, i),
        ],
      ),
    );
  }

  static const double _tileIcon = 56;

  /// One grid entry: the icon, its name right under it, a small detail.
  Widget _tile(
    CoursePalette pal, {
    required Widget icon,
    required String title,
    required String sub,
    required VoidCallback onTap,
    IconData? subIcon,
    Widget? subOverride,
    bool mcq = false,
    List<Widget> badges = const [],
    bool dim = false,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: _tileIcon,
              child: Opacity(opacity: dim ? 0.5 : 1, child: icon),
            ),
            const SizedBox(height: 4),
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              textDirection: textDirectionOf(title),
              style: pal
                  .style(13,
                      weight: FontWeight.w600,
                      color: dim ? pal.muted : pal.text)
                  .copyWith(height: 1.25),
            ),
            const SizedBox(height: 2),
            // Detail line: minutes, "| MCQ", and "Free" (not on the icon).
            FittedBox(
              fit: BoxFit.scaleDown,
              child: subOverride ??
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    if (subIcon != null) ...[
                      Icon(subIcon, size: 13, color: pal.muted),
                      const SizedBox(width: 3),
                    ],
                    Text(sub,
                        maxLines: 1,
                        textDirection: TextDirection.ltr,
                        style: pal.style(11,
                            weight: FontWeight.w500, color: pal.muted)),
                    if (mcq)
                      ..._mcqMark(
                          pal,
                          pal.style(11,
                              weight: FontWeight.w500, color: pal.muted)),
                    for (final b in badges) ...[const SizedBox(width: 4), b],
                  ]),
            ),
          ],
        ),
      ),
    );
  }

  Widget _folderTile(CoursePalette pal, CourseFolder f) {
    final n = _tree.itemCountUnder(f.id); // this folder and those inside
    return _tile(
      pal,
      icon: Icon(Icons.folder_rounded, size: _tileIcon, color: pal.folder),
      title: f.title,
      sub: n == 1 ? '1 PDF' : '$n PDF',
      onTap: () => setState(() => _path.add(f.id)),
    );
  }

  Widget _itemTile(CoursePalette pal, CourseItem item) {
    final open = _hasAccess || item.isFreePreview;
    final dl = _downloads[item.id];
    final pdfIcon = Icon(
      open ? Icons.picture_as_pdf_rounded : Icons.lock_outline_rounded,
      size: _tileIcon - 6,
      color: open ? const Color(0xFFE5484D) : pal.muted,
    );
    return _tile(
      pal,
      dim: !open,
      // Downloading: the circle (tap = stop) over a faded PDF icon. Not on
      // the phone yet: a small arrow on the icon's corner.
      icon: dl != null
          ? Stack(alignment: Alignment.center, children: [
              Opacity(opacity: 0.12, child: pdfIcon),
              _stopCircle(pal, item, dl, size: 40),
            ])
          : Stack(clipBehavior: Clip.none, children: [
              pdfIcon,
              if (open && !_onPhone.contains(item.id))
                PositionedDirectional(
                  end: -4,
                  bottom: 0,
                  child: Container(
                    decoration:
                        BoxDecoration(color: pal.bg, shape: BoxShape.circle),
                    child: Icon(Icons.arrow_circle_down_rounded,
                        size: 18, color: pal.muted),
                  ),
                ),
            ]),
      title: item.title,
      sub: _minutes(item, short: true),
      subIcon: Icons.headphones_outlined,
      subOverride: dl == null ? null : _downloadLine(pal, dl, 11),
      mcq: item.links.isNotEmpty,
      onTap: () => _openItem(item),
      badges: [
        if (item.isFreePreview && !_hasAccess)
          pal.badge('Free', const Color(0xFF22A66A)),
      ],
    );
  }

  Widget _header(CoursePalette pal) {
    const avatar = 64.0;
    final voiceMs = _treeLoaded
        ? _tree.items.fold<int>(0, (sum, i) => sum + i.voiceMs)
        : _sc.voiceMs;
    final pdfs = _treeLoaded ? _tree.items.length : _sc.pdfCount;
    return Container(
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: pal.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Cover with the lecturer's photo hanging over its bottom edge.
          LayoutBuilder(builder: (_, box) {
            final h = (box.maxWidth * 7 / 16).clamp(120.0, 230.0);
            return Stack(clipBehavior: Clip.none, children: [
              SizedBox(
                height: h,
                width: double.infinity,
                child: Stack(fit: StackFit.expand, children: [
                  CourseStorageImage(
                    path: _course.coverPath,
                    placeholder:
                        CoverPlaceholder(seed: _course.id, iconSize: 150),
                  ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0x4D000000)],
                      ),
                    ),
                  ),
                ]),
              ),
              PositionedDirectional(
                start: 16,
                bottom: -avatar / 2,
                child: LecturerAvatar(
                  dark: pal.dark,
                  photoPath: _course.lecturerPhotoPath,
                  name: _sc.lecturerName,
                  size: avatar,
                  ringColor: pal.card,
                  ringWidth: 3,
                ),
              ),
            ]);
          }),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: avatar + 10),
                  child: Row(children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_sc.lecturerName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: pal.style(14.5, weight: FontWeight.w800)),
                          Text(_course.stagesLabel,
                              style: pal.style(12,
                                  weight: FontWeight.w600, color: pal.muted)),
                        ],
                      ),
                    ),
                    _hasAccess
                        ? pal.badge('مشترك', const Color(0xFF22A66A))
                        : pal.badge('مقفل', const Color(0xFF94A3B8)),
                  ]),
                ),
                const SizedBox(height: 14),
                // English reads from the left, Arabic from the right.
                SizedBox(
                  width: double.infinity,
                  child: Text(
                    _course.title,
                    textDirection: textDirectionOf(_course.title),
                    textAlign: TextAlign.start,
                    style: pal
                        .style(18, weight: FontWeight.w900)
                        .copyWith(height: 1.35),
                  ),
                ),
                if (_course.description.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  SizedBox(
                    width: double.infinity,
                    child: Text(_course.description,
                        textDirection: textDirectionOf(_course.description),
                        textAlign: TextAlign.start,
                        style: pal
                            .style(13.5,
                                weight: FontWeight.w500, color: pal.muted)
                            .copyWith(height: 1.6)),
                  ),
                ],
                const SizedBox(height: 14),
                _statsStrip(pal, voiceMs: voiceMs, pdfs: pdfs),
                if (_canRate) ...[
                  const SizedBox(height: 12),
                  _rateRow(pal),
                ],
                if (!_hasAccess) ...[
                  const SizedBox(height: 14),
                  Text(
                    _tree.items.any((i) => i.isFreePreview)
                        ? 'يمكنك فتح المحاضرات المجانية. باقي المحاضرات تُفتح بعد الاشتراك.'
                        : 'تُفتح المحاضرات بعد الاشتراك بالكورس.',
                    style: pal.style(12.5, weight: FontWeight.w600),
                  ),
                  if (_course.offerActive) ...[
                    const SizedBox(height: 10),
                    _offerLine(pal),
                  ],
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: CoursePalette.primary,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(13)),
                      ),
                      onPressed: _showLocked,
                      icon: const Icon(Icons.lock_open_rounded, size: 19),
                      label: Text(
                        (_course.price ?? 0) > 0
                            ? 'تفعيل الاشتراك · ${formatCoursePrice(_course.price!)}'
                            : 'تفعيل الاشتراك',
                        style: const TextStyle(
                            fontFamily: 'Cairo', fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                  // Also sold inside a bundle: link to it.
                  for (final b
                      in CoursesRepository.bundlesWith(_course.id)) ...[
                    const SizedBox(height: 8),
                    _bundleHint(pal, b),
                  ],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// "متوفر أيضاً ضمن حزمة بسعر 50,000 د.ع" over the bundle's name, ›.
  Widget _bundleHint(CoursePalette pal, CourseBundle b) {
    final accent = pal.dark ? const Color(0xFFB9A9FF) : homeAccent(false);
    return Material(
      color: homeAccent(pal.dark).withValues(alpha: pal.dark ? 0.18 : 0.08),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => BundleViewScreen(
              bundle: b, courses: CoursesRepository.coursesOf(b)),
        )),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(children: [
            Icon(Icons.inventory_2_rounded, size: 22, color: accent),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'متوفر أيضاً ضمن حزمة بسعر ${formatCoursePrice(b.price)}',
                    style:
                        pal.style(12, weight: FontWeight.w600, color: accent),
                  ),
                  const SizedBox(height: 2),
                  SizedBox(
                    width: double.infinity,
                    child: Text(
                      b.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textDirection: textDirectionOf(b.title),
                      textAlign: TextAlign.start,
                      style:
                          pal.style(14, weight: FontWeight.w700, color: accent),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_left_rounded, color: accent),
          ]),
        ),
      ),
    );
  }

  /// "خصم 20%  ·  25,000 د.ع (مشطوب)  ·  ينتهي الخصم بعد 3 أيام"
  Widget _offerLine(CoursePalette pal) {
    const red = Color(0xFFE5484D);
    final end = _course.offerEndsAt;
    return Wrap(
      spacing: 10,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: red.withValues(alpha: pal.dark ? 0.22 : 0.10),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text('خصم ${_course.offerPercent}%',
              style: pal.style(12, weight: FontWeight.w700, color: red)),
        ),
        Text(formatCoursePrice(_course.listPrice!),
            style: pal
                .style(14, weight: FontWeight.w500, color: pal.muted)
                .copyWith(decoration: TextDecoration.lineThrough)),
        if (end != null)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.schedule_rounded, size: 16, color: pal.muted),
            const SizedBox(width: 4),
            Text(offerEndsText(end),
                style:
                    pal.style(12, weight: FontWeight.w600, color: pal.muted)),
          ]),
      ],
    );
  }

  /// Hours / PDFs / stars in three boxes.
  Widget _statsStrip(CoursePalette pal,
      {required int voiceMs, required int pdfs}) {
    Widget box(IconData icon, Color color, Widget value, String label) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          decoration: BoxDecoration(
            color: pal.cardAlt,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(children: [
            Icon(icon, size: 20, color: color),
            const SizedBox(height: 4),
            value,
            Text(label,
                style:
                    pal.style(11, weight: FontWeight.w600, color: pal.muted)),
          ]),
        ),
      );
    }

    Text num(String t) => Text(t,
        textDirection: TextDirection.ltr,
        style: pal.style(13.5, weight: FontWeight.w900));

    final avg = _sc.ratingAvg;
    final rated = avg != null && _sc.ratingCount > 0;
    return Row(children: [
      box(Icons.headphones_rounded, CoursePalette.primary,
          num(voiceMs > 0 ? formatVoiceDuration(voiceMs) : '—'), 'شرح صوتي'),
      const SizedBox(width: 8),
      box(Icons.picture_as_pdf_rounded, const Color(0xFFE5484D), num('$pdfs'),
          'ملف PDF'),
      const SizedBox(width: 8),
      box(
        Icons.star_rounded,
        const Color(0xFFF5A623),
        rated ? num(avg.toStringAsFixed(1)) : num('—'),
        rated ? 'التقييم' : 'بلا تقييم',
      ),
    ]);
  }

  /// "قيّم الكورس": five stars, saved on tap.
  Widget _rateRow(CoursePalette pal) {
    final mine = _sc.myRating ?? 0;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border:
            Border.all(color: const Color(0xFFF5A623).withValues(alpha: 0.45)),
        color: const Color(0xFFF5A623).withValues(alpha: 0.07),
      ),
      child: Row(children: [
        Expanded(
          child: Text(mine == 0 ? 'قيّم الكورس' : 'تقييمك',
              style: pal.style(13.5, weight: FontWeight.w800)),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          textDirection: TextDirection.ltr,
          children: [
            for (var i = 1; i <= 5; i++)
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                tooltip: '$i',
                onPressed: _savingRating ? null : () => _rate(i),
                icon: AnimatedScale(
                  scale: i <= mine ? 1.12 : 1,
                  duration: const Duration(milliseconds: 160),
                  child: Icon(
                    i <= mine ? Icons.star_rounded : Icons.star_outline_rounded,
                    size: 28,
                    color: const Color(0xFFF5A623),
                  ),
                ),
              ),
          ],
        ),
      ]),
    );
  }

  // ── List view: one folder at a time, cards like the bank topics ────────
  // Same navigation as the grid: a folder opens as its own level (path line
  // above, back goes up one level), so nothing is nested on screen. A PDF
  // opens straight away (no arrow), with "Q" when it has a question bank
  // and its recording minutes under the name.

  bool get _wide => MediaQuery.sizeOf(context).width > 600;

  /// The folders, then the lectures, of the open folder.
  List<Widget> _listView(CoursePalette pal) {
    final parent = _path.isEmpty ? null : _path.last;
    final out = [
      for (final f in _tree.childFolders(parent)) _folderEntry(pal, f),
      for (final i in _tree.childItems(parent)) _itemEntry(pal, i),
    ];
    if (out.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.all(40),
          child: Text('هذا الفولدر فارغ',
              textAlign: TextAlign.center,
              style: pal.style(14, color: pal.muted)),
        ),
      ];
    }
    return out;
  }

  /// Recording time of every lecture in [folderId] and the folders in it.
  int _voiceUnder(String folderId) {
    final ids = <String>{folderId};
    var grew = true;
    while (grew) {
      grew = false;
      for (final f in _tree.folders) {
        if (f.parentId != null && ids.contains(f.parentId) && ids.add(f.id)) {
          grew = true;
        }
      }
    }
    return _tree.items
        .where((i) => i.folderId != null && ids.contains(i.folderId))
        .fold<int>(0, (sum, i) => sum + i.voiceMs);
  }

  /// One white card, like a topic card of the bank: round icon, name,
  /// small grey line, extras at the end.
  Widget _entry(
    CoursePalette pal, {
    required IconData icon,
    required Color iconColor,
    required String title,
    required Widget sub,
    required VoidCallback onTap,
    List<Widget> trailing = const [],
    bool dim = false,
  }) {
    final wide = _wide;
    final radius = BorderRadius.circular(20);
    final lead = wide ? 54.0 : 44.0;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: pal.dark
                ? Colors.black.withValues(alpha: 0.2)
                : const Color(0xFF4F46E5).withValues(alpha: 0.06),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: pal.card,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
              color: pal.dark ? pal.border : pal.border.withValues(alpha: 0.7)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
                horizontal: wide ? 20 : 16, vertical: wide ? 16 : 12),
            child: Row(children: [
              Container(
                width: lead,
                height: lead,
                decoration: BoxDecoration(
                  color: pal.dark ? pal.cardAlt : const Color(0xFFF5F3FF),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon,
                    size: lead * 0.5, color: dim ? pal.muted : iconColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textDirection: textDirectionOf(title),
                      style: pal.style(wide ? 16 : 13.5,
                          weight: FontWeight.w700,
                          color: dim ? pal.muted : pal.text),
                    ),
                    const SizedBox(height: 4),
                    sub,
                  ],
                ),
              ),
              for (final t in trailing) ...[const SizedBox(width: 8), t],
            ]),
          ),
        ),
      ),
    );
  }

  /// Small grey line under a name: an optional icon and LTR text.
  Widget _subLine(CoursePalette pal, String text,
      {IconData? icon, bool mcq = false}) {
    final size = _wide ? 13.0 : 11.0;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (icon != null) ...[
        Icon(icon, size: size + 3, color: pal.muted),
        const SizedBox(width: 4),
      ],
      Text(text,
          textDirection: TextDirection.ltr,
          style: pal.style(size, weight: FontWeight.w700, color: pal.muted)),
      if (mcq)
        ..._mcqMark(
            pal, pal.style(size, weight: FontWeight.w700, color: pal.muted)),
    ]);
  }

  /// " | MCQ" after the minutes, in the same style as the minutes: this
  /// lecture has questions in a bank.
  List<Widget> _mcqMark(CoursePalette pal, TextStyle style) => [
        Container(
          width: 1,
          height: (style.fontSize ?? 11) + 3,
          margin: const EdgeInsets.symmetric(horizontal: 8),
          color: pal.muted.withValues(alpha: 0.5),
        ),
        Text('MCQ', textDirection: TextDirection.ltr, style: style),
      ];

  /// Recording minutes of a lecture, or "--" when it has none.
  static String _minutes(CourseItem item,
          {bool short = false}) =>
      item.voiceMs <= 0
          ? '--'
          : (short
              ? formatVoiceShort(item.voiceMs)
              : formatVoiceDuration(item.voiceMs));

  Widget _folderEntry(CoursePalette pal, CourseFolder f) {
    final n = _tree.itemCountUnder(f.id);
    final voice = _voiceUnder(f.id);
    return _entry(
      pal,
      icon: Icons.folder_rounded,
      iconColor: pal.folder,
      title: f.title,
      sub: _subLine(
          pal,
          [
            n == 1 ? '1 PDF' : '$n PDF',
            if (voice > 0) formatVoiceDuration(voice),
          ].join('  ·  ')),
      // Opens as the next level, like a folder on the phone.
      trailing: [
        Icon(Icons.chevron_right_rounded,
            color: const Color(0xFF94A3B8), size: _wide ? 26 : 22),
      ],
      onTap: () => setState(() => _path.add(f.id)),
    );
  }

  Widget _itemEntry(CoursePalette pal, CourseItem item) {
    final open = _hasAccess || item.isFreePreview;
    final dl = _downloads[item.id];
    return _entry(
      pal,
      dim: !open,
      icon: Icons.picture_as_pdf_rounded,
      iconColor: const Color(0xFFE5484D),
      title: item.title,
      // While downloading, the MB take the place of the minutes.
      sub: dl != null
          ? _downloadLine(pal, dl, _wide ? 13 : 11)
          : _subLine(pal, _minutes(item),
              icon: Icons.headphones_outlined, mcq: item.links.isNotEmpty),
      trailing: [
        if (item.isFreePreview && !_hasAccess)
          pal.badge('Free', const Color(0xFF22A66A)),
        if (!open) Icon(Icons.lock_outline_rounded, size: 20, color: pal.muted),
        if (dl != null)
          _stopCircle(pal, item, dl)
        else if (open && !_onPhone.contains(item.id))
          // Not on the phone yet: tapping the row downloads it.
          Icon(Icons.download_for_offline_outlined, size: 24, color: pal.muted),
      ],
      onTap: () => _openItem(item),
    );
  }
}
