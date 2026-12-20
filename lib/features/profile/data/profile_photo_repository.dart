import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';
import '../../courses/data/course_storage.dart';

/// The user's own profile photo: a small JPEG in the public bucket
/// `profile-photos` ('<user id>/photo-<ms>.jpg', a new name on every
/// change), its public URL in users.photo_url. Only lecturers and the owner
/// may upload one. The database copies it to every course of the lecturer
/// (courses.lecturer_photo_path), which is what the course cards read.
class ProfilePhotoRepository {
  static const String bucket = 'profile-photos';
  static const int _maxSide = 480;

  SupabaseClient get _db => SupabaseService().client;

  String get _uid {
    final id = _db.auth.currentUser?.id;
    if (id == null) throw const AuthException('سجّل الدخول أولاً');
    return id;
  }

  /// Uploads [image] as the new photo; returns its public URL.
  Future<String> set(File image, {String? old}) async {
    final uid = _uid;
    final bytes = await compute(
        CourseStorage.smallJpeg, (await image.readAsBytes(), _maxSide));
    final path = '$uid/photo-${DateTime.now().millisecondsSinceEpoch}.jpg';
    final files = _db.storage.from(bucket);
    await files.uploadBinary(
      path,
      bytes,
      fileOptions: const FileOptions(
        contentType: 'image/jpeg',
        cacheControl: '31536000',
        upsert: false,
      ),
    );
    final url = files.getPublicUrl(path);
    try {
      await _save(uid, url);
    } catch (_) {
      await _removeFile(url);
      rethrow;
    }
    await _removeFile(old);
    return url;
  }

  Future<void> remove(String? old) async {
    await _save(_uid, null);
    await _removeFile(old);
  }

  Future<void> _save(String uid, String? url) =>
      _db.from('users').update({'photo_url': url}).eq('id', uid);

  /// Best effort: a file left behind costs storage, never correctness.
  Future<void> _removeFile(String? url) async {
    const marker = '/object/public/$bucket/';
    if (url == null || !url.contains(marker)) return;
    try {
      await _db.storage.from(bucket).remove([url.split(marker).last]);
    } catch (_) {}
  }
}
