import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:supabase_flutter/supabase_flutter.dart'
    show PostgrestException;

import '../../../core/services/cache_service.dart';
import '../../../core/services/supabase_service.dart';
import '../domain/exam_models.dart';

/// Local-first storage for student exams.
///
/// Every change is written to the device first (SharedPreferences through
/// [CacheService]); the server copy is only a backup / multi-device view.
/// A finished exam waits in the local store with `synced == false` until
/// [syncPending] uploads it. AppProvider.syncPendingChanges calls that on app
/// start, on resume and every 30 seconds, so nothing needs to be opened.
class ExamRepository {
  ExamRepository._();
  static final ExamRepository _instance = ExamRepository._();
  factory ExamRepository() => _instance;

  final CacheService _cache = CacheService();
  final SupabaseService _supabase = SupabaseService();

  static const Duration _forever = Duration(days: 36500);
  static const String _table = 'user_exams';

  String get userId => _supabase.currentUser?.id ?? 'local';

  /// Bumps after every change to the local store, so open screens refresh.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);

  String _storeKey(String uid) => 'user_exams_v1_$uid';

  // ── Local store ─────────────────────────────────────────────────────────

  Map<String, dynamic> _readAll(String uid) {
    final raw = _cache.getCacheAllowExpired(_storeKey(uid));
    return raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
  }

  Future<void> _writeAll(String uid, Map<String, dynamic> all) async {
    await _cache.setCache(_storeKey(uid), all, _forever);
    changes.value++;
  }

  /// Exams of the current student for [subject], newest first.
  List<ExamSession> listForSubject(String subject) {
    final all = _readAll(userId);
    final list = <ExamSession>[];
    for (final value in all.values) {
      if (value is! Map) continue;
      try {
        final exam = ExamSession.fromJson(Map<String, dynamic>.from(value));
        if (exam.subject == subject) list.add(exam);
      } catch (_) {}
    }
    list.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return list;
  }

  // Ids deleted on this device whose server copy is not deleted yet. They are
  // also hidden from refreshFromServer so a deleted exam never comes back.
  String _deletedKey(String uid) => 'user_exams_deleted_v1_$uid';

  Set<String> _readDeleted(String uid) {
    final raw = _cache.getCacheAllowExpired(_deletedKey(uid));
    return raw is List ? raw.map((e) => e.toString()).toSet() : <String>{};
  }

  Future<void> _writeDeleted(String uid, Set<String> ids) =>
      _cache.setCache(_deletedKey(uid), ids.toList(), _forever);

  /// Deletes an exam from the device at once, and from the server as soon as
  /// the device is online (automatically, nothing to open).
  Future<void> delete(ExamSession exam) async {
    final uid = exam.userId.isEmpty ? userId : exam.userId;
    final all = _readAll(uid);
    all.remove(exam.id);
    final deleted = _readDeleted(uid)..add(exam.id);
    await _writeDeleted(uid, deleted);
    await _writeAll(uid, all);
    unawaited(syncPending());
  }

  /// Writes [exam] to the device. A finished exam is queued for upload.
  Future<void> save(ExamSession exam) async {
    final uid = exam.userId.isEmpty ? userId : exam.userId;
    final all = _readAll(uid);
    all[exam.id] = exam.toJson();
    await _writeAll(uid, all);
  }

  // ── Server sync ─────────────────────────────────────────────────────────

  static bool _isSyncing = false;
  static DateTime? _backoffUntil;

  /// Uploads every finished exam that is not on the server yet. Safe to call
  /// often: it returns at once when nothing is queued, and after the server
  /// refuses a request (for example the table is missing) it waits 10 minutes
  /// instead of retrying every 30 seconds.
  Future<void> syncPending() async {
    final user = _supabase.currentUser;
    if (user == null || _isSyncing) return;
    final backoff = _backoffUntil;
    if (backoff != null && DateTime.now().isBefore(backoff)) return;

    final pending = <ExamSession>[];
    for (final value in _readAll(user.id).values) {
      if (value is! Map) continue;
      try {
        final exam = ExamSession.fromJson(Map<String, dynamic>.from(value));
        if (exam.needsSync) pending.add(exam);
      } catch (_) {}
    }
    final toDelete = _readDeleted(user.id);
    if (pending.isEmpty && toDelete.isEmpty) return;

    _isSyncing = true;
    try {
      for (final id in toDelete.toList()) {
        try {
          await _supabase.client
              .from(_table)
              .delete()
              .eq('id', id)
              .eq('user_id', user.id)
              .timeout(const Duration(seconds: 20));
        } catch (e) {
          if (e is PostgrestException) {
            _backoffUntil = DateTime.now().add(const Duration(minutes: 10));
          }
          print('Exam delete sync paused: $e');
          return;
        }
        final left = _readDeleted(user.id)..remove(id);
        await _writeDeleted(user.id, left);
      }
      for (final exam in pending) {
        try {
          await _supabase.client
              .from(_table)
              .upsert(exam.toJson(includeLocal: false), onConflict: 'id')
              .timeout(const Duration(seconds: 20));
        } catch (e) {
          if (e is PostgrestException) {
            _backoffUntil = DateTime.now().add(const Duration(minutes: 10));
          }
          print('Exam sync paused: $e');
          return;
        }
        // Re-read: the student may have changed the store while uploading.
        final all = _readAll(user.id);
        final current = all[exam.id];
        if (current is Map) {
          all[exam.id] = {...Map<String, dynamic>.from(current), 'synced': true};
          await _writeAll(user.id, all);
        }
      }
    } finally {
      _isSyncing = false;
    }
  }

