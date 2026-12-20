import 'package:flutter/material.dart';
import 'package:flutter_app/core/constants/universities.dart';
import 'package:flutter_app/core/models/question.dart';
import 'package:flutter_app/core/providers/app_provider.dart';
import 'package:flutter_app/core/services/cache_service.dart';
import 'package:flutter_app/features/courses/data/courses_repository.dart';
import 'package:flutter_app/features/courses/domain/course_models.dart';
import 'package:flutter_app/features/courses/presentation/widgets/course_practice_page.dart';
import 'package:flutter_app/features/practice/presentation/widgets/question_nav_bar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Question _q(int id) => Question(
      id: id,
      text: 'Question text $id',
      options: ['opt-a-$id', 'opt-b-$id'],
      correct: 1,
      explanation: 'because $id',
      subject: 'Subj',
      topic: 'T',
      subTopic: 'S',
      ref: 'A',
    );

void main() {
  const mosul = 'كلية طب الموصل';
  const baghdad = 'كلية طب بغداد';

  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService().initialize();
    await Supabase.initialize(url: 'https://example.supabase.co', anonKey: 'x');
  });

  group('questions of the course universities', () {
    test('university rule', () {
      expect(fitsUniversities(mosul, const [mosul]), isTrue);
      expect(fitsUniversities(baghdad, const [mosul]), isFalse);
      expect(fitsUniversities('$baghdad، $mosul', const [mosul]), isTrue);
      expect(fitsUniversities(baghdad, const [mosul, baghdad]), isTrue);
      // No university on the question, or on the course: no filter.
      expect(fitsUniversities(null, const [mosul]), isTrue);
      expect(fitsUniversities('  ', const [mosul]), isTrue);
      expect(fitsUniversities(baghdad, const []), isTrue);
    });

    test('subject count', () {
      final subject = <String, dynamic>{
        'university': null,
        'total_questions': 100,
        'stage_question_counts': {
          '$mosul|المرحلة الخامسة': 30,
          '$baghdad|المرحلة الخامسة': 60,
          '|المرحلة الخامسة': 10,
        },
      };
      int count(List<String> u) => CoursesRepository.subjectCountFor(subject, u);
      expect(count(const [mosul]), 40);
      expect(count(const [baghdad]), 70);
      expect(count(const [mosul, baghdad]), 100);
      expect(
          CoursesRepository.subjectCountFor(
              {...subject, 'university': baghdad}, const [mosul]),
          0);
      expect(
          CoursesRepository.subjectCountFor(
              {'total_questions': 7, 'stage_question_counts': {}},
              const [mosul]),
          7);
    });
  });

  testWidgets('MCQ page in the PDF: next right, previous left, list',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const item = CourseItem(
      id: 'i1',
      courseId: 'c1',
      folderId: null,
      slideId: 's1',
      title: 'Lecture',
      orderIndex: 0,
      isFreePreview: false,
      isHidden: false,
      pdfPath: '',
      stationId: '',
      links: [],
    );
    await tester.pumpWidget(ChangeNotifierProvider(
      create: (_) => AppProvider(),
      child: MaterialApp(
        // The PDF screen around the card is left to right.
        home: Directionality(
          textDirection: TextDirection.ltr,
          child: Scaffold(
            body: CoursePracticeCard(
              item: item,
              width: 420,
              height: 800,
              initialQuestions: [_q(1), _q(2), _q(3)],
            ),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 400));

    final next = find.text('التالي');
    final prev = find.text('السابق');
    double x(Finder f) => tester.getCenter(f).dx;
    expect(x(next), greaterThan(x(find.text('1 من 3'))));
    expect(x(prev), lessThan(x(find.text('1 من 3'))));

    // The arrows point outwards: "التالي >" and "< السابق". The icon
    // mirrors itself right to left, so chevron_left is drawn as ">".
    final bar = find.byType(QuestionNavBar);
    final nextArrow =
        find.descendant(of: bar, matching: find.byIcon(Icons.chevron_left));
    final prevArrow =
        find.descendant(of: bar, matching: find.byIcon(Icons.chevron_right));
    expect(x(nextArrow), greaterThan(x(next)));
    expect(x(prevArrow), lessThan(x(prev)));
    expect(Directionality.of(tester.element(nextArrow)), TextDirection.rtl);
    expect(Icons.chevron_left.matchTextDirection, isTrue);

    await tester.tap(next);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('2 من 3'), findsOneWidget);

    await tester.tap(prev);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('1 من 3'), findsOneWidget);

    // The pill opens the same list as in the bank.
    await tester.tap(find.text('1 من 3'));
    await tester.pumpAndSettle();
    expect(find.text('جميع الأسئلة (3)'), findsOneWidget);
    await tester.tap(find.text('Question text 3'));
    await tester.pumpAndSettle();
    expect(find.text('3 من 3'), findsOneWidget);
  });
}
