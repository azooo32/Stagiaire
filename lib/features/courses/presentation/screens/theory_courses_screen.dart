import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/providers/app_provider.dart';
import '../../../../core/widgets/app_tab_header.dart';
import '../widgets/course_palette.dart';
import '../widgets/courses_tab_view.dart';
import 'my_courses_screen.dart';

/// The book tab: the theory courses the student can open. The question
/// banks are on the home page (and "View All" there).
class TheoryCoursesScreen extends StatefulWidget {
  /// The bottom-bar index of this tab: the list loads the first time the
  /// tab is opened, not when the app starts.
  final int tabIndex;
  const TheoryCoursesScreen({super.key, required this.tabIndex});

  @override
  State<TheoryCoursesScreen> createState() => _TheoryCoursesScreenState();
}

class _TheoryCoursesScreenState extends State<TheoryCoursesScreen> {
  bool _shown = false;

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<AppProvider>();
    final pal = CoursePalette(provider.isDarkTheme);
    if (provider.currentTab == widget.tabIndex) _shown = true;

    return Scaffold(
      backgroundColor: pal.dark ? pal.bg : const Color(0xFFF8FAFC),
      body: Column(children: [
        AppTabHeader(
          dark: provider.isDarkTheme,
          title: AppTabHeader.titleText('Theory Courses'),
          end: [
            // Lecturers and the owner build their courses from here.
            if (provider.isLecturer || provider.isOwner)
              IconButton(
                tooltip: 'إدارة كورساتي',
                icon: const Icon(Icons.school_outlined,
                    color: Colors.white, size: 22),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const MyCoursesScreen()),
                ),
              ),
            IconButton(
              tooltip: provider.isDarkTheme ? 'الوضع الفاتح' : 'الوضع الداكن',
              icon: Icon(
                provider.isDarkTheme
                    ? Icons.light_mode_outlined
                    : Icons.dark_mode_outlined,
                color: Colors.white,
                size: 22,
              ),
              onPressed: provider.toggleTheme,
            ),
          ],
        ),
        Expanded(
          child: _shown ? const CoursesTabView() : const SizedBox.shrink(),
        ),
      ]),
    );
  }
}
