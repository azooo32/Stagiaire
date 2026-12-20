import 'package:flutter/material.dart';
import 'package:flutter_app/core/services/cache_service.dart';
import 'package:flutter_app/features/courses/domain/course_models.dart';
import 'package:flutter_app/features/courses/presentation/widgets/course_rating_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'course_cover_test.dart' show courseTestApp;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService().initialize();
    await Supabase.initialize(url: 'https://example.supabase.co', anonKey: 'x');
  });

  /// A page with one button that runs [open].
  Future<void> page(
      WidgetTester tester, void Function(BuildContext) open) async {
    await tester.pumpWidget(MaterialApp(
      builder: (_, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
              onPressed: () => open(context), child: const Text('open')),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  final send = find.widgetWithText(FilledButton, 'إرسال التقييم');
  bool enabled(WidgetTester t) => t.widget<FilledButton>(send).enabled;

  testWidgets('stars are needed, the opinion is optional', (tester) async {
    (int, String?)? sent;
    int? result;
    await page(tester, (context) async {
      result = await showCourseRatingSheet(context,
          dark: false,
          load: () async => const MyCourseReview(),
          save: (stars, comment) async => sent = (stars, comment));
    });
    expect(find.textContaining('اكتب رأيك'), findsOneWidget);
    expect(enabled(tester), isFalse);

    await tester.tap(find.byTooltip('4'));
    await tester.pump();
    expect(enabled(tester), isTrue);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(sent, (4, ''));
    expect(result, 4);
  });

  testWidgets('his earlier rating is shown and can be changed',
      (tester) async {
    (int, String?)? sent;
    await page(
        tester,
        (context) => showCourseRatingSheet(context,
            dark: false,
            load: () async =>
                const MyCourseReview(stars: 3, comment: 'الصوت منخفض'),
            save: (stars, comment) async => sent = (stars, comment)));
    expect(find.byIcon(Icons.star_rounded), findsNWidgets(3));
    expect(find.text('الصوت منخفض'), findsOneWidget);
    await tester.tap(find.byTooltip('5'));
    await tester.enterText(find.byType(TextField), ' تحسّن الصوت ');
    await tester.pump();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(sent, (5, 'تحسّن الصوت'));
  });

  testWidgets('before the SQL is run: stars only', (tester) async {
    (int, String?)? sent;
    await page(
        tester,
        (context) => showCourseRatingSheet(context,
            dark: false,
            load: () async => const MyCourseReview(canComment: false),
            save: (stars, comment) async => sent = (stars, comment)));
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.byTooltip('2'));
    await tester.pump();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(sent, (2, null));
  });

  testWidgets('a failed save keeps what he wrote', (tester) async {
    await page(
        tester,
        (context) => showCourseRatingSheet(context,
            dark: false,
            load: () async => const MyCourseReview(),
            save: (_, __) async =>
                throw const PostgrestException(message: 'لا يوجد اشتراك')));
    await tester.tap(find.byTooltip('4'));
    await tester.enterText(find.byType(TextField), 'شرح واضح');
    await tester.pump();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(find.text('لا يوجد اشتراك'), findsOneWidget);
    expect(find.text('شرح واضح'), findsOneWidget);
    expect(enabled(tester), isTrue);
  });

  testWidgets('the owner reads the opinions', (tester) async {
    await page(
        tester,
        (context) => showCourseReviewsSheet(context,
            dark: false,
            load: () async => [
                  CourseReview.fromJson(const {
                    'stars': 5,
                    'comment': 'شرح ممتاز',
                    'student_name': 'علي',
                    'rated_at': '2026-12-20T10:00:00Z',
                  }),
                  CourseReview.fromJson(const {'stars': 2}),
                ]));
    expect(find.text('آراء الطلاب (2)'), findsOneWidget);
    expect(find.text('شرح ممتاز'), findsOneWidget);
    expect(find.textContaining('علي'), findsOneWidget);
    expect(find.byIcon(Icons.star_rounded), findsNWidgets(7));
  });

  group('the star button of the course page', () {
    const own = 'أنت صاحب الكورس، لا يمكنك التقييم.';

    Future<void> tapStar(WidgetTester tester, String userId) async {
      await tester
          .pumpWidget(courseTestApp(hasAccess: true, userId: userId));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byIcon(Icons.star_outline_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('a subscriber rates', (tester) async {
      await tapStar(tester, 'a-student');
      expect(find.text('قيّم الكورس'), findsOneWidget);
      expect(find.text(own), findsNothing);
    });

    testWidgets('the lecturer is told it is his own course', (tester) async {
      await tapStar(tester, 'l0'); // the lecturer of the test course
      expect(find.text(own), findsOneWidget);
      expect(find.text('قيّم الكورس'), findsNothing);
      expect(find.text('إرسال التقييم'), findsNothing);
      // The fake server answers with an error: it is shown, not lost.
      expect(find.textContaining('تعذّر التحميل'), findsOneWidget);
    });
  });
}
