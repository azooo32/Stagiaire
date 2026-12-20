import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../../courses/data/courses_repository.dart' show courseErrorText;
import '../../../courses/presentation/widgets/course_palette.dart';
import '../../../courses/presentation/widgets/course_storage_image.dart';
import '../../data/profile_photo_repository.dart';

/// The round photo of the profile page: the user's photo, else his initials.
/// With [canEdit] (lecturers and the owner) a camera badge shows and a tap
/// sets, changes or removes the photo, which all his courses then show.
class ProfileAvatar extends StatefulWidget {
  final String? photoUrl;
  final String initials;
  final double size;
  final Color background;
  final Color ringColor;
  final double ringWidth;
  final bool canEdit;
  final bool isDark;

  /// The new photo URL, or null after it was removed.
  final ValueChanged<String?> onChanged;

  const ProfileAvatar({
    super.key,
    required this.photoUrl,
    required this.initials,
    required this.size,
    required this.background,
    required this.ringColor,
    required this.ringWidth,
    required this.canEdit,
    required this.isDark,
    required this.onChanged,
  });

  @override
  State<ProfileAvatar> createState() => _ProfileAvatarState();
}

class _ProfileAvatarState extends State<ProfileAvatar> {
  bool _busy = false;

  bool get _hasPhoto => (widget.photoUrl ?? '').trim().isNotEmpty;

  Future<void> _onTap() async {
    if (!_hasPhoto) return _pick();
    final pal = CoursePalette(widget.isDark);
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: pal.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 8),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined,
                color: CoursePalette.primary),
            title: Text('تغيير الصورة',
                style: pal.style(14, weight: FontWeight.w700)),
            onTap: () => Navigator.pop(ctx, 'change'),
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline_rounded,
                color: Color(0xFFE5484D)),
            title: Text('حذف الصورة',
                style: pal.style(14, weight: FontWeight.w700)),
            onTap: () => Navigator.pop(ctx, 'remove'),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (!mounted) return;
    if (action == 'change') await _pick();
    if (action == 'remove') {
      await _run(() async {
        await ProfilePhotoRepository().remove(widget.photoUrl);
        return null;
      }, done: 'تم حذف الصورة');
    }
  }

  Future<void> _pick() async {
    final XFile? picked;
    try {
      // Asking for a smaller picture also turns iPhone HEIC into JPEG.
      picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 960,
        maxHeight: 960,
        imageQuality: 90,
      );
    } catch (e) {
      if (mounted) {
        showCourseSnack(context, 'تعذّر فتح الصور: $e', error: true);
      }
      return;
    }
    if (picked == null || !mounted) return;
    final file = File(picked.path);
    await _run(() => ProfilePhotoRepository().set(file, old: widget.photoUrl),
        done: 'تم تغيير صورتك، وستظهر في كل كورساتك');
  }

  Future<void> _run(Future<String?> Function() job,
      {required String done}) async {
    setState(() => _busy = true);
    try {
      final url = await job();
      if (!mounted) return;
      widget.onChanged(url);
      showCourseSnack(context, done);
    } catch (e) {
      if (mounted) showCourseSnack(context, courseErrorText(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final initials = Center(
      child: Text(
        widget.initials,
        style: TextStyle(
          color: Colors.white,
          fontSize: size * 0.33,
          fontWeight: FontWeight.w900,
          fontFamily: 'Cairo',
        ),
      ),
    );
    final circle = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: widget.background,
        shape: BoxShape.circle,
        border: Border.all(color: widget.ringColor, width: widget.ringWidth),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipOval(
        child: SizedBox.expand(
          child: _busy
              ? const Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2.5),
                  ),
                )
              : _hasPhoto
                  ? CourseStorageImage(
                      path: widget.photoUrl,
                      placeholder: initials,
                      // As on the course cards: faces sit in the upper part.
                      alignment: const Alignment(0, -0.35),
                    )
                  : initials,
        ),
      ),
    );
    if (!widget.canEdit) return circle;
    return Semantics(
      button: true,
      label: _hasPhoto ? 'تغيير صورتك' : 'إضافة صورتك',
      child: GestureDetector(
        onTap: _busy ? null : _onTap,
        child: Stack(clipBehavior: Clip.none, children: [
          circle,
          PositionedDirectional(
            end: 0,
            bottom: 0,
            child: Container(
              width: size * 0.32,
              height: size * 0.32,
              decoration: BoxDecoration(
                color: CoursePalette.primary,
                shape: BoxShape.circle,
                border: Border.all(color: widget.ringColor, width: 2),
              ),
              child: Icon(Icons.photo_camera_rounded,
                  color: Colors.white, size: size * 0.17),
            ),
          ),
        ]),
      ),
    );
  }
}
