import 'package:flutter/material.dart';
import 'package:flutter_app/core/models/question.dart';
import 'package:flutter_app/core/providers/app_provider.dart';
import 'package:flutter_app/core/services/cache_service.dart';
import 'package:flutter_app/core/utils/first_word_direction.dart';
import 'package:flutter_app/features/courses/domain/course_models.dart';
import 'package:flutter_app/features/courses/presentation/widgets/course_practice_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Widget directionTestCard(String question, String explanation) {
  final q = Question(
    id: 1,
    text: question,
    options: ['خيار أول', 'Second option'],
    correct: 1,
    explanation: explanation,
    subject: 'Subj',
    topic: 'T',
    subTopic: 'S',
    ref: 'A',
  )
    ..isSolved = true
    ..userAnswer = 1;
  return ChangeNotifierProvider(
    create: (_) => AppProvider(),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: CoursePracticeCard(
          item: const CourseItem(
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
          ),
          width: 420,
          height: 800,
          initialQuestions: [q],
        ),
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

  test('the first word decides', () {
    const rtl = TextDirection.rtl, ltr = TextDirection.ltr;
    expect(firstWordDirection('ما هو علاج Asthma؟'), rtl);
    expect(firstWordDirection('1. ما هو العلاج'), rtl);
    expect(firstWordDirection('• **السبب** is iron'), rtl);
    expect(firstWordDirection('Asthma هو مرض'), ltr);
    expect(firstWordDirection('(A) 25 years old'), ltr);
    expect(firstWordDirection('β-blocker هو الأفضل'), ltr);
    expect(firstWordDirection('12.5 %'), ltr);
    expect(firstWordDirection(''), ltr);
  });

  Future<void> show(WidgetTester tester, String q, String e) async {
    await tester.binding.setSurfaceSize(const Size(420, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(directionTestCard(q, e));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// The paragraph that holds [text], and where its line is drawn.
  RichText line(WidgetTester tester, String text) => tester.widget(find
      .byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains(text))
      .first);
  Rect box(WidgetTester tester, String text) => tester.getRect(find
      .byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText().contains(text))
      .first);

  testWidgets('Arabic question and lines from the right, English from the left',
      (tester) async {
    await show(
        tester,
        'ما هو السبب؟',
        'Answer:\nالجواب هو الثاني\nBecause of iron\n'
            'Other options:\nالأول → خطأ\nThird → wrong');
    expect(line(tester, 'ما هو السبب').textDirection, TextDirection.rtl);
    expect(line(tester, 'الجواب هو').textDirection, TextDirection.rtl);
    expect(line(tester, 'Because of').textDirection, TextDirection.ltr);
    // An Arabic line is as wide as the card, so it starts at its right edge.
    expect(box(tester, 'الجواب هو').right,
        greaterThan(box(tester, 'Because of').left + 340));
    // The arrow follows the line.
    expect(line(tester, 'الأول').text.toPlainText(), contains('←'));
    expect(line(tester, 'Third').text.toPlainText(), contains('→'));
    // Options stay as they were, Arabic or not.
    final option = find.text('خيار أول');
    expect(tester.widget<Text>(option).textDirection, isNull);
    expect(Directionality.of(tester.element(option)), TextDirection.ltr);
  });

  testWidgets('an English question with Arabic inside stays from the left',
      (tester) async {
    await show(tester, 'Asthma هو مرض', 'ok');
    expect(line(tester, 'Asthma').textDirection, TextDirection.ltr);
  });
}
