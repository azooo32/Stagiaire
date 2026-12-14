import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/providers/app_provider.dart';
import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import '../screens/course_view_screen.dart';
import 'course_palette.dart';
import 'course_cover.dart';

/// The student's "الكورسات" list inside the banks tab.
class CoursesTabView extends StatefulWidget {
  const CoursesTabView({super.key});

  @override
  State<CoursesTabView> createState() => _CoursesTabViewState();
}

class _CoursesTabViewState extends State<CoursesTabView> {
  final _repo = CoursesRepository();
  List<StudentCourse> _courses = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await _repo.fetchStudentCourses();
      if (!mounted) return;
      setState(() {
        _courses = list;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = courseErrorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Provider.of<AppProvider>(context).isDarkTheme;
    final pal = CoursePalette(dark);
    return RefreshIndicator(
      color: CoursePalette.primary,
      onRefresh: _load,
      child: _body(pal),
    );
  }

  Widget _body(CoursePalette pal) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_courses.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 100),
          Icon(_error != null ? Icons.cloud_off_rounded : Icons.school_outlined,
              size: 48, color: pal.muted),
          const SizedBox(height: 12),
          Text(
            _error ?? 'لا توجد كورسات لمرحلتك وجامعتك حالياً',
            textAlign: TextAlign.center,
            style: pal.style(14.5, color: pal.muted),
          ),
        ],
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 90),
          itemCount: _courses.length,
          separatorBuilder: (_, __) => const SizedBox(height: 12),
          itemBuilder: (_, i) => _card(pal, _courses[i]),
        ),
      ),
    );
  }

  Widget _card(CoursePalette pal, StudentCourse sc) {
    final c = sc.course;
    return Material(
      color: pal.card,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () async {
          await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => CourseViewScreen(course: sc),
          ));
        },
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: pal.border),
          ),
          child: Row(children: [
            CourseCover(path: c.coverPath, size: 50),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(c.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: pal.style(15.5, weight: FontWeight.w800)),
                  const SizedBox(height: 2),
                  Text(sc.lecturerName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: pal.style(12.5, weight: FontWeight.w600, color: pal.muted)),
                  Text('${c.itemCount} محاضرة',
                      style: pal.style(12, weight: FontWeight.w500, color: pal.muted)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            sc.hasAccess
                ? pal.badge('مشترك', const Color(0xFF22A66A))
                : Icon(Icons.lock_outline_rounded, color: pal.muted),
          ]),
        ),
      ),
    );
  }
}

/// Wraps the banks grid with a "بنوك الأسئلة / الكورسات" switch.
/// The switch appears only when the user sees at least one published course
/// (or is a lecturer / the owner), so nothing changes for other students.
class SubjectsCoursesSwitch extends StatefulWidget {
  final Widget banks;
  const SubjectsCoursesSwitch({super.key, required this.banks});

  @override
  State<SubjectsCoursesSwitch> createState() => _SubjectsCoursesSwitchState();
}

class _SubjectsCoursesSwitchState extends State<SubjectsCoursesSwitch> {
  static bool _lastShowCourses = false; // remembered while the app runs
  bool? _available;
  late bool _showCourses = _lastShowCourses;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final provider = Provider.of<AppProvider>(context, listen: false);
    var ok = provider.isLecturer || provider.isOwner;
    if (!ok) {
      try {
        ok = await CoursesRepository().hasVisibleCourses();
      } catch (_) {
        ok = false;
      }
    }
    if (mounted) setState(() => _available = ok);
  }

  @override
  Widget build(BuildContext context) {
    if (_available != true) return widget.banks;
    final dark = Provider.of<AppProvider>(context).isDarkTheme;
    final pal = CoursePalette(dark);

    Widget pill(String label, IconData icon, bool courses) {
      final selected = _showCourses == courses;
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() {
            _showCourses = courses;
            _lastShowCourses = courses;
          }),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? CoursePalette.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 18, color: selected ? Colors.white : pal.muted),
              const SizedBox(width: 6),
              Text(label,
                  style: pal.style(14,
                      weight: FontWeight.w800,
                      color: selected ? Colors.white : pal.muted)),
            ]),
          ),
        ),
      );
    }

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: pal.card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: pal.border),
              ),
              child: Row(children: [
                pill('بنوك الأسئلة', Icons.quiz_rounded, false),
                const SizedBox(width: 4),
                pill('الكورسات', Icons.school_rounded, true),
              ]),
            ),
          ),
        ),
      ),
      Expanded(child: _showCourses ? const CoursesTabView() : widget.banks),
    ]);
  }
}
