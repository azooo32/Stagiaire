import 'dart:math';

import 'package:flutter_app/core/models/question.dart';
import 'package:flutter_app/features/exams/domain/exam_models.dart';
import 'package:flutter_app/features/exams/domain/exam_picker.dart';
import 'package:flutter_test/flutter_test.dart';

Question _q(int id, String topic) => Question(
      id: id,
      text: 'q$id',
      options: const ['a', 'b', 'c', 'd'],
      correct: 0,
      explanation: '',
      subject: 's',
      topic: topic,
    );

ExamSession _exam(List<int> ids, DateTime at,
        {Map<int, int>? answers, bool finished = true}) =>
    ExamSession(
      id: '${at.millisecondsSinceEpoch}',
      userId: 'u',
      subject: 's',
      questionIds: ids,
      durationSeconds: 600,
      startedAt: at,
      answers: answers,
      status: finished
          ? ExamSession.statusFinished
          : ExamSession.statusInProgress,
    );

String _topic(Question q) => q.topic!;

void main() {
  // Topic A: 60 questions, B: 30, C: 9, D: 1.
  final pool = [
    for (var i = 0; i < 60; i++) _q(i, 'A'),
    for (var i = 60; i < 90; i++) _q(i, 'B'),
    for (var i = 90; i < 99; i++) _q(i, 'C'),
    _q(99, 'D'),
  ];

  Map<String, int> perTopic(List<Question> qs) {
    final m = <String, int>{};
    for (final q in qs) {
      m[q.topic!] = (m[q.topic!] ?? 0) + 1;
    }
    return m;
  }

  test('balanced: follows sizes, every topic present, no duplicates', () {
    for (var seed = 0; seed < 50; seed++) {
      final got = ExamPicker.pick(
          pool: pool,
          count: 20,
          history: const [],
          topicOf: _topic,
          random: Random(seed));
      expect(got.length, 20);
      expect(got.map((q) => q.id).toSet().length, 20);
      final m = perTopic(got);
      expect(m.keys.toSet(), {'A', 'B', 'C', 'D'});
      expect(m['D'], 1);
      expect(m['A']! >= 10 && m['A']! <= 12, isTrue, reason: '$m');
      expect(m['B']! >= 5 && m['B']! <= 7, isTrue, reason: '$m');
    }
  });

  test('allocate never exceeds topic size and sums to n', () {
    final rnd = Random(1);
    for (var n = 1; n <= 100; n++) {
      final q = ExamPicker.allocate({'A': 60, 'B': 30, 'C': 9, 'D': 1}, n, rnd);
      expect(q.values.fold<int>(0, (a, b) => a + b), n);
      expect(q['D']! <= 1 && q['C']! <= 9, isTrue);
    }
  });

  test('fewer repeats: unseen questions come first', () {
    final t0 = DateTime(2026, 1, 1);
    // The first exam used 80 of the 100 questions.
    final history = [_exam([for (var i = 0; i < 80; i++) i], t0)];
    final got = ExamPicker.pick(
        pool: [for (var i = 0; i < 100; i++) _q(i, 'A')],
        count: 20,
        history: history,
        topicOf: _topic,
        random: Random(3));
    expect(got.every((q) => q.id >= 80), isTrue);
  });

  test('fewer repeats: when all were used, the oldest come first', () {
    final t0 = DateTime(2026, 1, 1);
    final history = [
      _exam([for (var i = 0; i < 10; i++) i], t0),
      _exam([for (var i = 10; i < 20; i++) i], t0.add(const Duration(days: 1))),
    ];
    final got = ExamPicker.pick(
        pool: [for (var i = 0; i < 20; i++) _q(i, 'A')],
        count: 10,
        history: history,
        topicOf: _topic,
        random: Random(4));
    expect(got.every((q) => q.id < 10), isTrue);
  });

  test('mistakes: latest result counts, wrong and empty first', () {
    final t0 = DateTime(2026, 1, 1);
    final history = [
      // 1 wrong, 2 empty, 3 wrong then later right.
      _exam([1, 2, 3], t0, answers: {1: 2, 3: 1}),
      _exam([3], t0.add(const Duration(days: 1)), answers: {3: 0}),
      // Unfinished exams never count as mistakes.
      _exam([4], t0.add(const Duration(days: 2)),
          answers: {4: 3}, finished: false),
    ];
    expect(ExamPicker.latestMistakes(history, pool), {1, 2});

    final got = ExamPicker.pick(
        pool: pool,
        count: 10,
        history: history,
        topicOf: _topic,
        focusMistakes: true,
        random: Random(5));
    final ids = got.map((q) => q.id).toSet();
    expect(ids.containsAll({1, 2}), isTrue);
    expect(got.length, 10);
  });
}
