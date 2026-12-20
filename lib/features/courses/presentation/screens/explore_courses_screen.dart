import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/constants/universities.dart'
    show kSpecialties, kStages, kUniversities;
import '../../../../core/providers/app_provider.dart';
import '../../../../core/widgets/app_tab_header.dart';
import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import '../widgets/course_bundle_card.dart';
import '../widgets/course_explore_card.dart';
import '../widgets/course_palette.dart';
import 'bundle_view_screen.dart';
import 'course_view_screen.dart';

enum _Sort { newest, topRated, longest, mostPdfs, az }

extension on _Sort {
  String get label => switch (this) {
        _Sort.newest => 'الأحدث',
        _Sort.topRated => 'الأعلى تقييماً',
        _Sort.longest => 'الأطول شرحاً',
        _Sort.mostPdfs => 'الأكثر ملفات',
        _Sort.az => 'أبجدياً',
      };

  IconData get icon => switch (this) {
        _Sort.newest => Icons.schedule_rounded,
        _Sort.topRated => Icons.star_rounded,
        _Sort.longest => Icons.headphones_rounded,
        _Sort.mostPdfs => Icons.picture_as_pdf_rounded,
        _Sort.az => Icons.sort_by_alpha_rounded,
      };
}

enum _Access { all, mine, notMine }

/// Specialty, stage and university the list is limited to. Null = all.
/// By default: medicine, and the stage and university of the profile.
class _Scope {
  final String? specialty;
  final String? stage;
  final String? university;
  const _Scope({this.specialty, this.stage, this.university});

  static const all = _Scope();

  @override
  bool operator ==(Object other) =>
      other is _Scope &&
      other.specialty == specialty &&
      other.stage == stage &&
      other.university == university;

  @override
  int get hashCode => Object.hash(specialty, stage, university);
}

/// Every filter of the page in one value, so the filter sheet can edit a
/// copy and the page applies it only on "عرض".
class _Filters {
  final _Scope scope;
  final _Sort sort;
  final _Access access;
  final bool free;
  final bool bank;
  final bool voice;
  final Set<String> lecturers; // lecturer ids

  const _Filters({
    this.scope = _Scope.all,
    this.sort = _Sort.newest,
    this.access = _Access.all,
    this.free = false,
    this.bank = false,
    this.voice = false,
    this.lecturers = const {},
  });

  _Filters copyWith({
    _Scope? scope,
    _Sort? sort,
    _Access? access,
    bool? free,
    bool? bank,
    bool? voice,
    Set<String>? lecturers,
  }) =>
      _Filters(
        scope: scope ?? this.scope,
        sort: sort ?? this.sort,
        access: access ?? this.access,
        free: free ?? this.free,
        bank: bank ?? this.bank,
        voice: voice ?? this.voice,
        lecturers: lecturers ?? this.lecturers,
      );

  /// Shown as a number on the filter button. The scope has its own chips.
  int get activeCount =>
      (sort != _Sort.newest ? 1 : 0) +
      (access != _Access.all ? 1 : 0) +
      (free ? 1 : 0) +
      (bank ? 1 : 0) +
      (voice ? 1 : 0) +
      (lecturers.isNotEmpty ? 1 : 0);

  bool get narrows => activeCount - (sort != _Sort.newest ? 1 : 0) > 0;
}

class _Lecturer {
  final String id;
  final String name;
  final String? photoPath;
  final int courses;
  const _Lecturer(this.id, this.name, this.photoPath, this.courses);
}

/// The "استكشف" tab: every theory course the student may see, with search,
/// quick filters, a filter sheet, sorting and the lecturers row.
class ExploreCoursesScreen extends StatefulWidget {
  /// The bottom-bar index of this tab: the list loads the first time the
  /// tab is opened, not when the app starts.
  final int tabIndex;

  /// Shows these courses without asking Supabase (screenshots and tests).
  @visibleForTesting
  final List<StudentCourse>? initialCourses;
  @visibleForTesting
  final List<CourseBundle>? initialBundles;

  const ExploreCoursesScreen({
    super.key,
    required this.tabIndex,
    this.initialCourses,
    this.initialBundles,
  });

  @override
  State<ExploreCoursesScreen> createState() => _ExploreCoursesScreenState();
}

class _ExploreCoursesScreenState extends State<ExploreCoursesScreen> {
  final _repo = CoursesRepository();
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();

  List<StudentCourse> _all = const [];
  List<CourseBundle> _bundles = const [];
  bool _started = false;
  bool _loading = true;
  String? _error;
  String _query = '';
  _Filters _f = const _Filters();

  /// The default scope, from the profile; null until first built.
  _Scope? _home;
  AppProvider? _provider;

