import 'package:flutter/material.dart';

import 'course_palette.dart';
import 'course_storage_image.dart';

/// Course cover from the private bucket, or a plain icon.
class CourseCover extends StatelessWidget {
  final String? path;
  final double size;

  const CourseCover({super.key, required this.path, this.size = 50});

  /// Call after the cover was replaced, so the new image is read.
  static void forget(String? path) => CourseStorageImage.forget(path);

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
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: size,
        height: size,
        child: CourseStorageImage(path: path, placeholder: _placeholder()),
      ),
    );
  }
}
