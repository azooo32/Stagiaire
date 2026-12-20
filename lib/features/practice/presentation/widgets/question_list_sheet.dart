import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/models/question.dart';
import '../../../../core/providers/app_provider.dart';
import '../../../../core/theme/colors.dart';

/// The list behind the "n من N" pill of [QuestionNavBar]: every question
/// with its number (green / red once answered), tap to go to it. Used by the
/// questions page and the MCQ page inside a lecture PDF.
void showQuestionListSheet(
  BuildContext context, {
  required List<Question> questions,
  required int currentIndex,
  required ValueChanged<int> onPick,
  bool answersRevealed = false,
  VoidCallback? onFavoriteChanged,
}) {
  final provider = Provider.of<AppProvider>(context, listen: false);
  final isDark = provider.isDarkTheme;
  final sheetColor = isDark ? AppColors.surface : Colors.white;
  final itemColor = isDark ? AppColors.surface2 : Colors.white;
  final selectedColor = isDark ? AppColors.surface3 : const Color(0xFFF3F4FF);
  final borderColor = isDark ? AppColors.border : const Color(0xFFF1F5F9);
  final textColor = isDark ? AppColors.text : const Color(0xFF191C1D);
  final mutedColor = isDark ? AppColors.textDim : const Color(0xFF64748B);

  showModalBottomSheet(
    context: context,
    backgroundColor: sheetColor,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.only(
        topLeft: Radius.circular(24),
        topRight: Radius.circular(24),
      ),
    ),
    builder: (BuildContext context) {
      return DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        expand: false,
        builder: (BuildContext context, ScrollController scrollController) {
          return StatefulBuilder(
            builder: (BuildContext context, StateSetter setSheetState) {
              return Container(
                decoration: BoxDecoration(
                  color: sheetColor,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(24),
                    topRight: Radius.circular(24),
                  ),
                ),
                child: Column(
                  children: [
                    const SizedBox(height: 8),
                    Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: isDark
                            ? AppColors.borderBright
                            : const Color(0xFFE2E8F0),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 4),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const SizedBox(width: 40),
                          Expanded(
                            child: Text(
                              'جميع الأسئلة (${questions.length})',
                              style: TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: textColor,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.close, color: mutedColor),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: borderColor),
                    Expanded(
                      child: ListView.builder(
                        controller: scrollController,
                        itemCount: questions.length,
                        physics: const BouncingScrollPhysics(),
                        itemBuilder: (context, index) {
                          final question = questions[index];
                          final isCurrent = index == currentIndex;
                          final isFavorite =
                              provider.favorites.contains(question.id);

                          final isSolvedVisually =
                              question.isSolved || answersRevealed;
                          final ansVisually = question.userAnswer ??
                              (answersRevealed ? question.correct : null);
                          final isCorrect = isSolvedVisually &&
                              ansVisually != null &&
                              ansVisually == question.correct;
                          final isIncorrect = isSolvedVisually &&
                              ansVisually != null &&
                              ansVisually != question.correct;

                          final Color circleColor = isCorrect
                              ? const Color(0xFF10B981)
                              : isIncorrect
                                  ? const Color(0xFFEF4444)
                                  : isCurrent
                                      ? const Color(0xFF4F46E5)
                                      : itemColor;
                          final Color circleTextColor =
                              (isCorrect || isIncorrect || isCurrent)
                                  ? Colors.white
                                  : mutedColor;

                          return InkWell(
                            onTap: () {
                              onPick(index);
                              Navigator.pop(context);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 20, vertical: 12),
                              decoration: BoxDecoration(
                                color: isCurrent
                                    ? selectedColor
                                    : Colors.transparent,
                                border: Border(
                                    bottom: BorderSide(
                                        color: borderColor, width: 1)),
                              ),
                              child: Directionality(
                                textDirection: TextDirection.ltr,
                                child: Row(
                                  children: [
                                    Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(
                                        color: circleColor,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: (isCorrect ||
                                                  isIncorrect ||
                                                  isCurrent)
                                              ? Colors.transparent
                                              : (isDark
                                                  ? AppColors.borderBright
                                                  : const Color(0xFFCBD5E1)),
                                          width: 1.5,
                                        ),
                                      ),
                                      alignment: Alignment.center,
                                      child: Text(
                                        '${index + 1}',
                                        style: TextStyle(
                                          color: circleTextColor,
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                          fontFamily: 'Inter',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    GestureDetector(
                                      onTap: () {
                                        showDialog(
                                          context: context,
                                          builder: (context) => AlertDialog(
                                            backgroundColor: sheetColor,
                                            title: Text(
                                              'السؤال ${index + 1}',
                                              style: TextStyle(
                                                fontFamily: 'Cairo',
                                                fontWeight: FontWeight.bold,
                                                color: textColor,
                                              ),
                                              textAlign: TextAlign.right,
                                            ),
                                            content: SingleChildScrollView(
                                              child: Text(
                                                question.text,
                                                style: TextStyle(
                                                  color: textColor,
                                                  fontSize: 15,
                                                  height: 1.5,
                                                  fontFamily: 'Inter',
                                                ),
                                                textAlign: TextAlign.left,
                                              ),
                                            ),
                                            actions: [
                                              TextButton(
                                                onPressed: () =>
                                                    Navigator.pop(context),
                                                child: const Text('إغلاق',
                                                    style: TextStyle(
                                                        fontFamily: 'Cairo')),
                                              ),
                                            ],
                                          ),
                                        );
                                      },
                                      child: Icon(Icons.chevron_right,
                                          color: mutedColor, size: 16),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Text(
                                        question.text,
                                        style: TextStyle(
                                          color: isCurrent
                                              ? textColor
                                              : mutedColor,
                                          fontWeight: isCurrent
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                          fontSize: 13,
                                          fontFamily: 'Inter',
                                        ),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.left,
                                        textDirection: TextDirection.ltr,
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    IconButton(
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                      icon: Icon(
                                        isFavorite
                                            ? Icons.bookmark
                                            : Icons.bookmark_border,
                                        color: isFavorite
                                            ? const Color(0xFF4F46E5)
                                            : mutedColor,
                                        size: 20,
                                      ),
                                      onPressed: () async {
                                        setSheetState(() {});
                                        await provider
                                            .toggleFavorite(question.id);
                                        setSheetState(() {});
                                        onFavoriteChanged?.call();
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    },
  );
}
