import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/providers/app_provider.dart';
import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import '../screens/course_view_screen.dart';
import 'course_palette.dart';
import 'course_cover.dart';

/// The "Theory Courses" tab list: only the courses the student can open
/// (subscribed, or open to his university). Finding new courses is the
/// explore tab's job.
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
      final list = (await _repo.fetchStudentCourses())
          .where((c) => c.hasAccess)
          .toList();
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
        padding: const EdgeInsets.symmetric(horizontal: 32),
        children: [
          const SizedBox(height: 90),
          Icon(_error != null ? Icons.cloud_off_rounded : Icons.school_outlined,
              size: 48, color: pal.muted),
          const SizedBox(height: 12),
          Text(
            _error ?? 'لم تشترك في أي كورس نظري بعد',
            textAlign: TextAlign.center,
            style: pal.style(15, weight: FontWeight.w700),
          ),
          if (_error == null) ...[
            const SizedBox(height: 6),
            Text(
              'تجد كل الكورسات في صفحة الاستكشاف، ويظهر هنا كل كورس تشترك فيه.',
              textAlign: TextAlign.center,
              style: pal
                  .style(13.5, weight: FontWeight.w500, color: pal.muted)
                  .copyWith(height: 1.6),
            ),
            const SizedBox(height: 16),
            Center(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: CoursePalette.primary,
                  minimumSize: const Size(0, 44),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                // Bottom-bar index 3 = the explore tab.
                onPressed: () =>
                    Provider.of<AppProvider>(context, listen: false)
                        .setCurrentTab(3),
                icon: const Icon(Icons.explore_rounded, size: 20),
                label: const Text('استكشف الكورسات',
                    style: TextStyle(
                        fontFamily: 'Cairo', fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ],
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040),
        child: ListView.separated(
          physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics()),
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
            CourseCover(
              path: c.coverPath,
              height: MediaQuery.sizeOf(context).shortestSide >= 600 ? 72 : 52,
            ),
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
                      style: pal.style(12.5,
                          weight: FontWeight.w600, color: pal.muted)),
                  Text('${c.itemCount} محاضرة',
                      style: pal.style(12,
                          weight: FontWeight.w500, color: pal.muted)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // All of them are open: an arrow instead of a "مشترك" badge.
            Icon(Icons.arrow_forward_ios_rounded, size: 16, color: pal.muted),
          ]),
        ),
      ),
    );
  }
}
