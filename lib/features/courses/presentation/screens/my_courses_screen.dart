import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/providers/app_provider.dart';
import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import '../widgets/course_form_sheet.dart';
import '../widgets/course_palette.dart';
import 'course_editor_screen.dart';
import '../widgets/course_cover.dart';

/// "كورساتي": the courses a lecturer manages (the owner sees all of them).
class MyCoursesScreen extends StatefulWidget {
  const MyCoursesScreen({super.key});

  @override
  State<MyCoursesScreen> createState() => _MyCoursesScreenState();
}

class _MyCoursesScreenState extends State<MyCoursesScreen> {
  final _repo = CoursesRepository();
  List<Course> _courses = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final provider = Provider.of<AppProvider>(context, listen: false);
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _repo.fetchManagedCourses(isOwner: provider.isOwner);
      if (!mounted) return;
      setState(() => _courses = list);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = courseErrorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _create() async {
    final dark = Provider.of<AppProvider>(context, listen: false).isDarkTheme;
    final form = await showCourseFormSheet(context, dark: dark);
    if (form == null || !mounted) return;
    try {
      final id = await _repo.createCourse(
        title: form.title,
        stages: form.stages,
        specialty: form.specialty,
        universities: form.universities,
        description: form.description,
      );
      final course = await _repo.fetchCourse(id);
      if (!mounted) return;
      await _load();
      if (course != null && mounted) _open(course);
    } catch (e) {
      if (mounted) showCourseSnack(context, courseErrorText(e), error: true);
    }
  }

  Future<void> _open(Course course) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CourseEditorScreen(course: course),
    ));
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Provider.of<AppProvider>(context).isDarkTheme;
    final pal = CoursePalette(dark);

    return Scaffold(
      backgroundColor: pal.bg,
      appBar: pal.appBar('كورساتي'),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: CoursePalette.primary,
        foregroundColor: Colors.white,
        onPressed: _create,
        icon: const Icon(Icons.add_rounded),
        label: const Text('كورس جديد',
            style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.w800)),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _body(pal),
      ),
    );
  }

  Widget _body(CoursePalette pal) {
    if (_loading && _courses.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _courses.isEmpty) {
      return ListView(children: [
        Padding(
          padding: const EdgeInsets.all(32),
          child: Column(children: [
            Icon(Icons.cloud_off_rounded, size: 44, color: pal.muted),
            const SizedBox(height: 12),
            Text(_error!,
                textAlign: TextAlign.center,
                style: pal.style(14, color: pal.muted)),
            const SizedBox(height: 12),
            OutlinedButton(
                onPressed: _load,
                child: const Text('إعادة المحاولة',
                    style: TextStyle(fontFamily: 'Cairo'))),
          ]),
        ),
      ]);
    }
    if (_courses.isEmpty) {
      return ListView(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 60, 32, 32),
          child: Column(children: [
            Icon(Icons.school_outlined,
                size: 56, color: CoursePalette.primary.withValues(alpha: 0.6)),
            const SizedBox(height: 14),
            Text('لا توجد كورسات بعد',
                style: pal.style(17, weight: FontWeight.w800)),
            const SizedBox(height: 8),
            Text(
              'أنشئ كورساً، ثم أضف فيه فولدرات ومحاضرات PDF وسجّل شرحك عليها.',
              textAlign: TextAlign.center,
              style: pal.style(13.5, weight: FontWeight.w500, color: pal.muted),
            ),
          ]),
        ),
      ]);
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
      itemCount: _courses.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (_, i) => _card(pal, _courses[i]),
    );
  }

  Widget _card(CoursePalette pal, Course c) {
    final unis = c.universities.length <= 2
        ? c.universities.join('، ')
        : '${c.universities.take(2).join('، ')} و${c.universities.length - 2} أخرى';
    return Material(
      color: pal.card,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _open(c),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: pal.border),
          ),
          child: Row(
            children: [
              CourseCover(path: c.coverPath, height: 44),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(c.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: pal.style(15.5, weight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    Text('${c.stagesLabel} · ${c.itemCount} محاضرة',
                        style: pal.style(12.5,
                            weight: FontWeight.w600, color: pal.muted)),
                    if (unis.isNotEmpty)
                      Text(unis,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: pal.style(12,
                              weight: FontWeight.w500, color: pal.muted)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              pal.statusChip(c.status),
            ],
          ),
        ),
      ),
    );
  }
}
