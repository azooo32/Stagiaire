import 'package:flutter/material.dart';

import '../../../../core/theme/colors.dart';

/// Bottom bar of a question: next (right), "n من N" pill (opens the list),
/// previous (left). Used by the questions page and the MCQ page inside a
/// lecture PDF, so both look the same. Always laid out right to left: the
/// PDF around the MCQ page is left to right.
class QuestionNavBar extends StatelessWidget {
  final int index;
  final int total;
  final bool isDark;

  /// Safe area under the bar (0 inside a PDF page).
  final double bottomPadding;

  /// Called with the index to show.
  final ValueChanged<int> onGo;
  final VoidCallback onList;

  const QuestionNavBar({
    super.key,
    required this.index,
    required this.total,
    required this.isDark,
    this.bottomPadding = 0,
    required this.onGo,
    required this.onList,
  });

  @override
  Widget build(BuildContext context) {
    final surfaceColor = isDark ? AppColors.surface : Colors.white;
    final surfaceAltColor =
        isDark ? AppColors.surface2 : const Color(0xFFF8FAFC);
    final borderColor = isDark ? AppColors.border : const Color(0xFFE2E8F0);
    final textColor = isDark ? AppColors.text : const Color(0xFF191C1D);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        decoration: BoxDecoration(
          color: surfaceColor,
          border: Border(
            top: BorderSide(
              color: borderColor,
              width: 1,
            ),
          ),
        ),
        padding: EdgeInsets.fromLTRB(
          14,
          4,
          14,
          4 + bottomPadding,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            // Next button (renders on the right in RTL)
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: index < total - 1
                    ? LinearGradient(
                        colors: isDark
                            ? const [Color(0xFF6047D6), Color(0xFF4930B6)]
                            : const [Color(0xFF7B5EFF), Color(0xFF5B3EEF)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      )
                    : LinearGradient(
                        colors: [Colors.grey.shade200, Colors.grey.shade200],
                      ),
                borderRadius: BorderRadius.circular(8),
                boxShadow: index < total - 1
                    ? [
                        BoxShadow(
                          color: (isDark
                                  ? const Color(0xFF4930B6)
                                  : const Color(0xFF5B3EEF))
                              .withValues(alpha: 0.28),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ]
                    : null,
              ),
              child: ElevatedButton(
                onPressed: index < total - 1
                    ? () {
                        onGo(index + 1);
                      }
                    : null,
                style: ElevatedButton.styleFrom(
                  foregroundColor: Colors.white,
                  backgroundColor: Colors.transparent,
                  disabledForegroundColor: Colors.grey.shade400,
                  disabledBackgroundColor: Colors.transparent,
                  elevation: 0,
                  shadowColor: Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                  minimumSize: const Size(90, 30), // Shorter and slimmer
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  textDirection: TextDirection.ltr,
                  children: [
                    Text(
                      'التالي',
                      style: TextStyle(
                        fontFamily: 'Cairo',
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    SizedBox(width: 4),
                    Icon(Icons.chevron_left, size: 15),
                  ],
                ),
              ),
            ),

            // Clickable Progress Pill
            InkWell(
              onTap: onList,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: surfaceAltColor,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: borderColor), // Slate 200 border
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.format_list_bulleted,
                      color: Color(0xFF3525CD),
                      size: 13,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${index + 1} من ${total}',
                      style: TextStyle(
                        color: textColor,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        fontFamily: 'Cairo',
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Previous button (renders on the left in RTL)
            ElevatedButton(
              onPressed: index > 0
                  ? () {
                      onGo(index - 1);
                    }
                  : null,
              style: ElevatedButton.styleFrom(
                foregroundColor:
                    isDark ? AppColors.text : const Color(0xFF3525CD),
                backgroundColor:
                    isDark ? AppColors.surface2 : const Color(0xFFE2DFFF),
                disabledForegroundColor: Colors.grey.shade400,
                disabledBackgroundColor: Colors.grey.shade200,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                minimumSize: const Size(90, 30), // Shorter and slimmer
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                textDirection: TextDirection.ltr,
                children: [
                  Icon(Icons.chevron_right, size: 15),
                  SizedBox(width: 4),
                  Text(
                    'السابق',
                    style: TextStyle(
                      fontFamily: 'Cairo',
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