  /// Reads the profile's stage and university. While the user has not
  /// changed the scope, it follows the profile (it may load after us).
  void _syncHome(AppProvider p) {
    _provider = p;
    String? read(String key) {
      final v = (p.userDetails?[key] ?? p.currentUser?.userMetadata?[key])
          ?.toString()
          .trim();
      return (v == null || v.isEmpty) ? null : v;
    }

    final home = _Scope(
      specialty: kSpecialties.first,
      stage: read('stage'),
      university: read('university'),
    );
    if (home == _home) return;
    final followsHome = _home == null || _f.scope == _home;
    _home = home;
    if (followsHome) _f = _f.copyWith(scope: home);
  }

  _Scope get _homeScope => _home ?? _Scope(specialty: kSpecialties.first);

  bool _sameStage(String a, String b) =>
      a.trim() == b.trim() || (_provider?.matchesStage(a, b) ?? false);

  bool _sameUniversity(String a, String b) =>
      a.trim() == b.trim() || (_provider?.matchesUniversity(a, b) ?? false);

  bool _inScope(StudentCourse sc, _Scope scope) {
    final c = sc.course;
    if (scope.specialty != null && c.specialty != scope.specialty) return false;
    if (scope.stage != null &&
        !c.stages.any((s) => _sameStage(s, scope.stage!))) {
      return false;
    }
    if (scope.university != null &&
        !c.universities.any((u) => _sameUniversity(u, scope.university!))) {
      return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    final given = widget.initialCourses;
    if (given != null) {
      _all = given;
      _bundles = widget.initialBundles ?? const [];
      _started = true;
      _loading = false;
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      // Bundles never fail the page: without them the courses still show.
      final got = await Future.wait<Object>([
        _repo.fetchStudentCourses(),
        _repo.fetchBundles(),
      ]);
      if (!mounted) return;
      setState(() {
        _all = got[0] as List<StudentCourse>;
        _bundles = got[1] as List<CourseBundle>;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = courseErrorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // ── Search and filters ──────────────────────────────────────────────────

  static final RegExp _marks = RegExp('[ً-ْـ]');

  /// Lower case, no Arabic vowel marks, one form of alef / taa / yaa, so
  /// "محاضرة" finds "محاضره" and "أمراض" finds "امراض".
  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(_marks, '')
      .replaceAll(RegExp('[أإآ]'), 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .trim();

  bool _matchesQuery(StudentCourse sc, List<String> words) {
    if (words.isEmpty) return true;
    final hay =
        _norm('${sc.course.title} ${sc.lecturerName} ${sc.course.description}');
    return words.every(hay.contains);
  }

  List<StudentCourse> _apply(_Filters f) {
    final words =
        _norm(_query).split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final out = _all.where((sc) {
      if (!_inScope(sc, f.scope)) return false;
      if (!_matchesQuery(sc, words)) return false;
      if (f.access == _Access.mine && !sc.hasAccess) return false;
      if (f.access == _Access.notMine && sc.hasAccess) return false;
      if (f.free && sc.freeCount == 0) return false;
      if (f.bank && !sc.hasBank) return false;
      if (f.voice && sc.voiceMs == 0) return false;
      if (f.lecturers.isNotEmpty &&
          !f.lecturers.contains(sc.course.lecturerId)) {
        return false;
      }
      return true;
    }).toList();

    int newest(StudentCourse a, StudentCourse b) {
      final pa = a.course.publishedAt, pb = b.course.publishedAt;
      if (pa == null && pb == null) return 0;
      if (pa == null) return 1;
      if (pb == null) return -1;
      return pb.compareTo(pa);
    }

    // Courses of the student's own stage and university come first, also
    // when he searches all stages and universities.
    final home = _homeScope;
    int ownFirst(StudentCourse a, StudentCourse b) {
      final ia = _inScope(a, home) ? 0 : 1, ib = _inScope(b, home) ? 0 : 1;
      return ia - ib;
    }

    switch (f.sort) {
      case _Sort.newest:
        out.sort(newest);
      case _Sort.topRated:
        out.sort((a, b) {
          final r = (b.ratingAvg ?? 0).compareTo(a.ratingAvg ?? 0);
          return r != 0 ? r : b.ratingCount.compareTo(a.ratingCount);
        });
      case _Sort.longest:
        out.sort((a, b) => b.voiceMs.compareTo(a.voiceMs));
      case _Sort.mostPdfs:
        out.sort((a, b) => b.pdfCount.compareTo(a.pdfCount));
      case _Sort.az:
        out.sort((a, b) => a.course.title
            .toLowerCase()
            .compareTo(b.course.title.toLowerCase()));
    }
    // Stable: keeps the order above inside each group.
    final indexed = [for (var i = 0; i < out.length; i++) (i, out[i])]
      ..sort((a, b) {
        final r = ownFirst(a.$2, b.$2);
        return r != 0 ? r : a.$1 - b.$1;
      });
    return [for (final e in indexed) e.$2];
  }

  List<_Lecturer> get _lecturers {
    final byId = <String, _Lecturer>{};
    for (final sc in _all) {
      final id = sc.course.lecturerId;
      final old = byId[id];
      byId[id] = _Lecturer(
        id,
        sc.lecturerName,
        old?.photoPath ?? sc.course.lecturerPhotoPath,
        (old?.courses ?? 0) + 1,
      );
    }
    return byId.values.toList()..sort((a, b) => b.courses.compareTo(a.courses));
  }

  /// Search and filters back to the defaults (the profile's scope).
  void _clearAll() {
    _searchCtrl.clear();
    setState(() {
      _query = '';
      _f = _Filters(scope: _homeScope);
    });
  }

  /// Bundles that belong with what the list shows now: at least one of
  /// their courses is in [results] (so search, scope and filters apply to
  /// them too). None under "اشتراكاتي"; a bundle the student fully owns is
  /// hidden, except for admins (to check how it looks).
  List<CourseBundle> _visibleBundles(List<StudentCourse> results) {
    if (_f.access == _Access.mine || _bundles.isEmpty) return const [];
    final ids = {for (final r in results) r.course.id};
    final admin = _provider?.isAdminOrOwner ?? false;
    return [
      for (final b in _bundles)
        if (b.courseIds.any(ids.contains) && (admin || !b.ownsAll)) b,
    ];
  }

  /// The bundle's courses as loaded here, in its order.
  List<StudentCourse> _coursesOf(CourseBundle b) {
    final byId = {for (final c in _all) c.course.id: c};
    return [
      for (final id in b.courseIds)
        if (byId[id] != null) byId[id]!
    ];
  }

  Future<void> _openBundle(CourseBundle b) async {
    _searchFocus.unfocus();
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => BundleViewScreen(bundle: b, courses: _coursesOf(b)),
    ));
    if (mounted) _load();
  }

  /// Width of a bundle card. Phones: a single one fills the row, several
  /// let the next one show. iPads, upright or sideways: a third wider than a
  /// course card, never the whole row.
  static double _bundleWidth(double content, int count) {
    if (content < 600) {
      return count == 1 ? math.min(content, 440) : content * 0.84;
    }
    final cols = _columns(content);
    final course = (content - _gap(content) * (cols - 1)) / cols;
    return (course * 1.35).clamp(420.0, 540.0);
  }

  /// "الحزم": a title and a row of bundle cards, centered when they all fit,
  /// else it scrolls sideways.
  Widget _bundlesRow(CoursePalette pal, List<CourseBundle> bundles, double side,
      double content) {
    final accent = homeAccent(pal.dark);
    final cardW = _bundleWidth(content, bundles.length);
    final gap = _gap(content);
    final free =
        content - cardW * bundles.length - gap * (bundles.length - 1);
    final edge = side + math.max(0.0, free / 2);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: EdgeInsets.symmetric(horizontal: side),
        child: Row(children: [
          Icon(Icons.inventory_2_rounded, size: 20, color: accent),
          const SizedBox(width: 6),
          Text('الحزم',
              style: pal.style(16,
                  weight: FontWeight.w700, color: pal.dark ? pal.text : _ink)),
          const SizedBox(width: 6),
          Flexible(
            child: Text('كورسات مجمّعة بسعر أقل',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    pal.style(12, weight: FontWeight.w500, color: pal.muted)),
          ),
        ]),
      ),
      const SizedBox(height: 8),
      SizedBox(
        height: CourseBundleCard.heightFor(context, cardW) + 6,
        // All tabs stay built: the covers float only while this one shows.
        child: TickerMode(
          enabled: _provider?.currentTab == widget.tabIndex,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.fromLTRB(edge, 0, edge, 6),
            itemCount: bundles.length,
            separatorBuilder: (_, __) => SizedBox(width: gap),
            itemBuilder: (_, i) => SizedBox(
              width: cardW,
              child: CourseBundleCard(
                bundle: bundles[i],
                courses: _coursesOf(bundles[i]),
                pal: pal,
                onTap: () => _openBundle(bundles[i]),
              ),
            ),
          ),
        ),
      ),
    ]);
  }

