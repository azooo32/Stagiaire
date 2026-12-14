import 'dart:io';
import 'dart:math';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';

/// Files of theory courses live in the PRIVATE bucket `course-pdfs`.
///
/// The database stores a storage path, never a URL:
///   <course_id>/<file_id>.pdf                    lecture PDF
///   <course_id>/lectures/<slide_id>/<ms>.m4a     lecturer's voice recording
///   <course_id>/cover.<ext>                      cover image
/// A path opens nothing by itself. To read a file the app asks for a signed
/// URL that lives 5 minutes; Supabase checks course access before issuing it.
class CourseStorage {
  CourseStorage._();

  static const String bucket = 'course-pdfs';
  static const int signedUrlSeconds = 300;

  static final RegExp _coursePath = RegExp(r'^[0-9a-fA-F-]{36}/');

  static SupabaseClient get _db => SupabaseService().client;

  /// True for a course storage path. Local files start with '/', web
  /// addresses with 'http', so neither matches.
  static bool isCoursePath(String? value) =>
      value != null && _coursePath.hasMatch(value.trim());

  static String? courseIdOf(String? path) {
    if (!isCoursePath(path)) return null;
    return path!.trim().split('/').first;
  }

  /// A course path becomes a 5-minute signed URL; anything else is returned
  /// unchanged, so callers can pass old public URLs and local paths too.
  static Future<String> resolveReadUrl(String urlOrPath) async {
    final value = urlOrPath.trim();
    if (!isCoursePath(value)) return value;
    return _db.storage.from(bucket).createSignedUrl(value, signedUrlSeconds);
  }

  /// Uploads a lecture PDF and returns its storage path.
  static Future<String> uploadPdf(String courseId, File file) async {
    final path = '$courseId/${newUuidV4()}.pdf';
    await _db.storage.from(bucket).upload(
          path,
          file,
          fileOptions: const FileOptions(
            contentType: 'application/pdf',
            upsert: false,
          ),
        );
    return path;
  }

  /// Uploads a lecturer's voice recording for one PDF.
  static Future<String> uploadLectureAudio({
    required String courseId,
    required String slideId,
    required File file,
  }) async {
    final path =
        '$courseId/lectures/$slideId/${DateTime.now().millisecondsSinceEpoch}.m4a';
    await _db.storage.from(bucket).upload(
          path,
          file,
          fileOptions: const FileOptions(contentType: 'audio/mp4', upsert: false),
        );
    return path;
  }

  /// Uploads (or replaces) the course cover image.
  static Future<String> uploadCover(String courseId, File file) async {
    final lower = file.path.toLowerCase();
    final ext = lower.endsWith('.png')
        ? 'png'
        : lower.endsWith('.webp')
            ? 'webp'
            : 'jpg';
    final type = ext == 'jpg' ? 'image/jpeg' : 'image/$ext';
    final path = '$courseId/cover.$ext';
    await _db.storage.from(bucket).upload(
          path,
          file,
          fileOptions: FileOptions(contentType: type, upsert: true),
        );
    return path;
  }

  /// Best effort: a file left behind costs storage, never correctness.
  static Future<void> removePaths(Iterable<String> paths) async {
    final list = paths.where(isCoursePath).map((p) => p.trim()).toList();
    if (list.isEmpty) return;
    try {
      await _db.storage.from(bucket).remove(list);
    } catch (_) {}
  }

  /// Removes every recording file of one PDF (folder `lectures/<slide_id>`).
  static Future<void> removeLectureAudios(String courseId, String slideId) async {
    try {
      final folder = '$courseId/lectures/$slideId';
      final files = await _db.storage.from(bucket).list(path: folder);
      await removePaths(files.map((f) => '$folder/${f.name}'));
    } catch (_) {}
  }
}

/// Random UUID v4 (no extra package needed).
String newUuidV4() {
  final rnd = Random.secure();
  final b = List<int>.generate(16, (_) => rnd.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}
