import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;

import '../../../../core/models/question.dart';
import '../../../../core/providers/app_provider.dart';

/// Yellow highlights on a question's text, shared by the questions page
/// (bank) and the lecture MCQ page. A highlight is saved per student and
/// per question in AppProvider, as a position range token
/// (`__range__:start:end`); older ones are plain phrases.
class QuestionHighlights {
  QuestionHighlights._();

  static const String rangePrefix = '__range__:';

  static String encode(int start, int end) => '$rangePrefix$start:$end';

  static TextFormatRange? decode(String value, String text) {
    if (!value.startsWith(rangePrefix)) return null;
    final parts = value.substring(rangePrefix.length).split(':');
    if (parts.length != 2) return null;
    final start = int.tryParse(parts[0]);
    final end = int.tryParse(parts[1]);
    if (start == null ||
        end == null ||
        start < 0 ||
        end <= start ||
        start >= text.length) {
      return null;
    }
    final safeEnd = end.clamp(start + 1, text.length).toInt();
    return TextFormatRange(
        start: start, end: safeEnd, text: text.substring(start, safeEnd));
  }

  /// Where old phrase highlights appear in [text] (no overlaps).
  static List<TextFormatRange> findPhraseRanges(
      String text, List<String> phrases) {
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

  /// Saves [start, end) of [text] as a highlight, merged with the saved
  /// ranges it touches.
  static void save(
    AppProvider provider, {
    required int questionId,
    required String text,
    required List<String> highlights,
    required TextFormatRange selected,
  }) {
    var mergedStart = selected.start.clamp(0, text.length).toInt();
    var mergedEnd = selected.end.clamp(mergedStart + 1, text.length).toInt();
    final toRemove = <String>[];

    for (final item in highlights) {
      final existing = decode(item, text);
      if (existing == null) continue;
      if (mergedStart > existing.end || existing.start > mergedEnd) continue;
      toRemove.add(item);
      mergedStart = mergedStart < existing.start ? mergedStart : existing.start;
      mergedEnd = mergedEnd > existing.end ? mergedEnd : existing.end;
    }

    final encoded = encode(mergedStart, mergedEnd);
    if (toRemove.isEmpty && highlights.contains(encoded)) return;

    for (final item in toRemove) {
      provider.removeHighlight(questionId, item);
    }
    provider.addHighlight(questionId, encoded);
  }

  // Erase exactly the word under the touch point, not the whole saved
  // range it happens to belong to. A single brush stroke can cover
  // several words as ONE saved range, so deleting that entire range
  // whenever any word inside it is touched would wipe out all of them
  // at once. Instead, "punch a hole" the size of the touched word out
  // of whichever saved range(s) it overlaps, and keep the remaining
  // left/right portions as their own ranges.
  static void erase(
    AppProvider provider, {
    required int questionId,
    required String text,
    required List<String> highlights,
    required TextFormatRange selected,
  }) {
    final eraseStart = selected.start.clamp(0, text.length).toInt();
    final eraseEnd = selected.end.clamp(eraseStart + 1, text.length).toInt();

    for (final item in highlights) {
      final existing = decode(item, text);
      if (existing != null) {
        final overlapStart =
            eraseStart > existing.start ? eraseStart : existing.start;
        final overlapEnd = eraseEnd < existing.end ? eraseEnd : existing.end;
        if (overlapStart >= overlapEnd) continue;

        provider.removeHighlight(questionId, item);
        if (existing.start < overlapStart) {
          provider.addHighlight(
              questionId, encode(existing.start, overlapStart));
        }
        if (overlapEnd < existing.end) {
          provider.addHighlight(questionId, encode(overlapEnd, existing.end));
        }
        continue;
      }

      if (item.isEmpty || item.startsWith(rangePrefix)) continue;
      if (findPhraseRanges(text, [item]).any(
        (range) => eraseStart < range.end && range.start < eraseEnd,
      )) {
        provider.removeHighlight(questionId, item);
      }
    }
  }

  /// [text] with the [highlights] painted yellow.
  static Widget richText(
    String text,
    List<String> highlights,
    double fontSize, {
    Color textColor = const Color(0xFF191C1D),
    TextAlign textAlign = TextAlign.left,
    TextDirection textDirection = TextDirection.ltr,
    bool isSelectable = true,
    void Function(TextSelection, SelectionChangedCause?)? onSelectionChanged,
  }) {
    TextStyle baseStyle([Color? color]) => TextStyle(
          color: color ?? textColor,
          fontSize: fontSize,
          fontWeight: FontWeight.w500,
          height: 1.5,
          fontFamily: 'Cairo',
        );

    final highlightStyle = baseStyle(const Color(0xFF111827)).copyWith(
      backgroundColor: const Color(0xFFFEF08A).withValues(alpha: 0.88),
    );

    if (highlights.isEmpty) {
      if (isSelectable) {
        return SelectableText(
          text,
          style: baseStyle(),
          textAlign: textAlign,
          textDirection: textDirection,
          onSelectionChanged: onSelectionChanged,
        );
      }
      return Text(
        text,
        style: baseStyle(),
        textAlign: textAlign,
        textDirection: textDirection,
      );
    }

    final List<TextFormatRange> rawRanges = [];
    final legacyHighlights = <String>[];
    for (final item in highlights) {
      final range = decode(item, text);
      if (range != null) {
        rawRanges.add(range);
      } else if (item.trim().isNotEmpty) {
        legacyHighlights.add(item);
      }
    }
    rawRanges.addAll(findPhraseRanges(text, legacyHighlights));

    // IMPORTANT: previously, any range that overlapped an already-accepted
    // range was silently skipped and never painted, even though it stayed
    // in the saved highlight data. That's why some highlighted words never
    // showed any color. Instead of dropping overlapping ranges, merge them
    // into a single continuous span so every saved highlight is guaranteed
    // to be visible.
    rawRanges.sort((a, b) => a.start.compareTo(b.start));
    final List<TextFormatRange> highlightRanges = [];
    for (final range in rawRanges) {
      final safeStart = range.start.clamp(0, text.length).toInt();
      if (safeStart >= text.length) continue;
      final safeEnd = range.end.clamp(safeStart + 1, text.length).toInt();
      if (highlightRanges.isNotEmpty && safeStart <= highlightRanges.last.end) {
        final last = highlightRanges.last;
        final mergedEnd = safeEnd > last.end ? safeEnd : last.end;
        highlightRanges[highlightRanges.length - 1] = TextFormatRange(
          start: last.start,
          end: mergedEnd,
          text: text.substring(last.start, mergedEnd),
        );
      } else {
        highlightRanges.add(TextFormatRange(
          start: safeStart,
          end: safeEnd,
          text: text.substring(safeStart, safeEnd),
        ));
      }
    }

    final List<TextSpan> spans = [];
    int currentPos = 0;
    for (final range in highlightRanges) {
      if (range.start >= text.length) continue;
      final safeEnd = range.end.clamp(range.start + 1, text.length).toInt();
      if (range.start > currentPos) {
        spans.add(TextSpan(
          text: text.substring(currentPos, range.start),
          style: baseStyle(),
        ));
      }
      spans.add(TextSpan(
        text: text.substring(range.start, safeEnd),
        style: highlightStyle,
      ));
      currentPos = safeEnd;
    }

    if (currentPos < text.length) {
      spans.add(TextSpan(
        text: text.substring(currentPos),
        style: baseStyle(),
      ));
    }
    if (!isSelectable) {
      return Text.rich(
        TextSpan(style: baseStyle(), children: spans),
        textAlign: textAlign,
        textDirection: textDirection,
      );
    }
    return SelectableText.rich(
      TextSpan(style: baseStyle(), children: spans),
      textAlign: textAlign,
      textDirection: textDirection,
      onSelectionChanged: onSelectionChanged,
    );
  }
}

/// Drag-to-highlight surface: maps a touch/pen position to a character offset
/// in the paragraph, snaps it to word boundaries and reports one [start, end)
/// range when the gesture ends.
class BrushSelectableText extends StatefulWidget {
  final String text;
  final bool previewEnabled;
  final void Function(int start, int end) onCommit;
  final Widget Function(List<String> previewTokens) builder;
  final String Function(int start, int end) encodeRange;

