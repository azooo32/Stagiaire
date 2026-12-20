import 'package:flutter/material.dart';

import 'course_explore_card.dart' show kCourseCoverRatio;
import 'course_palette.dart';
import 'course_storage_image.dart';

/// Small course cover for lists, or a plain icon. It keeps the shape of the
/// cover on the explore card ([kCourseCoverRatio]), so the whole picture
/// shows however small it is.
class CourseCover extends StatelessWidget {
  final String? path;
  final double height;

  const CourseCover({super.key, required this.path, this.height = 52});

  /// Call after the cover was replaced, so the new image is read.
  static void forget(String? path) => CourseStorageImage.forget(path);

  double get _width => height * kCourseCoverRatio;

  Widget _placeholder() => Container(
        width: _width,
        height: height,
        decoration: BoxDecoration(
          color: CoursePalette.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(Icons.school_rounded,
            color: CoursePalette.primary, size: height * 0.48),
      );

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: _width,
        height: height,
        child: CourseStorageImage(path: path, placeholder: _placeholder()),
      ),
    );
  }
}
