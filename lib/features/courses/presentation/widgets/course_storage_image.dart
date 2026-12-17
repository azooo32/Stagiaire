import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../../core/services/image_cache_service.dart';
import '../../data/course_storage.dart';

/// A course cover or lecturer photo.
///
/// New pictures are public URLs (bucket `course-covers`): the file is kept on
/// the device and downloaded once. Old ones are paths in the private bucket
/// `course-pdfs`, read with the user's session. Either way the bytes are
/// kept in memory, keyed by the stored value.
class CourseStorageImage extends StatefulWidget {
  final String? path;
  final Widget placeholder;
  final BoxFit fit;
  final Alignment alignment;

  const CourseStorageImage({
    super.key,
    required this.path,
    required this.placeholder,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
  });

  static const int _maxEntries = 60;
  // Insertion order = least recently used first.
  static final Map<String, Uint8List> _bytes = {};
  static final Map<String, Future<Uint8List?>> _pending = {};

  /// Call after an image was replaced, so the new one is read.
  static void forget(String? path) {
    if (path == null) return;
    _bytes.remove(path);
    _pending.remove(path);
  }

  /// Puts bytes in the memory cache (screenshots and tests, no network).
  @visibleForTesting
  static void debugPut(String path, Uint8List bytes) => _bytes[path] = bytes;

  static Uint8List? _peek(String path) {
    final hit = _bytes.remove(path);
    if (hit != null) _bytes[path] = hit;
    return hit;
  }

  static Future<Uint8List?> _load(String path) {
    final hit = _peek(path);
    if (hit != null) return Future.value(hit);
    return _pending[path] ??= () async {
      try {
        final Uint8List data;
        if (_isUrl(path)) {
          final local = await ImageCacheService().getOrDownload(path);
          if (local == null) return null;
          data = await File(local).readAsBytes();
        } else {
          data = await CourseStorage.download(path);
        }
        _bytes[path] = data;
        while (_bytes.length > _maxEntries) {
          _bytes.remove(_bytes.keys.first);
        }
        return data;
      } catch (_) {
        return null; // not cached: the next screen tries again
      } finally {
        _pending.remove(path);
      }
    }();
  }

  static bool _isUrl(String v) =>
      v.startsWith('https://') || v.startsWith('http://');

  @override
  State<CourseStorageImage> createState() => _CourseStorageImageState();
}

class _CourseStorageImageState extends State<CourseStorageImage> {
  Uint8List? _data;
  bool _fromMemory = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant CourseStorageImage old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) {
      _data = null;
      _resolve();
    }
  }

  void _resolve() {
    final p = widget.path?.trim();
    if (p == null ||
        p.isEmpty ||
        !(CourseStorage.isCoursePath(p) || CourseStorageImage._isUrl(p))) {
      return;
    }
    final hit = CourseStorageImage._peek(p);
    if (hit != null) {
      _data = hit;
      _fromMemory = true;
      return;
    }
    _fromMemory = false;
    CourseStorageImage._load(p).then((d) {
      if (mounted && widget.path?.trim() == p && d != null) {
        setState(() => _data = d);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    if (data == null) return widget.placeholder;
    final image = Image.memory(
      data,
      fit: widget.fit,
      alignment: widget.alignment,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => widget.placeholder,
    );
    if (_fromMemory) return image;
    // First load: fade the picture in over the placeholder.
    return Stack(fit: StackFit.passthrough, children: [
      widget.placeholder,
      TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 260),
        builder: (_, v, child) => Opacity(opacity: v, child: child),
        child: image,
      ),
    ]);
  }
}
