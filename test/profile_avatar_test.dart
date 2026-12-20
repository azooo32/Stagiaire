import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_app/features/courses/presentation/widgets/course_storage_image.dart';
import 'package:flutter_app/features/profile/presentation/widgets/profile_avatar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  const url =
      'https://x.supabase.co/storage/v1/object/public/profile-photos/u/photo-1.jpg';

  Future<void> show(WidgetTester tester, {String? photo, bool canEdit = true}) =>
      tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: ProfileAvatar(
              photoUrl: photo,
              initials: 'AB',
              size: 80,
              background: Colors.indigo,
              ringColor: Colors.white,
              ringWidth: 3,
              canEdit: canEdit,
              isDark: false,
              onChanged: (_) {},
            ),
          ),
        ),
      ));

  testWidgets('a student sees his initials and cannot change them',
      (tester) async {
    await show(tester, canEdit: false);
    expect(find.text('AB'), findsOneWidget);
    expect(find.byIcon(Icons.photo_camera_rounded), findsNothing);
  });

  testWidgets('a lecturer sees the camera, then his photo and its options',
      (tester) async {
    await show(tester);
    expect(find.text('AB'), findsOneWidget);
    expect(find.byIcon(Icons.photo_camera_rounded), findsOneWidget);

    CourseStorageImage.debugPut(
        url, Uint8List.fromList(img.encodeJpg(img.Image(width: 8, height: 8))));
    await show(tester, photo: url);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('AB'), findsNothing);

    await tester.tap(find.byType(ProfileAvatar));
    await tester.pumpAndSettle();
    expect(find.text('تغيير الصورة'), findsOneWidget);
    expect(find.text('حذف الصورة'), findsOneWidget);
  });
}