  const BrushSelectableText({
    super.key,
    required this.text,
    required this.previewEnabled,
    required this.onCommit,
    required this.builder,
    required this.encodeRange,
  });

  @override
  State<BrushSelectableText> createState() => _BrushSelectableTextState();
}

class _BrushSelectableTextState extends State<BrushSelectableText> {
  final GlobalKey _key = GlobalKey();
  int? _start;
  int? _end;

  RenderParagraph? _findParagraph() {
    RenderParagraph? found;
    void visit(RenderObject node) {
      if (found != null) return;
      if (node is RenderParagraph) {
        found = node;
        return;
      }
      node.visitChildren(visit);
    }

    final root = _key.currentContext?.findRenderObject();
    if (root != null) visit(root);
    return found;
  }

  TextRange? _wordAt(Offset globalPosition) {
    final paragraph = _findParagraph();
    if (paragraph == null || widget.text.isEmpty) return null;
    final local = paragraph.globalToLocal(globalPosition);
    final pos = paragraph.getPositionForOffset(local);
    final offset = pos.offset.clamp(0, widget.text.length - 1).toInt();
    final word = paragraph.getWordBoundary(TextPosition(offset: offset));
    if (word.isCollapsed) return TextRange(start: offset, end: offset + 1);
    return word;
  }

  void _extend(Offset globalPosition) {
    final word = _wordAt(globalPosition);
    if (word == null) return;
    setState(() {
      _start = _start == null
          ? word.start
          : (word.start < _start! ? word.start : _start);
      _end = _end == null ? word.end : (word.end > _end! ? word.end : _end);
    });
  }

  void _finish() {
    final start = _start;
    final end = _end;
    setState(() {
      _start = null;
      _end = null;
    });
    if (start != null && end != null && end > start) {
      widget.onCommit(start, end);
    }
  }

  @override
  Widget build(BuildContext context) {
    final start = _start;
    final end = _end;
    final preview = widget.previewEnabled && start != null && end != null
        ? [widget.encodeRange(start, end)]
        : const <String>[];
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (d) => _extend(d.globalPosition),
      onTapUp: (_) => _finish(),
      onTapCancel: () => setState(() {
        _start = null;
        _end = null;
      }),
      onPanStart: (d) => _extend(d.globalPosition),
      onPanUpdate: (d) => _extend(d.globalPosition),
      onPanEnd: (_) => _finish(),
      onPanCancel: () => setState(() {
        _start = null;
        _end = null;
      }),
      child: KeyedSubtree(key: _key, child: widget.builder(preview)),
    );
  }
}
