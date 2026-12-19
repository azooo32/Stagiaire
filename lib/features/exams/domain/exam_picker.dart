import 'dart:math';

import '../../../core/models/question.dart';
import 'exam_models.dart';

/// Chooses the questions of a new exam from the questions that match the
/// student's sources and topics ([pool]):
///
/// 1. Balanced by topic: every topic gets a share that follows its size, and
///    every topic gets at least one question when the count allows it. So a
///    small topic is never left out and a big one cannot fill the exam.
/// 2. Fewer repeats: inside each topic, questions that never came up in the
///    student's earlier exams of this subject come first, then the ones used
///    longest ago.
/// 3. "ركّز على أخطائي" ([focusMistakes]): questions whose latest result in a
///    finished exam was wrong or left empty come first (still balanced by
///    topic); the rest of the exam is filled as above.
///
/// The final order is shuffled. Option order is never changed (choices such
/// as "all of the above" depend on it).
class ExamPicker {
  ExamPicker._();

  static List<Question> pick({
    required List<Question> pool,
    required int count,
    required List<ExamSession> history,
    required String Function(Question) topicOf,
    bool focusMistakes = false,
    Random? random,
  }) {
    final rnd = random ?? Random();
    final n = min(count, pool.length);
    if (n <= 0) return [];

    final rank = _rankByLastUse(pool, history, rnd);
    final List<Question> chosen;
    final mistakes =
        focusMistakes ? latestMistakes(history, pool) : const <int>{};
    if (mistakes.isNotEmpty) {
      final wrong = pool.where((q) => mistakes.contains(q.id)).toList();
      if (wrong.length >= n) {
        chosen = _balanced(wrong, n, topicOf, rank, rnd);
      } else {
        final rest = pool.where((q) => !mistakes.contains(q.id)).toList();
        chosen = [
          ...wrong,
          ..._balanced(rest, n - wrong.length, topicOf, rank, rnd),
        ];
      }
    } else {
      chosen = _balanced(pool, n, topicOf, rank, rnd);
    }
    return chosen..shuffle(rnd);
  }

  /// Ids of [questions] whose latest answer in a finished exam was wrong or
  /// empty. A later correct answer clears the mistake.
  static Set<int> latestMistakes(
      List<ExamSession> history, List<Question> questions) {
    final correctOf = {for (final q in questions) q.id: q.correct};
    final finished = history.where((e) => e.isFinished).toList()
      ..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    final wrong = <int, bool>{};
    for (final exam in finished) {
      for (final id in exam.questionIds) {
        final correct = correctOf[id];
        if (correct == null) continue;
        wrong[id] = exam.answers[id] != correct;
      }
    }
    return {
      for (final e in wrong.entries)
        if (e.value) e.key
    };
  }

  /// Sort key per question id: never used first, then used longest ago.
  /// Ties are broken at random so equal questions do not always win.
  static Map<int, double> _rankByLastUse(
      List<Question> pool, List<ExamSession> history, Random rnd) {
    final ordered = [...history]
      ..sort((a, b) => a.startedAt.compareTo(b.startedAt));
    final lastUsed = <int, int>{};
    for (var i = 0; i < ordered.length; i++) {
      for (final id in ordered[i].questionIds) {
        lastUsed[id] = i;
      }
    }
    // Keys: unseen in [-1, -0.5), exam i in [i, i + 0.5).
    return {
      for (final q in pool) q.id: (lastUsed[q.id] ?? -1) + rnd.nextDouble() / 2,
    };
  }

  /// [n] questions of [cands], shared between topics by [allocate], the best
  /// ranked first inside each topic.
  static List<Question> _balanced(List<Question> cands, int n,
      String Function(Question) topicOf, Map<int, double> rank, Random rnd) {
    if (n <= 0 || cands.isEmpty) return [];
    final groups = <String, List<Question>>{};
    for (final q in cands) {
      groups.putIfAbsent(topicOf(q), () => []).add(q);
    }
    for (final g in groups.values) {
      g.sort((a, b) => rank[a.id]!.compareTo(rank[b.id]!));
    }
    final quota = allocate(
        {for (final e in groups.entries) e.key: e.value.length}, n, rnd);
    return [
      for (final e in groups.entries) ...e.value.take(quota[e.key] ?? 0),
    ];
  }

  /// How many questions each topic gets out of [n]. Every topic gets one
  /// when [n] is at least the number of topics; the rest follows the sizes
  /// (largest remainder), never more than a topic has. Ties are random.
  static Map<String, int> allocate(
      Map<String, int> sizes, int n, Random rnd) {
    final keys = sizes.keys.where((k) => sizes[k]! > 0).toList()..shuffle(rnd);
    final quota = {for (final k in keys) k: 0};
    final total = keys.fold<int>(0, (s, k) => s + sizes[k]!);
    var left = min(n, total);
    if (left >= keys.length) {
      for (final k in keys) {
        quota[k] = 1;
      }
      left -= keys.length;
    }
    final tie = {for (final k in keys) k: rnd.nextDouble()};
    while (left > 0) {
      final open = keys.where((k) => quota[k]! < sizes[k]!).toList();
      if (open.isEmpty) break;
      final room = open.fold<int>(0, (s, k) => s + sizes[k]! - quota[k]!);
      final share = {
        for (final k in open) k: left * (sizes[k]! - quota[k]!) / room,
      };
      var given = 0;
      for (final k in open) {
        final g = share[k]!.floor();
        quota[k] = quota[k]! + g;
        given += g;
      }
      left -= given;
      if (left > 0 && given == 0) {
        double frac(String k) => share[k]! - share[k]!.floor();
        open.sort((a, b) {
          final c = frac(b).compareTo(frac(a));
          return c != 0 ? c : tie[a]!.compareTo(tie[b]!);
        });
        for (final k in open.take(left)) {
          quota[k] = quota[k]! + 1;
        }
        left = 0;
      }
    }
    return quota;
  }
}
