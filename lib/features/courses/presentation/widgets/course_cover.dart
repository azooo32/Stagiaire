import 'package:flutter/material.dart';

import '../../data/course_storage.dart';
import 'course_palette.dart';

/// Course cover from the private bucket (signed URL), or a plain icon.
class CourseCover extends StatelessWidget {
  final String? path;
  final double size;

  const CourseCover({super.key, required this.path, this.size = 50});

  // path -> (signed url, issued at). A signed URL lives 5 minutes; reuse it
  // for 4 so the list does not ask Supabase again on every rebuild.
  static final Map<String, (String, DateTime)> _urls = {};

  /// Call after the cover was replaced, so the new image is fetched.
  static void forget(String? path) {
    if (path != null) _urls.remove(path);
  }

  Future<String?> _url() async {
    final p = path;
    if (p == null || p.isEmpty) return null;
    final hit = _urls[p];
    if (hit != null && DateTime.now().difference(hit.$2).inMinutes < 4) {
      return hit.$1;
    }
    try {
      final url = await CourseStorage.resolveReadUrl(p);
      _urls[p] = (url, DateTime.now());
      return url;
    } catch (_) {
      return null;
    }
  }

  Widget _placeholder() => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: CoursePalette.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(Icons.school_rounded,
            color: CoursePalette.primary, size: size * 0.48),
      );

  @override
  Widget build(BuildContext context) {
    if (path == null || path!.isEmpty) return _placeholder();
    return FutureBuilder<String?>(
      future: _url(),
      builder: (_, snap) {
        final url = snap.data;
        if (url == null) return _placeholder();
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.network(
            url,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => _placeholder(),
            loadingBuilder: (_, child, progress) =>
                progress == null ? child : _placeholder(),
          ),
        );
      },
    );
  }
}
