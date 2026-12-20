import 'package:flutter/material.dart';
import 'package:flutter_app/core/providers/app_provider.dart';
import 'package:flutter_app/core/services/cache_service.dart';
import 'package:flutter_app/features/courses/domain/course_models.dart';
import 'package:flutter_app/features/courses/presentation/screens/explore_courses_screen.dart';
import 'package:flutter_app/features/courses/presentation/widgets/course_bundle_card.dart';
import 'package:flutter_app/features/courses/presentation/widgets/course_explore_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _names = ['Surgery', 'Medicine', 'Pediatrics', 'Gynecology'];

List<StudentCourse> bundleTestCourses() => [
      for (var i = 0; i < _names.length; i++)
        StudentCourse(
          course: Course(
            id: 'c$i',
            title: _names[i],
            description: 'All lectures of the year',
            coverPath: null,
            stage: 'المرحلة الخامسة',
            lecturerId: 'l$i',
            status: CourseStatus.published,
            listPrice: 25000,
            minPrice: 10000,
            publishedAt: DateTime(2026, 12, 1),
            universities: const ['كلية طب نينوى'],
            itemCount: 12,
          ),
          lecturerName: 'د. أحمد $i',
          hasAccess: false,
          pdfCount: 12,
        ),
    ];

List<CourseBundle> bundleTestBundles(int n) => [
      for (var i = 0; i < n; i++)
        CourseBundle(
          id: 'b$i',
          title: 'حزمة المرحلة الخامسة ${i + 1}',
          price: 80000,
          courseIds: const ['c0', 'c1', 'c2', 'c3'],
          listTotal: 100000,
        ),
    ];

Widget bundleTestApp(int bundles,
        {bool dark = false, bool still = false, int tab = 3}) =>
    ChangeNotifierProvider(
      create: (_) => AppProvider()..setCurrentTab(tab),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: Directionality(
              textDirection: TextDirection.rtl, child: child!),
        ),
        home: ExploreCoursesScreen(
          tabIndex: 3,
          initialCourses: bundleTestCourses(),
          initialBundles: bundleTestBundles(bundles),
        ),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService().initialize();
    await Supabase.initialize(url: 'https://example.supabase.co', anonKey: 'x');
  });

  Future<void> open(WidgetTester tester, Size size, int bundles,
      {bool still = false, int tab = 3}) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(bundleTestApp(bundles, still: still, tab: tab));
    await tester.pump(const Duration(milliseconds: 900));
  }

  const ipads = {
    'mini upright': Size(744, 1133),
    'mini sideways': Size(1133, 744),
    '11 upright': Size(834, 1194),
    '11 sideways': Size(1194, 834),
    '13 upright': Size(1032, 1376),
    '13 sideways': Size(1376, 1032),
  };

  for (final e in ipads.entries) {
    testWidgets('iPad ${e.key}: one bundle is centered, wider than a course',
        (tester) async {
      await open(tester, e.value, 1);
      final card = tester.getRect(find.byType(CourseBundleCard));
      final course = tester.getRect(find.byType(CourseExploreCard).first);
      expect(card.center.dx, closeTo(e.value.width / 2, 1));
      expect(card.width, greaterThan(course.width * 1.15));
      expect(card.width, lessThan(e.value.width * 0.75));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('iPad: bundles that all fit are centered together',
      (tester) async {
    await open(tester, const Size(1376, 1032), 2);
    final a = tester.getRect(find.byType(CourseBundleCard).at(0));
    final b = tester.getRect(find.byType(CourseBundleCard).at(1));
    expect((a.center.dx + b.center.dx) / 2, closeTo(1376 / 2, 1));
    expect(a.overlaps(b), isFalse);
  });

  testWidgets('phone: one bundle keeps the full row', (tester) async {
    await open(tester, const Size(390, 844), 1);
    expect(tester.getSize(find.byType(CourseBundleCard)).width, 390 - 32);
    expect(tester.takeException(), isNull);
  });

  /// Where the covers of the first bundle are drawn now.
  List<double> tops(WidgetTester tester) => [
        for (final e in find
            .descendant(
                of: find.byType(BundleCovers).first,
                matching: find.byType(CoverPlaceholder))
            .evaluate())
          (e.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
      ];

  testWidgets('the covers float, each in its own time', (tester) async {
    await open(tester, const Size(1194, 834), 1);
    final before = tops(tester);
    await tester.pump(const Duration(milliseconds: 600));
    final after = tops(tester);
    final moved = [for (var i = 0; i < 3; i++) after[i] - before[i]];
    expect(moved.every((d) => d.abs() > 0.3), isTrue, reason: '$moved');
    expect(moved.toSet().length, 3);
    expect(moved.every((d) => d.abs() < 20), isTrue, reason: '$moved');
  });

  testWidgets('no motion with reduced motion, or on another tab',
      (tester) async {
    await open(tester, const Size(1194, 834), 1, still: true);
    var before = tops(tester);
    await tester.pump(const Duration(milliseconds: 600));
    expect(tops(tester), before);

    await tester.pumpWidget(const SizedBox());
    await open(tester, const Size(1194, 834), 1, tab: 2);
    before = tops(tester);
    await tester.pump(const Duration(milliseconds: 600));
    expect(tops(tester), before);
  });
}
