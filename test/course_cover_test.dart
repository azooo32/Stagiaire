import 'package:flutter/material.dart';
import 'package:flutter_app/core/providers/app_provider.dart';
import 'package:flutter_app/core/services/cache_service.dart';
import 'package:flutter_app/features/courses/domain/course_models.dart';
import 'package:flutter_app/features/courses/presentation/screens/course_view_screen.dart';
import 'package:flutter_app/features/courses/presentation/widgets/course_bundle_card.dart';
import 'package:flutter_app/features/courses/presentation/widgets/course_cover.dart';
import 'package:flutter_app/features/courses/presentation/widgets/course_explore_card.dart';
import 'package:flutter_app/features/courses/presentation/widgets/course_storage_image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'course_bundles_test.dart' show bundleTestCourses;

const coverTestUrl =
    'https://x.supabase.co/storage/v1/object/public/course-covers/c0/cover-1.jpg';

Widget courseTestApp({required bool hasAccess, String? userId}) {
  final c = bundleTestCourses().first.course;
  return ChangeNotifierProvider(
    create: (_) => AppProvider(),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      builder: (_, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: CourseViewScreen(
        course: StudentCourse(
          course: Course(
            id: c.id,
            title: c.title,
            description: 'All the surgery lectures of the fifth stage',
            coverPath: coverTestUrl,
            stage: c.stage,
            lecturerId: c.lecturerId,
            status: c.status,
            listPrice: 25000,
            minPrice: 10000,
            publishedAt: c.publishedAt,
            universities: c.universities,
            itemCount: 12,
          ),
          lecturerName: 'د. أحمد',
          hasAccess: hasAccess,
          pdfCount: 12,
        ),
        initialTree: const CourseTree(folders: [], items: []),
        testUserId: userId,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService().initialize();
    await Supabase.initialize(url: 'https://example.supabase.co', anonKey: 'x');
  });

  /// The course cover drawn on the page (not the lecturer's round photo).
  final cover = find.byWidgetPredicate(
      (w) => w is CourseStorageImage && w.path == coverTestUrl);

  const screens = {
    'phone': Size(390, 844),
    'iPad upright': Size(834, 1194),
    'iPad sideways': Size(1194, 834),
  };
  for (final e in screens.entries) {
    for (final hasAccess in [false, true]) {
      testWidgets(
          '${e.key}, ${hasAccess ? 'subscribed' : 'locked'}: '
          'the cover inside has the shape it has outside', (tester) async {
        await tester.binding.setSurfaceSize(e.value);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(courseTestApp(hasAccess: hasAccess));
        await tester.pump(const Duration(milliseconds: 400));
        final size = tester.getSize(cover);
        expect(size.aspectRatio, closeTo(kCourseCoverRatio, 0.01));
        // Never taller than half the screen.
        expect(size.height, lessThan(e.value.height / 2));
      });
    }
  }

  testWidgets('small covers of the lists and the bundles show whole too',
      (tester) async {
    final courses = bundleTestCourses();
    await tester.pumpWidget(MaterialApp(
      home: Column(children: [
        const Align(child: CourseCover(path: coverTestUrl, height: 52)),
        SizedBox(
            width: 360,
            child: BundleCovers(courses: courses, total: 4, height: 112)),
      ]),
    ));
    expect(tester.getSize(cover).aspectRatio, closeTo(kCourseCoverRatio, 0.01));
    for (final e in find.byType(CoverPlaceholder).evaluate()) {
      // The white border takes 2 on each side.
      expect(e.size!.aspectRatio, closeTo(kCourseCoverRatio, 0.08));
    }
  });
}
