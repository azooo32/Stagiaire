import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'core/providers/app_provider.dart';
import 'core/theme/colors.dart';
import 'core/services/app_update_service.dart';
import 'features/home/presentation/screens/home_screen.dart';
import 'features/courses/presentation/screens/theory_courses_screen.dart';
import 'features/favorites/presentation/screens/favorites_screen.dart';
import 'features/clinical/presentation/screens/clinical_screen.dart';
import 'features/auth/presentation/screens/login_screen.dart';
import 'features/courses/presentation/screens/explore_courses_screen.dart';

class MainNavigationShell extends StatefulWidget {
  const MainNavigationShell({super.key});

  @override
  State<MainNavigationShell> createState() => _MainNavigationShellState();
}

class _MainNavigationShellState extends State<MainNavigationShell> {
  bool _isAnimating = false;

  /// Bar slots from the right edge, each naming a screen index. The screen
  /// indices stay fixed (other screens call setCurrentTab(2) / (3)); only
  /// the order on the bar changes: استكشف on the far right, then المفضلة,
  /// الرئيسية, النظري (book), العملي.
  static const List<int> _barOrder = [3, 1, 2, 0, 4];
  static const Map<int, IconData> _icons = {
    0: Icons.menu_book_rounded, // theory courses
    1: Icons.favorite_border_rounded,
    2: Icons.home_filled,
    3: Icons.explore_rounded, // course explorer (compass)
    4: Icons.health_and_safety_outlined, // clinical training
  };

  final List<Widget> _screens = [
    // Index 0 (book icon): theory courses the student has. The question
    // banks live on the home page; "View All" there opens SubjectsScreen.
    const TheoryCoursesScreen(tabIndex: 0),
    const FavoritesScreen(), // Index 1: المفضلة
    const HomeScreen(), // Index 2: الرئيسية
    // Analysis moved out of the bar: it opens per subject from the subject's
    // topics screen header (SubjectTopicsScreen -> ProgressScreen).
    // Its place now holds the theory-course explorer.
    const ExploreCoursesScreen(tabIndex: 3), // Index 3: استكشف الكورسات
    const ClinicalScreen(), // Index 4: السريري (Clinical Screen)
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = Provider.of<AppProvider>(context, listen: false);
      provider.initializeData();
      provider.addListener(_onProviderUpdate);

      // Check for app updates silently in background
      Future.delayed(const Duration(seconds: 2), () {
        if (mounted) {
          AppUpdateService().checkForUpdates(context);
        }
      });
    });
  }

  @override
  void dispose() {
    try {
      final provider = Provider.of<AppProvider>(context, listen: false);
      provider.removeListener(_onProviderUpdate);
    } catch (_) {}
    super.dispose();
  }

  void _onProviderUpdate() {
    final provider = Provider.of<AppProvider>(context, listen: false);
    if (provider.isSessionInvalidated) {
      provider.removeListener(_onProviderUpdate);
      _showSessionInvalidatedDialog();
    }
  }

  void _showSessionInvalidatedDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => WillPopScope(
        onWillPop: () async => false,
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text(
              'تنبيه الأمان',
              textAlign: TextAlign.center,
              style: TextStyle(fontFamily: 'Cairo', fontWeight: FontWeight.bold),
            ),
            content: const Text(
              'تم تسجيل الخروج لأن حسابك مفتوح حالياً من جهازين آخرين. يُسمح بفتح الحساب من جهازين كحد أقصى.',
              textAlign: TextAlign.center,
              style: TextStyle(fontFamily: 'Cairo'),
            ),
            actions: [
              Center(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).pushAndRemoveUntil(
                      MaterialPageRoute(builder: (_) => const LoginScreen()),
                      (route) => false,
                    );
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF6B4EFF),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  child: const Text(
                    'تسجيل الدخول مجدداً',
                    style: TextStyle(fontFamily: 'Cairo', color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);
    final bottomInset = MediaQuery.of(context).padding.bottom;

    return Scaffold(
      backgroundColor:
          provider.isDarkTheme ? AppColors.bg : const Color(0xFFF8F9FE),
      body: Stack(
        children: [
          Positioned.fill(
            bottom: 60.0 + bottomInset,
            child: IndexedStack(
              index: provider.currentTab,
              children: _screens,
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _buildFloatingNavigationBar(provider, bottomInset),
          ),
        ],
      ),
    );
  }

  Widget _buildFloatingNavigationBar(AppProvider provider, double bottomInset) {
    return Container(
      decoration: BoxDecoration(
        color: provider.isDarkTheme ? AppColors.surface : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        boxShadow: [
          BoxShadow(
            color: provider.isDarkTheme
                ? AppColors.indigoGlow
                : const Color(0xFF6B4EFF).withValues(alpha: 0.08),
            blurRadius: 20,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final int tabCount = _screens.length;
          final double itemWidth = constraints.maxWidth / tabCount;
          final double dotWidth = _isAnimating ? 6.0 : 12.0;
          final int slot = _barOrder.indexOf(provider.currentTab);
          final double dotLeft =
              ((tabCount - 1 - slot) * itemWidth) +
              (itemWidth / 2) -
              (dotWidth / 2);

          return Stack(
            clipBehavior: Clip.none,
            children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeOutBack,
                left: dotLeft,
                bottom: (_isAnimating ? 14 : 6) + bottomInset,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: dotWidth,
                  height: 6,
                  decoration: BoxDecoration(
                    color: provider.isDarkTheme
                        ? AppColors.indigo
                        : const Color(0xFF6B4EFF),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(0, 14, 0, 14 + bottomInset),
                child: Row(
                  children: [
                    for (final index in _barOrder)
                      Expanded(
                        child: _buildTabItem(
                          provider,
                          index: index,
                          icon: _icons[index]!,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTabItem(
    AppProvider provider, {
    required int index,
    required IconData icon,
  }) {
    final isSelected = provider.currentTab == index;
    final color = isSelected
        ? (provider.isDarkTheme ? AppColors.indigo : const Color(0xFF6B4EFF))
        : (provider.isDarkTheme
            ? AppColors.textMuted
            : const Color(0xFF9E9EBF));

    return GestureDetector(
      onTap: () {
        if (provider.currentTab == index) return;
        provider.setCurrentTab(index);
        setState(() {
          _isAnimating = true;
        });
        Future.delayed(const Duration(milliseconds: 300), () {
          if (mounted) {
            setState(() {
              _isAnimating = false;
            });
          }
        });
      },
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutBack,
        transform: Matrix4.translationValues(0, isSelected ? -5 : 0, 0),
        child: AnimatedScale(
          duration: const Duration(milliseconds: 300),
          scale: isSelected ? 1.25 : 1.0,
          curve: Curves.easeOutBack,
          child: Icon(icon, color: color, size: 24),
        ),
      ),
    );
  }
}





