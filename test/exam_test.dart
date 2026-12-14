import 'package:flutter/material.dart';
import 'package:flutter_app/core/models/question.dart';
import 'package:flutter_app/core/providers/app_provider.dart';
import 'package:flutter_app/core/services/cache_service.dart';
import 'package:flutter_app/features/exams/data/exam_repository.dart';
import 'package:flutter_app/features/exams/domain/exam_models.dart';
import 'package:flutter_app/features/exams/presentation/screens/exam_screen.dart';
import 'package:flutter_app/features/exams/presentation/screens/exam_setup_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Question q(int id, {String ref = 'A', String topic = 'T1', String sub = 'S1'}) =>
    Question(
      id: id,
      text: 'Question text $id',
      options: ['opt-a-$id', 'opt-b-$id', 'opt-c-$id'],
      correct: 1,
      explanation: 'because $id',
      subject: 'Subj',
      topic: topic,
      subTopic: sub,
      ref: ref,
    );

Widget host(Widget child) => ChangeNotifierProvider(
      create: (_) => AppProvider(),
      child: MaterialApp(home: child),
    );

void main() {
  test('exam name defaults to اختبار and keeps a custom name', () {
    final a = ExamSession(
        id: ExamSession.newId(),
        userId: 'u',
        subject: 's',
        questionIds: [1],
        durationSeconds: 60,
        startedAt: DateTime.now());
    expect(a.name, 'اختبار');
    a.config['name'] = '  نصف الفصل ';
    expect(a.name, 'نصف الفصل');
    a.config['name'] = '   ';
    expect(a.name, 'اختبار');
    final b = ExamSession.fromJson(a.toJson(), synced: true);
    expect(b.name, 'اختبار');
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService().initialize();
    await Supabase.initialize(url: 'https://example.supabase.co', anonKey: 'x');
  });

  test('delete removes the exam from the device', () async {
    final repo = ExamRepository();
    ExamSession make(String subject) => ExamSession(
          id: ExamSession.newId(),
          userId: repo.userId,
          subject: subject,
          questionIds: [1, 2],
          durationSeconds: 60,
          startedAt: DateTime.now(),
        );
    final keep = make('DelSubj');
    final gone = make('DelSubj');
    await repo.save(keep);
    await repo.save(gone);
    expect(repo.listForSubject('DelSubj').length, 2);
    await repo.delete(gone);
    final left = repo.listForSubject('DelSubj');
    expect(left.length, 1);
    expect(left.first.id, keep.id);
  });

  test('model round trip + uuid', () {
    final e = ExamSession(
      id: ExamSession.newId(),
      userId: 'u',
      subject: 'S',
      questionIds: [3, 1, 2],
      durationSeconds: 600,
      startedAt: DateTime.now(),
      answers: {3: 2},
      flagged: {1},
    );
    final back = ExamSession.fromJson(e.toJson());
    expect(back.questionIds, [3, 1, 2]);
    expect(back.answers, {3: 2});
    expect(back.flagged, {1});
    expect(back.synced, false);
    expect(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
        .hasMatch(e.id), true);
    // remote row (no synced key) -> synced param used
    final remote = ExamSession.fromJson(e.toJson(includeLocal: false), synced: true);
    expect(remote.synced, true);
  });

  for (final size in [const Size(900, 700), const Size(400, 800)]) {
    testWidgets('take exam, finish, score, review @${size.width}', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final qs = [q(1), q(2), q(3)];
      final exam = ExamSession(
        id: ExamSession.newId(),
        userId: 'local',
        subject: 'Subj',
        questionIds: [1, 2, 3],
        durationSeconds: 600,
        startedAt: DateTime.now(),
      );

      await tester.pumpWidget(host(ExamScreen(exam: exam, questions: qs)));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Question #1'), findsOneWidget);
      // no correct-answer / explanation leak while taking
      expect(find.text('Explanation'), findsNothing);

      await tester.tap(find.text('opt-b-1')); // correct
      await tester.pump();
      expect(exam.answers[1], 1);

      await tester.tap(find.text('غير مؤكد').last);
      await tester.pump();
      expect(exam.flagged, {1});

      await tester.tap(find.text('Next'));
      await tester.pump();
      expect(find.text('Question #2'), findsOneWidget);
      await tester.tap(find.text('opt-a-2')); // wrong
      await tester.pump();
      // tap again clears
      await tester.tap(find.text('opt-a-2'));
      await tester.pump();
      expect(exam.answers.containsKey(2), false);

      await tester.tap(find.text('Next'));
      await tester.pump();
      expect(find.text('Next'), findsNothing);
      expect(find.text('Finish'), findsWidgets);
      await tester.tap(find.text('Finish').first);
      await tester.pumpAndSettle();
      expect(find.text('إنهاء الاختبار؟'), findsOneWidget);
      expect(find.textContaining('غير المحلولة: 2'), findsOneWidget);
      await tester.tap(find.text('إنهاء'));
      await tester.pumpAndSettle();

      expect(find.text('نتيجة الاختبار'), findsOneWidget);
      expect(find.text('1 / 3'), findsOneWidget);
      expect(find.text('33%'), findsOneWidget);
      expect(exam.isFinished, true);
      expect(exam.needsSync, true);

      final stored = ExamRepository().listForSubject('Subj');
      expect(stored.any((e) => e.id == exam.id && e.isFinished && e.score == 1), true);

      await tester.ensureVisible(find.text('مراجعة الأجوبة'));
      await tester.tap(find.text('مراجعة الأجوبة'));
      await tester.pumpAndSettle();
      expect(find.text('Correct'), findsOneWidget);
      expect(find.text('Explanation'), findsOneWidget);
      expect(find.text('because 1'), findsOneWidget);
    });
  }

  testWidgets('time up auto finishes', (tester) async {
    final qs = [q(1), q(2)];
    final exam = ExamSession(
      id: ExamSession.newId(),
      userId: 'local',
      subject: 'Subj2',
      questionIds: [1, 2],
      durationSeconds: 60,
      startedAt: DateTime.now().subtract(const Duration(seconds: 120)),
      answers: {1: 1},
    );
    await tester.pumpWidget(host(ExamScreen(exam: exam, questions: qs)));
    await tester.pumpAndSettle();
    expect(find.text('نتيجة الاختبار'), findsOneWidget);
    expect(find.text('انتهى الوقت وتم تسليم الاختبار تلقائياً'), findsOneWidget);
    expect(exam.score, 1);
    expect(exam.usedSeconds, 60);
  });

  testWidgets('setup screen counts and start button', (tester) async {
    tester.view.physicalSize = const Size(500, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final qs = [
      for (var i = 1; i <= 30; i++)
        q(i, ref: i <= 20 ? 'A' : 'B', topic: i % 2 == 0 ? 'T1' : 'T2', sub: 'S$i'),
    ];
    await tester.pumpWidget(host(ExamSetupScreen(subjectName: 'Subj3', questions: qs)));
    await tester.pump();
    expect(find.text('ابدأ الاختبار  ·  20 سؤال  ·  20 د'), findsOneWidget);
    // deselect source B (10 questions) -> pool 20, still 20
    await tester.tap(find.textContaining('B  ·  10'));
    await tester.pump();
    expect(find.text('ابدأ الاختبار  ·  20 سؤال  ·  20 د'), findsOneWidget);
    // deselect source A as well -> nothing to start
    await tester.tap(find.textContaining('A  ·  20'));
    await tester.pump();
    expect(find.text('ابدأ الاختبار'), findsOneWidget);
    expect(find.text('اختر مصدراً واحداً على الأقل'), findsOneWidget);
    // let the pending connectivity check timer finish
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 4)));
    await tester.pump();
  });

  testWidgets('start creates a saved in-progress exam and opens it', (tester) async {
    tester.view.physicalSize = const Size(500, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final qs = [for (var i = 1; i <= 8; i++) q(i)];
    await tester.pumpWidget(host(ExamSetupScreen(subjectName: 'Subj4', questions: qs)));
    await tester.pump();
    expect(find.text('ابدأ الاختبار  ·  8 سؤال  ·  10 د'), findsOneWidget);
    await tester.tap(find.text('ابدأ الاختبار  ·  8 سؤال  ·  10 د'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 5)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Question #1'), findsOneWidget);
    final saved = ExamRepository().listForSubject('Subj4');
    expect(saved.length, 1);
    expect(saved.first.total, 8);
    expect(saved.first.durationSeconds, 600);
    expect(saved.first.isFinished, false);
    expect(saved.first.questionIds.toSet().length, 8);
  });
}
