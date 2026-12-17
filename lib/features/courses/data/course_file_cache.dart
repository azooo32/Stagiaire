import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/pdf_storage_service.dart';
import 'course_downloads.dart';

/// Remembers which course PDFs are on this device, so they can be removed
/// when the user signs out or loses access to the course (subscription
/// ended). The files themselves live in the app's private storage, which
/// the Files app and other apps cannot open.
class CourseFileCache {
  CourseFileCache._();

  // {slide_id: "<course_id>" or "<course_id>|free"}
  static const String _key = 'course_file_cache_v1';

  static Future<Map<String, String>> _read() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return {};
    try {
      return Map<String, String>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  static Future<void> _write(Map<String, String> map) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(map));
  }

  static Future<void> register(String slideId, String courseId,
      {bool freePreview = false}) async {
    final value = freePreview ? '$courseId|free' : courseId;
    final map = await _read();
    if (map[slideId] == value) return;
    map[slideId] = value;
    await _write(map);
  }

  /// Deletes the PDF, its MCQ copy, rendered pages, local notes copy and
  /// downloaded recordings of one lecture. Notes are safe on the server.
  static Future<void> _deleteFiles(String slideId) async {
    Future<void> rm(FileSystemEntity e) async {
      try {
        if (await e.exists()) await e.delete(recursive: true);
      } catch (_) {}
    }

    try {
      final dir = await PdfStorageService.getPdfCacheDirectory();
      final pdf = '${dir.path}/$slideId.pdf';
      for (final p in [
        pdf,
        '$pdf.path',
        '$pdf.tmp',
        '${dir.path}/$slideId.mcq.json',
      ]) {
        await rm(File(p));
      }
      final tmp = await getTemporaryDirectory();
      await rm(Directory('${tmp.path}/pdf_pages_cache/$slideId'));
      await PdfStorageService.clearPdfSounds(slideId);
      await rm(await PdfStorageService.getPdfLecturesDirectory(slideId));
    } catch (_) {}
  }

  /// Sign-out / account deletion: no course file stays on the device.
  static Future<void> purgeAll() async {
    // Downloads still running would write a file after sign-out.
    await CourseDownloads.instance.stopAll();
    final map = await _read();
    for (final slideId in map.keys) {
      await _deleteFiles(slideId);
    }
    await _write({});
  }

  /// After the course list loaded: every downloaded lecture the user can no
  /// longer open is removed. A free-preview lecture stays while its course
  /// is still visible to the user.
  static Future<void> pruneTo({
    required Set<String> coursesWithAccess,
    required Set<String> visibleCourses,
  }) async {
    final map = await _read();
    final keep = <String, String>{};
    for (final entry in map.entries) {
      final parts = entry.value.split('|');
      final courseId = parts.first;
      final free = parts.length > 1 && parts[1] == 'free';
      if (coursesWithAccess.contains(courseId) ||
          (free && visibleCourses.contains(courseId))) {
        keep[entry.key] = entry.value;
      } else {
        await _deleteFiles(entry.key);
      }
    }
    if (keep.length != map.length) await _write(keep);
  }
}
