import 'package:flutter/material.dart';
import 'package:flutter_app/core/providers/app_provider.dart';
import 'package:flutter_app/core/services/cache_service.dart';
import 'package:flutter_app/features/subjects/presentation/screens/subject_topics_screen.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Widget topicsTestApp() => ChangeNotifierProvider(
      create: (_) => AppProvider(),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        builder: (_, child) =>
            Directionality(textDirection: TextDirection.rtl, child: child!),
        home: const SubjectTopicsScreen(subjectName: 'Surgery'),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService().initialize();
    await Supabase.initialize(url: 'https://example.supabase.co', anonKey: 'x');
  });

  // The cards under the buttons: at most 800 wide on an upright iPad, the
  // whole width otherwise, 20 from each edge.
  const screens = {
    'phone': (Size(390, 844), 20.0),
    'iPad upright': (Size(834, 1194), 37.0),
    'iPad 13 upright': (Size(1032, 1376), 136.0),
    'iPad sideways': (Size(1194, 834), 20.0),
  };
  for (final e in screens.entries) {
    testWidgets('${e.key}: the buttons sit on the two edges', (tester) async {
      final (size, margin) = e.value;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(topicsTestApp());
      await tester.pump(const Duration(milliseconds: 300));

      Rect chip(String text) => tester.getRect(find
          .ancestor(
              of: find.text(text), matching: find.byType(AnimatedContainer))
          .first);
      expect(chip('الحلول').right, closeTo(size.width - margin, 1.5));
      expect(chip('وضع وزاري').left, closeTo(margin, 1.5));
      // The grouping menu stays beside "الحلول", on its left.
      expect(chip('الموضوع').right, lessThan(chip('الحلول').left));
    });
  }
}