  /// Adds exams stored on the server (made on another device) to the local
  /// list. Local copies always win. Silent when offline.
  Future<void> refreshFromServer(String subject) async {
    final user = _supabase.currentUser;
    if (user == null) return;
    try {
      final rows = await _supabase.client
          .from(_table)
          .select('*')
          .eq('user_id', user.id)
          .eq('subject', subject)
          .order('started_at', ascending: false)
          .limit(100)
          .timeout(const Duration(seconds: 8));
      final all = _readAll(user.id);
      final deleted = _readDeleted(user.id);
      var changed = false;
      for (final row in List<Map<String, dynamic>>.from(rows)) {
        final id = row['id']?.toString();
        if (id == null || all.containsKey(id) || deleted.contains(id)) continue;
        all[id] = ExamSession.fromJson(row, synced: true).toJson();
        changed = true;
      }
      if (changed) await _writeAll(user.id, all);
    } catch (_) {}
  }

  // ── Question images ──────────────────────────────────────────────────────
  // Loaded when the student opens the question, as in practice, and kept in
  // the same cache. An image never blocks an exam: offline, a picture that
  // was never opened before simply does not show.

  static String _imagesKey(int questionId) => 'question_images_$questionId';

  /// Same cache the practice viewer uses, so images opened there are reused.
  List<Map<String, dynamic>>? cachedImages(int questionId) {
    final raw = _cache.getCacheAllowExpired(_imagesKey(questionId));
    if (raw is! List) return null;
    return raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  /// Cached list first; otherwise fetched (when [allowNetwork]) and cached.
  /// getQuestionImages returns an empty list on a network error too, so an
  /// empty answer is cached only when the caller knows the device is online
  /// ([cacheEmpty]); otherwise an offline miss would hide the images later.
  Future<List<Map<String, dynamic>>> imagesFor(int questionId,
      {bool allowNetwork = true, bool cacheEmpty = false}) async {
    final cached = cachedImages(questionId);
    if (cached != null) return cached;
    if (!allowNetwork) return const [];
    try {
      final fetched = await _supabase
          .getQuestionImages(questionId)
          .timeout(const Duration(seconds: 8));
      if (fetched.isNotEmpty || cacheEmpty) {
        await _cache.setCache(_imagesKey(questionId), fetched, _forever);
      }
      return fetched;
    } catch (_) {
      return const [];
    }
  }

  /// Image url out of a `question_image_relations` row (same keys the
  /// practice viewer reads).
  static String extractImageUrl(Map<String, dynamic> record) {
    const keys = [
      'url',
      'image_url',
      'public_url',
      'file_url',
      'signed_url',
      'src',
      'path',
      'file_path',
      'storage_path',
      'image_path',
      'file_name',
      'filename',
    ];

    String normalize(String raw) {
      final value = raw.trim();
      if (value.isEmpty) return '';
      if (value.startsWith('http://') ||
          value.startsWith('https://') ||
          value.startsWith('data:image') ||
          value.startsWith('blob:')) {
        return value;
      }
      var path = value.replaceFirst(RegExp(r'^/+'), '');
      const bucketPrefix = 'question-images/';
      final bucketIndex = path.indexOf(bucketPrefix);
      if (bucketIndex >= 0) {
        path = path.substring(bucketIndex + bucketPrefix.length);
      }
      if (path.isEmpty) return '';
      return SupabaseService()
          .client
          .storage
          .from('question-images')
          .getPublicUrl(path);
    }

    String find(Map<String, dynamic> map) {
      for (final key in keys) {
        final value = map[key]?.toString();
        if (value == null) continue;
        final url = normalize(value);
        if (url.isNotEmpty) return url;
      }
      return '';
    }

    final details = record['question_images'];
    if (details is Map<String, dynamic>) {
      final nested = find(details);
      if (nested.isNotEmpty) return nested;
    }
    return find(record);
  }
}
