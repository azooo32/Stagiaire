import 'package:flutter/widgets.dart' show TextDirection;

final RegExp _letter = RegExp(r'\p{L}', unicode: true);

/// Right to left when the first word of [text] is Arabic, else left to
/// right. Numbers, bullets, quotes and ** before that word do not count.
TextDirection firstWordDirection(String text) {
  final first = _letter.firstMatch(text)?.group(0);
  if (first == null) return TextDirection.ltr;
  final c = first.runes.first;
  final arabic = (c >= 0x0600 && c <= 0x08FF) || (c >= 0xFB50 && c <= 0xFEFC);
  return arabic ? TextDirection.rtl : TextDirection.ltr;
}