  Future<void> _open(StudentCourse sc) async {
    _searchFocus.unfocus();
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CourseViewScreen(course: sc),
    ));
    // Stars given inside the course show on the card.
    if (mounted) _load();
  }

  // ── UI ──────────────────────────────────────────────────────────────────

  static const Color _ink = Color(0xFF1E1B3A);

  /// Card columns for the available width: two on a phone.
  static int _columns(double width) =>
      width >= 1250 ? 4 : (width >= 900 ? 3 : 2);

  /// Space between cards.
  static double _gap(double width) => width >= 580 ? 18 : 12;

  /// Side margin; the content is at most 1600 wide.
  static double _side(double width) {
    final base = width >= 600 ? 24.0 : 16.0;
    return width - 2 * base > 1600 ? (width - 1600) / 2 : base;
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);
    final pal = CoursePalette(provider.isDarkTheme);

    _syncHome(provider);

    if (!_started && provider.currentTab == widget.tabIndex) {
      _started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }

    // Same page colour, header and refresh colours as the other tabs
    // (المواد، العملي).
    return Scaffold(
      backgroundColor: pal.dark ? pal.bg : const Color(0xFFF8FAFC),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => _searchFocus.unfocus(),
        child: Column(children: [
          _header(pal),
          Expanded(
            child: RefreshIndicator(
              color: const Color(0xFF6B4EFF),
              backgroundColor: pal.card,
              displacement: 20,
              onRefresh: _load,
              child: LayoutBuilder(
                builder: (_, box) => _page(pal, box.maxWidth),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _page(CoursePalette pal, double width) {
    final side = _side(width);
    final content = width - 2 * side;
    final cols = _columns(content);
    final gap = _gap(content);
    // Narrow cards (phones) use the compact layout.
    final compact = (content - gap * (cols - 1)) / cols < 260;
    final results = _apply(_f);
    final searching = _query.trim().isNotEmpty;

    Widget padded(Widget child) =>
        Padding(padding: EdgeInsets.symmetric(horizontal: side), child: child);

    final children = <Widget>[];

    if (_loading) {
      children.add(padded(_gridRows(
        cols,
        gap,
        cols == 2 ? 4 : cols,
        (_, __) => CourseCardSkeleton(pal: pal),
      )));
    } else if (_all.isEmpty) {
      children.add(_emptyState(
        pal,
        icon: _error != null ? Icons.cloud_off_rounded : Icons.school_outlined,
        title: _error != null ? 'تعذّر تحميل الكورسات' : 'لا توجد كورسات بعد',
        message: _error ??
            'لا توجد كورسات لمرحلتك وجامعتك حالياً. ستظهر هنا فور نشرها.',
        action: _error != null ? ('إعادة المحاولة', _load) : null,
      ));
    } else {
      children
        ..add(_chipBar(pal, side))
        ..add(const SizedBox(height: 4));
      final bundles = _visibleBundles(results);
      if (bundles.isNotEmpty) {
        children
          ..add(const SizedBox(height: 4))
          ..add(_bundlesRow(pal, bundles, side, content))
          ..add(const SizedBox(height: 8));
      }
      children
        ..add(padded(_resultsBar(pal, results.length)))
        ..add(const SizedBox(height: 8));
      final elsewhere = results.isEmpty &&
          _f.scope != _Scope.all &&
          _apply(_f.copyWith(scope: _Scope.all)).isNotEmpty;
      if (elsewhere) {
        children.add(_emptyState(
          pal,
          icon: Icons.travel_explore_rounded,
          title: 'لا توجد كورسات هنا بعد',
          message:
              'لا يوجد كورس لـ${_scopeText(_f.scope)} حالياً، لكن توجد كورسات في مراحل أو جامعات أخرى.',
          action: (
            'عرض كل المراحل والجامعات',
            () => setState(() => _f = _f.copyWith(scope: _Scope.all)),
          ),
        ));
      } else if (results.isEmpty) {
        children.add(_emptyState(
          pal,
          icon: Icons.search_off_rounded,
          title: 'لا توجد نتائج',
          message: searching
              ? 'لا يوجد كورس يطابق "${_query.trim()}". جرّب كلمة أخرى أو اسم المحاضر.'
              : 'لا يوجد كورس يطابق الفلاتر المختارة.',
          action: ('مسح البحث والفلاتر', _clearAll),
        ));
      } else {
        children.add(padded(_gridRows(
          cols,
          gap,
          results.length,
          (i, fill) {
            final id = results[i].course.id;
            return _AppearIn(
              key: ValueKey('$id-$cols'),
              index: i,
              child: CourseExploreCard(
                data: results[i],
                pal: pal,
                fillHeight: fill,
                compact: compact,
                onTap: () => _open(results[i]),
              ),
            );
          },
        )));
      }
    }

    return ListView(
      physics:
          const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.only(top: 8, bottom: 40),
      children: children,
    );
  }

  /// The app's tab header (same as المواد and المفضلة), with the search
  /// field and the filter button under the title.
  Widget _header(CoursePalette pal) {
    return AppTabHeader(
      dark: pal.dark,
      title: AppTabHeader.titleText('Explore Courses'),
      bottom: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Row(children: [
            Expanded(child: _searchField(pal)),
            const SizedBox(width: 10),
            _filterButton(pal),
          ]),
        ),
      ),
    );
  }

  Widget _searchField(CoursePalette pal) {
    return Container(
      height: 48,
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: TextField(
        controller: _searchCtrl,
        focusNode: _searchFocus,
        textInputAction: TextInputAction.search,
        onChanged: (v) => setState(() => _query = v),
        style: pal.style(14.5, weight: FontWeight.w600),
        cursorColor: CoursePalette.primary,
        decoration: InputDecoration(
          hintText: 'ابحث عن كورس أو محاضر...',
          hintStyle: pal.style(13.5, weight: FontWeight.w500, color: pal.muted),
          prefixIcon: const Icon(Icons.search_rounded,
              color: CoursePalette.primary, size: 23),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  tooltip: 'مسح',
                  icon: Icon(Icons.close_rounded, color: pal.muted, size: 20),
                  onPressed: () {
                    _searchCtrl.clear();
                    setState(() => _query = '');
                  },
                ),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 13),
        ),
      ),
    );
  }

  /// Round funnel button on the header; the number of active filters on its
  /// corner.
  Widget _filterButton(CoursePalette pal) {
    final active = _f.activeCount;
    return Stack(clipBehavior: Clip.none, children: [
      Material(
        color: Colors.white.withValues(alpha: 0.18),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: InkWell(
          customBorder:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          onTap: _openFilterSheet,
          child: const SizedBox(
            width: 48,
            height: 48,
            child: Tooltip(
              message: 'تصفية',
              child: Icon(Icons.filter_alt_outlined,
                  color: Colors.white, size: 23),
            ),
          ),
        ),
      ),
      if (active > 0)
        PositionedDirectional(
          top: -4,
          end: -4,
          child: Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0xFFF5A623),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
            child: Text('$active',
                style: const TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 10.5,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                  height: 1.1,
                )),
          ),
        ),
    ]);
  }

  // ── Scope: specialty / stage / university ─────────────────────────────

  String _scopeText(_Scope sc) => [
        if (sc.stage != null) sc.stage!,
        if (sc.university != null) sc.university!,
        if (sc.stage == null && sc.university == null) sc.specialty ?? 'الكل',
      ].join(' في ');

  /// Values to choose from: the official list plus any value a course uses.
  List<String> _options(int kind) {
    final base = switch (kind) {
      0 => kSpecialties,
      1 => kStages,
      _ => kUniversities,
    };
    // Also the profile's value and the current one, so a free-text value
    // from an old profile is still listed (dropdowns need it).
    final used = <String>{
      if (_valueOf(_homeScope, kind) != null) _valueOf(_homeScope, kind)!,
      if (_valueOf(_f.scope, kind) != null) _valueOf(_f.scope, kind)!,
      for (final sc in _all)
        ...switch (kind) {
          0 => [sc.course.specialty],
          1 => sc.course.stages,
          _ => sc.course.universities,
        },
    };
    return [...base, ...used.where((v) => !base.contains(v))];
  }

  _Scope _withValue(_Scope sc, int kind, String? v) => switch (kind) {
        0 => _Scope(specialty: v, stage: sc.stage, university: sc.university),
        1 =>
          _Scope(specialty: sc.specialty, stage: v, university: sc.university),
        _ => _Scope(specialty: sc.specialty, stage: sc.stage, university: v),
      };

  String? _valueOf(_Scope sc, int kind) =>
      switch (kind) { 0 => sc.specialty, 1 => sc.stage, _ => sc.university };

  static const _scopeTitles = ['التخصص', 'المرحلة', 'الجامعة'];
  static const _scopeAll = ['كل التخصصات', 'كل المراحل', 'كل الجامعات'];
  static const _scopeIcons = [
    Icons.medical_services_outlined,
    Icons.school_outlined,
    Icons.account_balance_outlined,
  ];

  /// List of values for one scope part, with how many courses each has.
  Future<void> _pickScope(int kind) async {
    _searchFocus.unfocus();
    final pal = CoursePalette(
        Provider.of<AppProvider>(context, listen: false).isDarkTheme);
    final current = _valueOf(_f.scope, kind);
    final home = _valueOf(_homeScope, kind);
    int countFor(String? v) =>
        _all.where((sc) => _inScope(sc, _withValue(_f.scope, kind, v))).length;
    final options = _options(kind);

    final picked = await showModalBottomSheet<(String?,)>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        Widget row(String? v) {
          final on = v == current;
          final n = countFor(v);
          return ListTile(
            onTap: () => Navigator.pop(ctx, (v,)),
            leading: Icon(
              on
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              color: on ? homeAccent(pal.dark) : pal.muted,
            ),
            title: Row(children: [
              Flexible(
                child: Text(v ?? _scopeAll[kind],
                    style: pal.style(14,
                        weight: on ? FontWeight.w800 : FontWeight.w600,
                        color: n == 0 ? pal.muted : pal.text)),
              ),
              if (v != null && v == home) ...[
                const SizedBox(width: 6),
                pal.badge('حسابي', homeAccent(pal.dark)),
              ],
            ]),
            trailing: Text('$n',
                style:
                    pal.style(12.5, weight: FontWeight.w700, color: pal.muted)),
          );
        }

        return ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 10),
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                  color: pal.border, borderRadius: BorderRadius.circular(4)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
              child: Row(children: [
                Text(_scopeTitles[kind],
                    style: pal.style(18, weight: FontWeight.w900)),
              ]),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 16),
                children: [row(null), for (final o in options) row(o)],
              ),
            ),
          ]),
        );
      },
    );
    if (picked != null && mounted) {
      setState(
          () => _f = _f.copyWith(scope: _withValue(_f.scope, kind, picked.$1)));
    }
  }

  // ── Filter chips (Material 3 sizes) ─────────────────────────────────────
  // Chip 32dp tall inside a 44dp touch row, label 13 medium, icon 16,
  // 8dp between chips. Same sizes on phones and tablets.

  static const double _chipH = 32;
  static const double _rowH = 44;

  /// Short chip text: "كلية طب الموصل" -> "الموصل".
  static String _short(String v) =>
      v.replaceFirst(RegExp(r'^كلية\s+طب\s+'), '').trim();

  /// One compact chip. [tonal] = a scope chip (light purple, opens a list);
  /// otherwise an on/off chip (outlined, filled purple when on).
  Widget _chip(
    CoursePalette pal, {
    required String label,
    required IconData icon,
    required VoidCallback onTap,
    bool on = false,
    bool tonal = false,
  }) {
    final accent = homeAccent(pal.dark);
    final ink = pal.dark ? pal.text : const Color(0xFF1E1E50);
    final Color bg = on
        ? accent
        : tonal
            ? accent.withValues(alpha: pal.dark ? 0.20 : 0.08)
            : pal.card;
    final Color fg = on ? Colors.white : ink;
    final Color iconColor = on
        ? Colors.white
        : tonal
            ? (pal.dark ? const Color(0xFFB9A9FF) : accent)
            : ink;
    final Color border = on
        ? accent
        : tonal
            ? Colors.transparent
            : (pal.dark ? pal.border : const Color(0xFFE2E2E9));
    // The whole 44dp row height is tappable; the chip itself stays 32dp.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(end: 8),
        child: Center(
          child: Material(
            color: bg,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(color: border)),
            child: InkWell(
              customBorder: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
              onTap: onTap,
              child: SizedBox(
                height: _chipH,
                child: Padding(
                  padding: EdgeInsetsDirectional.only(
                      start: 10, end: tonal ? 4 : 12),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, size: 16, color: iconColor),
                    const SizedBox(width: 6),
                    Text(label,
                        textDirection: textDirectionOf(label),
                        style:
                            pal.style(13, weight: FontWeight.w600, color: fg)),
                    if (tonal)
                      Icon(Icons.arrow_drop_down_rounded,
                          size: 20, color: pal.muted),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// One row: the scope (specialty, stage, university) then الكل /
  /// اشتراكاتي, scrolling sideways when it does not fit.
  Widget _chipBar(CoursePalette pal, double side) {
    Widget scope(int kind) {
      final v = _valueOf(_f.scope, kind);
      return _chip(
        pal,
        label: v == null ? _scopeAll[kind] : _short(v),
        icon: _scopeIcons[kind],
        tonal: true,
        onTap: () => _pickScope(kind),
      );
    }

    return SizedBox(
      height: _rowH,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: side),
        children: [
          scope(0),
          scope(1),
          scope(2),
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 2, end: 10),
            child: Center(
              child: Container(width: 1, height: 20, color: pal.border),
            ),
          ),
          _chip(
            pal,
            label: 'الكل',
            icon: Icons.grid_view_rounded,
            on: !_f.narrows,
            onTap: () =>
                setState(() => _f = _Filters(scope: _f.scope, sort: _f.sort)),
          ),
          _chip(
            pal,
            label: 'اشتراكاتي',
            icon: Icons.check_circle_outline_rounded,
            on: _f.access == _Access.mine,
            onTap: () => setState(() => _f = _f.copyWith(
                access:
                    _f.access == _Access.mine ? _Access.all : _Access.mine)),
          ),
        ],
      ),
    );
  }

  /// Cards in rows of [cols]. Every card of a row gets the row's height,
  /// so the numbers and the footer line up at the bottom.
  Widget _gridRows(
    int cols,
    double gap,
    int count,
    Widget Function(int index, bool fillHeight) build,
  ) {
    final rows = <Widget>[];
    for (var i = 0; i < count; i += cols) {
      if (rows.isNotEmpty) rows.add(SizedBox(height: gap));
      rows.add(IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var j = 0; j < cols; j++) ...[
              if (j > 0) SizedBox(width: gap),
              Expanded(
                child: i + j < count ? build(i + j, true) : const SizedBox(),
              ),
            ],
          ],
        ),
      ));
    }
    return Column(children: rows);
  }

  /// "النتائج 4" on one side, the sort menu as a light text button on the
  /// other (no box), 36dp tall.
  Widget _resultsBar(CoursePalette pal, int count) {
    final ink = pal.dark ? pal.text : _ink;
    final accent = homeAccent(pal.dark);
    return SizedBox(
      height: 36,
      child: Row(children: [
        Text('النتائج',
            style: pal.style(15, weight: FontWeight.w700, color: ink)),
        const SizedBox(width: 6),
        Container(
          height: 22,
          constraints: const BoxConstraints(minWidth: 22),
          padding: const EdgeInsets.symmetric(horizontal: 7),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: accent.withValues(alpha: pal.dark ? 0.25 : 0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text('$count',
              style: pal.style(12,
                  weight: FontWeight.w700,
                  color: pal.dark ? const Color(0xFFB9A9FF) : accent)),
        ),
        const Spacer(),
        PopupMenuButton<_Sort>(
          tooltip: 'الترتيب',
          color: pal.card,
          position: PopupMenuPosition.under,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          onSelected: (s) => setState(() => _f = _f.copyWith(sort: s)),
          itemBuilder: (_) => [
            for (final s in _Sort.values)
              PopupMenuItem(
                value: s,
                height: 44,
                child: Row(children: [
                  Icon(s.icon,
                      size: 18, color: s == _f.sort ? accent : pal.muted),
                  const SizedBox(width: 10),
                  Text(s.label,
                      style: pal.style(13.5,
                          weight:
                              s == _f.sort ? FontWeight.w700 : FontWeight.w500,
                          color: s == _f.sort ? accent : pal.text)),
                ]),
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.swap_vert_rounded, size: 18, color: pal.muted),
              const SizedBox(width: 4),
              Text(_f.sort.label,
                  style: pal.style(13, weight: FontWeight.w600, color: ink)),
              Icon(Icons.arrow_drop_down_rounded, size: 20, color: pal.muted),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _emptyState(
    CoursePalette pal, {
    required IconData icon,
    required String title,
    required String message,
    (String, VoidCallback)? action,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 50, 32, 20),
      child: Column(children: [
        Container(
          width: 88,
          height: 88,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: CoursePalette.primary.withValues(alpha: 0.10),
          ),
          child: Icon(icon, size: 42, color: CoursePalette.primary),
        ),
        const SizedBox(height: 16),
        Text(title,
            textAlign: TextAlign.center,
            style: pal.style(17, weight: FontWeight.w800)),
        const SizedBox(height: 6),
        Text(message,
            textAlign: TextAlign.center,
            style: pal
                .style(13.5, weight: FontWeight.w500, color: pal.muted)
                .copyWith(height: 1.6)),
        if (action != null) ...[
          const SizedBox(height: 16),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: CoursePalette.primary,
              side: const BorderSide(color: CoursePalette.primary),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            ),
            onPressed: action.$2,
            child: Text(action.$1,
                style: const TextStyle(
                    fontFamily: 'Cairo', fontWeight: FontWeight.w700)),
          ),
        ],
      ]),
    );
  }

  // ── Filter sheet ────────────────────────────────────────────────────────

  Future<void> _openFilterSheet() async {
    _searchFocus.unfocus();
    final pal = CoursePalette(
        Provider.of<AppProvider>(context, listen: false).isDarkTheme);
    final lecturers = _lecturers;
    var draft = _f;

    final result = await showModalBottomSheet<_Filters>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        Widget section(String title) => Padding(
              padding: const EdgeInsets.fromLTRB(0, 18, 0, 10),
              child:
                  Text(title, style: pal.style(14.5, weight: FontWeight.w800)),
            );

        Widget choice(String label, bool on, VoidCallback onTap,
            {IconData? icon}) {
          return ChoiceChip(
            label: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[
                Icon(icon,
                    size: 16, color: on ? Colors.white : CoursePalette.primary),
                const SizedBox(width: 6),
              ],
              Text(label,
                  textDirection: textDirectionOf(label),
                  style: pal.style(13,
                      weight: FontWeight.w700,
                      color: on ? Colors.white : pal.text)),
            ]),
            selected: on,
            showCheckmark: false,
            selectedColor: CoursePalette.primary,
            backgroundColor: pal.cardAlt,
            side: BorderSide(color: on ? CoursePalette.primary : pal.border),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            onSelected: (_) => setSheet(onTap),
          );
        }

        final count = _apply(draft).length;
        return ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.88),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 10),
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: pal.border,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 12, 0),
              child: Row(children: [
                Expanded(
                  child: Text('الفلاتر والترتيب',
                      style: pal.style(18, weight: FontWeight.w900)),
                ),
                TextButton(
                  onPressed: () =>
                      setSheet(() => draft = _Filters(scope: _homeScope)),
                  child: Text('إعادة ضبط',
                      style: pal.style(13.5,
                          weight: FontWeight.w700,
                          color: CoursePalette.primary)),
                ),
              ]),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                children: [
                  section('التخصص'),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    choice(
                        'الكل',
                        draft.scope.specialty == null,
                        () => draft = draft.copyWith(
                            scope: _withValue(draft.scope, 0, null))),
                    for (final sp in _options(0))
                      choice(
                          sp,
                          draft.scope.specialty == sp,
                          () => draft = draft.copyWith(
                              scope: _withValue(draft.scope, 0, sp))),
                  ]),
                  for (final kind in const [1, 2]) ...[
                    section(_scopeTitles[kind]),
                    DropdownButtonFormField<String?>(
                      // New key after "إعادة ضبط", so the shown value follows.
                      key:
                          ValueKey('scope$kind-${_valueOf(draft.scope, kind)}'),
                      initialValue: _valueOf(draft.scope, kind),
                      isExpanded: true,
                      dropdownColor: pal.card,
                      decoration: InputDecoration(
                        prefixIcon: Icon(_scopeIcons[kind], size: 20),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14)),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                      ),
                      items: [
                        DropdownMenuItem<String?>(
                          value: null,
                          child: Text(_scopeAll[kind], style: pal.style(14)),
                        ),
                        for (final o in _options(kind))
                          DropdownMenuItem<String?>(
                            value: o,
                            child: Text(o,
                                overflow: TextOverflow.ellipsis,
                                style: pal.style(14)),
                          ),
                      ],
                      onChanged: (v) => setSheet(() => draft = draft.copyWith(
                          scope: _withValue(draft.scope, kind, v))),
                    ),
                  ],
                  section('الترتيب'),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final s in _Sort.values)
                      choice(s.label, draft.sort == s,
                          () => draft = draft.copyWith(sort: s),
                          icon: s.icon),
                  ]),
                  section('الاشتراك'),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    choice('الكل', draft.access == _Access.all,
                        () => draft = draft.copyWith(access: _Access.all)),
                    choice('اشتراكاتي', draft.access == _Access.mine,
                        () => draft = draft.copyWith(access: _Access.mine)),
                    choice('غير مشترك', draft.access == _Access.notMine,
                        () => draft = draft.copyWith(access: _Access.notMine)),
                  ]),
                  section('المحتوى'),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    choice('فيها محاضرات مجانية', draft.free,
                        () => draft = draft.copyWith(free: !draft.free),
                        icon: Icons.lock_open_rounded),
                    choice('+ Q Bank', draft.bank,
                        () => draft = draft.copyWith(bank: !draft.bank),
                        icon: Icons.quiz_outlined),
                    choice('شرح صوتي', draft.voice,
                        () => draft = draft.copyWith(voice: !draft.voice),
                        icon: Icons.headphones_rounded),
                  ]),
                  if (lecturers.isNotEmpty) ...[
                    section('المحاضر'),
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final l in lecturers)
                        FilterChip(
                          avatar: LecturerAvatar(
                            dark: pal.dark,
                            photoPath: l.photoPath,
                            name: l.name,
                            size: 26,
                            ringWidth: 0,
                          ),
                          label: Text('${l.name} (${l.courses})',
                              style: pal.style(13,
                                  weight: FontWeight.w700,
                                  color: draft.lecturers.contains(l.id)
                                      ? Colors.white
                                      : pal.text)),
                          selected: draft.lecturers.contains(l.id),
                          showCheckmark: false,
                          selectedColor: CoursePalette.primary,
                          backgroundColor: pal.cardAlt,
                          side: BorderSide(
                              color: draft.lecturers.contains(l.id)
                                  ? CoursePalette.primary
                                  : pal.border),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)),
                          onSelected: (on) => setSheet(() {
                            final next = {...draft.lecturers};
                            on ? next.add(l.id) : next.remove(l.id);
                            draft = draft.copyWith(lecturers: next);
                          }),
                        ),
                    ]),
                  ],
                ],
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
                child: SizedBox(
                  width: double.infinity,
                  height: 50,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: CoursePalette.primary,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: () => Navigator.pop(ctx, draft),
                    child: Text(
                      count == 0 ? 'لا توجد نتائج' : 'عرض $count كورس',
                      style: const TextStyle(
                          fontFamily: 'Cairo',
                          fontWeight: FontWeight.w800,
                          fontSize: 15),
                    ),
                  ),
                ),
              ),
            ),
          ]),
        );
      }),
    );
    if (result != null && mounted) setState(() => _f = result);
  }
}

/// Cards slide up and fade in one after another the first time they show.
class _AppearIn extends StatelessWidget {
  final int index;
  final Widget child;
  const _AppearIn({super.key, required this.index, required this.child});

  @override
  Widget build(BuildContext context) {
    final delay = (index.clamp(0, 6)) * 0.08;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 380 + (delay * 1000).round()),
      curve: Interval(delay / (0.38 + delay), 1, curve: Curves.easeOutCubic),
      builder: (_, v, c) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset(0, (1 - v) * 18), child: c),
      ),
      child: child,
    );
  }
}
