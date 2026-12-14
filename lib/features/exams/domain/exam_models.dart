import 'dart:math';

/// One practice exam of one student. Exam answers live here only: they never
/// touch the normal practice progress (isSolved / userAnswer / leaderboard).
class ExamSession {
  static const String statusInProgress = 'in_progress';
  static const String statusFinished = 'finished';

  final String id;
  final String userId;
  final String subject;
  final List<int> questionIds;
  final int durationSeconds;
  final DateTime startedAt;
  final Map<String, dynamic> config;

  /// questionId -> selected option index (0-based). Missing = unanswered.
  final Map<int, int> answers;

  /// Questions the student marked "غير مؤكد".
  final Set<int> flagged;

  String status;
  DateTime? finishedAt;
  int? score;

  /// Finished exam already stored on the server.
  bool synced;

  ExamSession({
    required this.id,
    required this.userId,
    required this.subject,
    required this.questionIds,
    required this.durationSeconds,
    required this.startedAt,
    Map<String, dynamic>? config,
    Map<int, int>? answers,
    Set<int>? flagged,
    this.status = statusInProgress,
    this.finishedAt,
    this.score,
    this.synced = false,
  })  : config = config ?? <String, dynamic>{},
        answers = answers ?? <int, int>{},
        flagged = flagged ?? <int>{};

  /// The student's own title for the exam, or the default.
  /// Stored inside [config], so no database change is needed.
  static const String defaultName = 'اختبار';
  String get name {
    final v = config['name'];
    final t = v is String ? v.trim() : '';
    return t.isEmpty ? defaultName : t;
  }

  int get total => questionIds.length;
  bool get isFinished => status == statusFinished;
  bool get needsSync => isFinished && !synced;
  int get answeredCount =>
      questionIds.where((id) => answers.containsKey(id)).length;

  DateTime get deadline => startedAt.add(Duration(seconds: durationSeconds));

  int remainingSeconds([DateTime? now]) {
    final left = deadline.difference(now ?? DateTime.now()).inSeconds;
    return left < 0 ? 0 : left;
  }

  /// Seconds the student actually spent (finished exams only).
  int get usedSeconds {
    final end = finishedAt;
    if (end == null) return 0;
    final used = end.difference(startedAt).inSeconds;
    if (used < 0) return 0;
    return used > durationSeconds ? durationSeconds : used;
  }

  double get percent => (total == 0 || score == null) ? 0 : score! * 100 / total;

  Map<String, dynamic> toJson({bool includeLocal = true}) => {
        'id': id,
        'user_id': userId,
        'subject': subject,
        'question_ids': questionIds,
        'answers': answers.map((k, v) => MapEntry(k.toString(), v)),
        'flagged': flagged.toList(),
        'duration_seconds': durationSeconds,
        'started_at': startedAt.toUtc().toIso8601String(),
        'finished_at': finishedAt?.toUtc().toIso8601String(),
        'status': status,
        'score': score,
        'total': total,
        'config': config,
        if (includeLocal) 'synced': synced,
      };

  factory ExamSession.fromJson(Map<String, dynamic> json,
      {bool synced = false}) {
    int? asInt(dynamic v) =>
        v is int ? v : (v is num ? v.toInt() : int.tryParse('$v'));

    final answers = <int, int>{};
    final rawAnswers = json['answers'];
    if (rawAnswers is Map) {
      rawAnswers.forEach((k, v) {
        final q = asInt(k);
        final a = asInt(v);
        if (q != null && a != null) answers[q] = a;
      });
    }

    return ExamSession(
      id: json['id'].toString(),
      userId: json['user_id']?.toString() ?? '',
      subject: json['subject']?.toString() ?? '',
      questionIds: ((json['question_ids'] as List?) ?? const [])
          .map(asInt)
          .whereType<int>()
          .toList(),
      durationSeconds: asInt(json['duration_seconds']) ?? 0,
      startedAt:
          DateTime.tryParse('${json['started_at']}')?.toLocal() ?? DateTime.now(),
      config: json['config'] is Map
          ? Map<String, dynamic>.from(json['config'] as Map)
          : <String, dynamic>{},
      answers: answers,
      flagged: ((json['flagged'] as List?) ?? const [])
          .map(asInt)
          .whereType<int>()
          .toSet(),
      status: json['status']?.toString() == statusFinished
          ? statusFinished
          : statusInProgress,
      finishedAt: json['finished_at'] == null
          ? null
          : DateTime.tryParse('${json['finished_at']}')?.toLocal(),
      score: asInt(json['score']),
      synced: json.containsKey('synced') ? json['synced'] == true : synced,
    );
  }

  /// Random v4 uuid generated on the device, so an exam created offline gets
  /// its final id immediately and the later upload is a plain upsert.
  static String newId() {
    final rnd = Random.secure();
    final b = List<int>.generate(16, (_) => rnd.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String hex(int from, int to) => b
        .sublist(from, to)
        .map((e) => e.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }
}
