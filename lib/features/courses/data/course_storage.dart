import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';

/// Files of theory courses live in the PRIVATE bucket `course-pdfs`.
///
/// The database stores a storage path, never a URL:
///   <course_id>/<file_id>.pdf                    lecture PDF
///   <course_id>/lectures/<slide_id>/<ms>.m4a     lecturer's voice recording
///   <course_id>/cover.<ext>                      cover image (old courses)
///   <course_id>/lecturer.<ext>                   lecturer's photo (old)
/// A path opens nothing by itself. To read a file the app asks for a signed
/// URL that lives 5 minutes; Supabase checks course access before issuing it.
///
/// Covers and lecturer photos are not paid content: since 2026-12-16 they go
/// to the PUBLIC bucket `course-covers`, made small (JPEG) before upload,
/// under a new name each time; the database then holds their public URL.
/// The CDN serves them (cheaper) and the app keeps them on the device.
class CourseStorage {
  CourseStorage._();

  static const String bucket = 'course-pdfs';
  static const String coversBucket = 'course-covers';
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
          fileOptions:
              const FileOptions(contentType: 'audio/mp4', upsert: false),
        );
    return path;
  }

  /// Uploads a new course cover; returns its public URL.
  static Future<String> uploadCover(String courseId, File file) =>
      _uploadPublicImage(courseId, 'cover', file, maxSide: 1200);

  /// Uploads a new lecturer photo (course card); returns its public URL.
  static Future<String> uploadLecturerPhoto(String courseId, File file) =>
      _uploadPublicImage(courseId, 'lecturer', file, maxSide: 480);

  /// True for a picture in the public covers bucket.
  static bool isPublicCover(String? value) =>
      value != null && value.contains('/object/public/$coversBucket/');

  /// Reads a course file with the user's session (same access rules as a
  /// signed URL). Used for small images, which are then kept in memory.
  static Future<Uint8List> download(String path) =>
      _db.storage.from(bucket).download(path.trim());

  /// The picture made small, as JPEG, then uploaded to the public bucket
  /// under a new name (`cover-<ms>.jpg`): devices and the CDN may keep a
  /// file forever, since a changed picture is a different file.
  static Future<String> _uploadPublicImage(
      String courseId, String name, File file,
      {required int maxSide}) async {
    final bytes = await compute(smallJpeg, (await file.readAsBytes(), maxSide));
    final path = '$courseId/$name-${DateTime.now().millisecondsSinceEpoch}.jpg';
    await _db.storage.from(coversBucket).uploadBinary(
          path,
          bytes,
          fileOptions: const FileOptions(
            contentType: 'image/jpeg',
            cacheControl: '31536000',
            upsert: false,
          ),
        );
    return _db.storage.from(coversBucket).getPublicUrl(path);
  }

  /// Longest side at most [maxSide], JPEG quality 80, transparency on white.
  @visibleForTesting
  static Uint8List smallJpeg((Uint8List, int) args) {
    final (data, maxSide) = args;
    final decoded = img.decodeImage(data);
    if (decoded == null) {
      throw const FormatException('الصورة غير صالحة');
    }
    var pic = img.bakeOrientation(decoded);
    if (pic.width > maxSide || pic.height > maxSide) {
      pic = pic.width >= pic.height
          ? img.copyResize(pic,
              width: maxSide, interpolation: img.Interpolation.average)
          : img.copyResize(pic,
              height: maxSide, interpolation: img.Interpolation.average);
    }
    if (pic.hasAlpha) {
      final white = img.Image(width: pic.width, height: pic.height);
      img.fill(white, color: img.ColorRgb8(255, 255, 255));
      pic = img.compositeImage(white, pic);
    }
    return Uint8List.fromList(img.encodeJpg(pic, quality: 80));
  }

  /// Best effort: a file left behind costs storage, never correctness.
  /// Takes course paths (private bucket) and public cover URLs.
  static Future<void> removePaths(Iterable<String> paths) async {
    final list = paths.where(isCoursePath).map((p) => p.trim()).toList();
    final covers = [
      for (final p in paths)
        if (isPublicCover(p))
          Uri.decodeComponent(p
              .trim()
              .split('/object/public/$coversBucket/')
              .last
              .split('?')
              .first),
    ];
    try {
      if (list.isNotEmpty) await _db.storage.from(bucket).remove(list);
      if (covers.isNotEmpty) {
        await _db.storage.from(coversBucket).remove(covers);
      }
    } catch (_) {}
  }

  /// Removes every recording file of one PDF (folder `lectures/<slide_id>`).
  static Future<void> removeLectureAudios(
      String courseId, String slideId) async {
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
