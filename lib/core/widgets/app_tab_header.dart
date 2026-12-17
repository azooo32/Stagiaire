import 'package:flutter/material.dart';

/// The purple header of the bottom-bar tabs (المواد، المفضلة، استكشف،
/// العملي). Same measures everywhere, taken from المفضلة: a 48dp title row
/// 2dp under the status bar, 8dp below it, title 17 bold, corners 24.
class AppTabHeader extends StatelessWidget {
  /// Centred title; use [AppTabHeader.titleText] for plain text.
  final Widget title;

  /// Icon buttons on the reading-start side (right in Arabic).
  final List<Widget> start;

  /// Icon buttons on the other side.
  final List<Widget> end;

  /// More header content under the title row (e.g. a search field).
  final Widget? bottom;

  final bool dark;

  const AppTabHeader({
    super.key,
    required this.title,
    required this.dark,
    this.start = const [],
    this.end = const [],
    this.bottom,
  });

  static const double rowHeight = 48;
  static const double titleSize = 17;

  static const List<Color> gradientLight = [Color(0xFF7B5EFF), Color(0xFF5B3EEF)];
  static const List<Color> gradientDark = [Color(0xFF6047D6), Color(0xFF4930B6)];

  static Widget titleText(String text) => Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w800,
          fontSize: titleSize,
          fontFamily: 'Cairo',
        ),
      );

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    // The title stays centred: keep the same room on both sides.
    final side = rowHeight *
        (start.length > end.length ? start.length : end.length).toDouble();
    return Container(
      width: double.infinity,
      padding: EdgeInsets.only(
        top: top + 2,
        bottom: bottom == null ? 8 : 14,
        left: 16,
        right: 16,
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: dark ? gradientDark : gradientLight,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(24),
          bottomRight: Radius.circular(24),
        ),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          height: rowHeight,
          child: Stack(alignment: Alignment.center, children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: side + 4),
              child: Center(child: title),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Row(mainAxisSize: MainAxisSize.min, children: start),
            ),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Row(mainAxisSize: MainAxisSize.min, children: end),
            ),
          ]),
        ),
        if (bottom != null) ...[
          const SizedBox(height: 8),
          bottom!,
        ],
      ]),
    );
  }
}
