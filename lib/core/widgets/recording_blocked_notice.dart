import 'package:flutter/material.dart';

/// Warning page shown instead of protected content while the screen is being
/// recorded. A readable notice, not a blank black screen.
class RecordingBlockedNotice extends StatelessWidget {
  const RecordingBlockedNotice({super.key});

  @override
  Widget build(BuildContext context) {
    return Material(
      child: Container(
        width: double.infinity,
        height: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF3B2A86), Color(0xFF5B3FD0)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 420),
                padding:
                    const EdgeInsets.symmetric(horizontal: 22, vertical: 26),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: const Directionality(
                  textDirection: TextDirection.rtl,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.warning_amber_rounded,
                          color: Color(0xFFE05555), size: 56),
                      SizedBox(height: 12),
                      Text(
                        'تنبيه: المحتوى محمي',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF1F1F2E),
                        ),
                      ),
                      SizedBox(height: 10),
                      Text(
                        'لا يجوز تسجيل الشاشة أثناء عرض هذا المحتوى، لأنه محمي بحقوق النشر.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 14,
                          height: 1.6,
                          color: Color(0xFF444455),
                        ),
                      ),
                      SizedBox(height: 8),
                      Text(
                        'أوقف تسجيل الشاشة لمتابعة المشاهدة.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontFamily: 'Cairo',
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF5B3FD0),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
