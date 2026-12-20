import 'package:flutter/material.dart';

import '../models/question.dart';
import '../theme/colors.dart';
import '../utils/first_word_direction.dart';

/// Colour-formatted explanation text (Answer / Key Points / Other options),
/// the same parser look as the practice question viewer, without selection.
class FormattedExplanation extends StatelessWidget {
  final String text;
  final double baseFontSize;
  final Color textColor;
  final Color mutedColor;
  final List<TextFormatRange> boldRanges;
  final List<TextFormatRange> underlineRanges;

  const FormattedExplanation(
    this.text, {
    super.key,
    this.baseFontSize = 15,
    this.textColor = const Color(0xFF191C1D),
    this.mutedColor = const Color(0xFF64748B),
    this.boldRanges = const [],
    this.underlineRanges = const [],
  });

  @override
  Widget build(BuildContext context) {
    return _buildFormattedExplanation(text, baseFontSize,
        textColor: textColor,
        mutedColor: mutedColor,
        boldRanges: boldRanges,
        underlineRanges: underlineRanges);
  }

  Widget _buildFormattedExplanation(String text, double baseFontSize,
      {Color textColor = const Color(0xFF191C1D),
      Color mutedColor = const Color(0xFF64748B),
      List<TextFormatRange> boldRanges = const [],
      List<TextFormatRange> underlineRanges = const []}) {
    if (text.isEmpty) return const SizedBox.shrink();

    // Standardize newlines
    String cleanText = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    final List<String> lines = cleanText.split('\n');
    final boldPhrases = boldRanges
        .map((range) => range.text)
        .where((phrase) => phrase.trim().isNotEmpty)
        .toList();
    final underlinePhrases = underlineRanges
        .map((range) => range.text)
        .where((phrase) => phrase.trim().isNotEmpty)
        .toList();
    final List<Widget> children = [];

    bool inKeyPoints = false;
    bool inOtherOptions = false;
    List<String> keyPointLines = [];

    // Helper to flush accumulated key points inside the styled container
    void flushKeyPoints() {
      if (keyPointLines.isNotEmpty) {
        children.add(
          Container(
            width: double.infinity,
            margin: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: keyPointLines.map((line) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2.0),
                  child: _text(
                    _parseInlineStyles(
                        line, AppColors.indigo, baseFontSize - 1.5,
                        boldPhrases: boldPhrases,
                        underlinePhrases: underlinePhrases),
                  ),
                );
              }).toList(),
            ),
          ),
        );
        keyPointLines.clear();
      }
    }

    for (int i = 0; i < lines.length; i++) {
      final String rawLine = lines[i];
      final String trimmedLine = rawLine.trim();

      if (trimmedLine.isEmpty) continue;

      // Section Headings
      if (trimmedLine.startsWith('Explanation / Key Points:') ||
          trimmedLine.contains('Explanation / Key Points')) {
        flushKeyPoints();
        inKeyPoints = true;
        inOtherOptions = false;
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: Text(
              'Explanation / Key Points:',
              style: TextStyle(
                color: textColor,
                fontWeight: FontWeight.bold,
                fontSize: 13.5,
                fontFamily: 'Inter',
              ),
            ),
          ),
        );
        continue;
      }

      if (trimmedLine.startsWith('Other options (why incorrect):') ||
          trimmedLine.startsWith('Other options:')) {
        flushKeyPoints();
        inKeyPoints = false;
        inOtherOptions = true;
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Text(
              'Other options (why incorrect):',
              style: TextStyle(
                color: textColor,
                fontWeight: FontWeight.bold,
                fontSize: 13.5,
                fontFamily: 'Inter',
              ),
            ),
          ),
        );
        continue;
      }

      if (trimmedLine.startsWith('Answer:')) {
        flushKeyPoints();
        inKeyPoints = false;
        inOtherOptions = false;
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              'Answer:',
              style: TextStyle(
                color: textColor,
                fontWeight: FontWeight.bold,
                fontSize: 13.5,
                fontFamily: 'Inter',
              ),
            ),
          ),
        );
        continue;
      }

      if (trimmedLine.startsWith('Ref:')) {
        flushKeyPoints();
        inKeyPoints = false;
        inOtherOptions = false;
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: _text(
              _parseInlineStyles(trimmedLine, mutedColor, baseFontSize - 2.5,
                  isItalic: true,
                  boldPhrases: boldPhrases,
                  underlinePhrases: underlinePhrases),
            ),
          ),
        );
        continue;
      }

      // Inside Section Content Rendering
      if (inKeyPoints) {
        keyPointLines.add(trimmedLine);
      } else if (inOtherOptions) {
        if (trimmedLine.contains('→')) {
          final parts = trimmedLine.split('→');
          final String prefix = parts[0];
          final String suffix = parts.sublist(1).join('→');

          children.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3.0),
              child: _text(
                TextSpan(
                  children: [
                    _parseInlineStyles(
                        prefix, const Color(0xFFEF4444), baseFontSize - 1.5,
                        isIncorrectPrefix: true,
                        boldPhrases: boldPhrases,
                        underlinePhrases: underlinePhrases),
                    TextSpan(
                      // The arrow points the way the line reads.
                      text: firstWordDirection(trimmedLine) == TextDirection.rtl
                          ? ' ← '
                          : ' → ',
                      style: const TextStyle(
                        color: Color(0xFFEF4444),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    _parseInlineStyles(suffix, textColor, baseFontSize - 1.5,
                        boldPhrases: boldPhrases,
                        underlinePhrases: underlinePhrases),
                  ],
                ),
              ),
            ),
          );
        } else {
          children.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3.0),
              child: _text(
                _parseInlineStyles(trimmedLine, textColor, baseFontSize - 1.5,
                    boldPhrases: boldPhrases,
                    underlinePhrases: underlinePhrases),
              ),
            ),
          );
        }
      } else {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.0),
            child: _text(
              _parseInlineStyles(trimmedLine, textColor, baseFontSize - 1.5,
                  boldPhrases: boldPhrases, underlinePhrases: underlinePhrases),
            ),
          ),
        );
      }
    }

    flushKeyPoints();

    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  TextSpan _parseInlineStyles(String line, Color defaultColor, double fontSize,
      {bool isIncorrectPrefix = false,
      bool isItalic = false,
      List<String> boldPhrases = const [],
      List<String> underlinePhrases = const []}) {
    String cleanLine = line.trim();
    bool hasBullet = false;
    if (cleanLine.startsWith('•') ||
        cleanLine.startsWith('-') ||
        cleanLine.startsWith('*')) {
      hasBullet = true;
      cleanLine = cleanLine.substring(1).trim();
    }

    final StringBuffer displayBuffer = StringBuffer();
    final List<TextFormatRange> markdownBoldRanges = [];
    int sourceIndex = 0;
    while (sourceIndex < cleanLine.length) {
      if (cleanLine.startsWith('**', sourceIndex)) {
        final end = cleanLine.indexOf('**', sourceIndex + 2);
        if (end != -1) {
          final boldText = cleanLine.substring(sourceIndex + 2, end);
          final start = displayBuffer.length;
          displayBuffer.write(boldText);
          markdownBoldRanges.add(TextFormatRange(
            start: start,
            end: start + boldText.length,
            text: boldText,
          ));
          sourceIndex = end + 2;
          continue;
        }
      }
      displayBuffer.write(cleanLine[sourceIndex]);
      sourceIndex++;
    }

    final displayText = displayBuffer.toString();
    final List<TextFormatRange> adminBoldRanges =
        _findPhraseRanges(displayText, boldPhrases);
    final List<TextFormatRange> adminUnderlineRanges =
        _findPhraseRanges(displayText, underlinePhrases);

    Color textColor = defaultColor;
    FontWeight baseWeight = FontWeight.normal;
    if (isIncorrectPrefix) {
      textColor = const Color(0xFFEF4444);
      baseWeight = FontWeight.w600;
    }

    bool inRanges(int index, List<TextFormatRange> ranges) {
      return ranges.any((range) => index >= range.start && index < range.end);
    }

    final List<TextSpan> spans = [];
    int pos = 0;
    while (pos < displayText.length) {
      final isMarkdownBold = inRanges(pos, markdownBoldRanges);
      final isAdminBold = inRanges(pos, adminBoldRanges);
      final isBold = isMarkdownBold || isAdminBold;
      final isUnderlined = inRanges(pos, adminUnderlineRanges);
      int next = pos + 1;
      while (next < displayText.length &&
          inRanges(next, markdownBoldRanges) == isMarkdownBold &&
          inRanges(next, adminBoldRanges) == isAdminBold &&
          inRanges(next, adminUnderlineRanges) == isUnderlined) {
        next++;
      }

      spans.add(TextSpan(
        text: displayText.substring(pos, next),
        style: TextStyle(
          color: textColor,
          fontWeight: isBold ? FontWeight.bold : baseWeight,
          fontSize: isAdminBold ? fontSize + 1.4 : fontSize,
          fontStyle: isItalic ? FontStyle.italic : FontStyle.normal,
          fontFamily: 'Inter',
          decoration:
              isUnderlined ? TextDecoration.underline : TextDecoration.none,
          decorationColor: const Color(0xFFEF4444),
          decorationThickness: isUnderlined ? 2.0 : null,
        ),
      ));
      pos = next;
    }

    return TextSpan(
      children: [
        if (hasBullet)
          TextSpan(
            text: '• ',
            style: TextStyle(
              color: isIncorrectPrefix ? const Color(0xFFEF4444) : defaultColor,
              fontWeight: FontWeight.bold,
              fontSize: fontSize,
              fontFamily: 'Inter',
            ),
          ),
        ...spans,
      ],
    );
  }

  List<TextFormatRange> _findPhraseRanges(String text, List<String> phrases) {
    final List<TextFormatRange> ranges = [];
    final sortedPhrases = phrases
        .where((phrase) => phrase.trim().isNotEmpty)
        .toSet()
        .toList()
      ..sort((a, b) => b.length.compareTo(a.length));

    for (final phrase in sortedPhrases) {
      int start = 0;
      while (start < text.length) {
        final index = text.indexOf(phrase, start);
        if (index == -1) break;
        final end = index + phrase.length;
        final overlaps =
            ranges.any((range) => index < range.end && range.start < end);
        if (!overlaps) {
          ranges.add(TextFormatRange(start: index, end: end, text: phrase));
        }
        start = end;
      }
    }
    ranges.sort((a, b) => a.start.compareTo(b.start));
    return ranges;
  }

  /// One line: from the right when it starts with an Arabic word (full
  /// width, so that is the right edge of the card), else from the left.
  Widget _text(TextSpan span) {
    final direction = firstWordDirection(span.toPlainText());
    final line =
        Text.rich(span, textAlign: TextAlign.start, textDirection: direction);
    return direction == TextDirection.rtl
        ? SizedBox(width: double.infinity, child: line)
        : line;
  }
}
