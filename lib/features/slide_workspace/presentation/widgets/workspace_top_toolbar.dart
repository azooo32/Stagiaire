import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../domain/entities/slide_workspace_models.dart';
import '../controllers/slide_workspace_controller.dart';
import 'pdf_lecture_recording_bar.dart';
import 'slide_workspace_chrome.dart';

class WorkspaceLogo extends StatelessWidget {
  final Color color;
  final double width;
  final double height;
  final Alignment alignment;

  const WorkspaceLogo({
    super.key,
    required this.color,
    required this.width,
    required this.height,
    this.alignment = Alignment.centerLeft,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: ColorFiltered(
        colorFilter: ColorFilter.mode(color, BlendMode.modulate),
        child: Image.asset(
          'assets/Picsart_26-07-13_19-40-06-144.png',
          fit: BoxFit.contain,
          alignment: alignment,
          filterQuality: FilterQuality.high,
          errorBuilder: (_, __, ___) => FittedBox(
            fit: BoxFit.scaleDown,
            alignment: alignment,
            child: const Text(
              '.Stagiaire',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w900,
                fontSize: 22,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class WorkspaceTopToolbar extends StatelessWidget {
  final SlideWorkspaceController controller;
  final String stationName;
  final bool compact;
  final bool isDark;
  final bool showBrand;
  final bool showAddSlideButton;
  final int zoomPercent;
  final VoidCallback? onZoomTap;
  final VoidCallback? onZoomOut;
  final VoidCallback? onZoomIn;
  final VoidCallback onBack;
  final VoidCallback? onAddSlide;
  final VoidCallback? onReorderSlides;
  final VoidCallback? onRefreshCache;
  final bool isRefreshing;
  final bool showLaserTool;
  final VoidCallback? onRecordLecture;
  final bool isRecordingLecture;
  final bool isOwner;

  /// Lecture recording controls shown in the header between the brand and
  /// the tools (tablets only; phones keep the floating bar at the bottom).
  final Widget? recordingBar;

  /// PDF header: no study-mode eye, no zoom buttons / zoom % (pinch zoom
  /// shows a short indicator instead), back arrow pointing right, undo/redo
  /// actions swapped for RTL, and the refresh button only when it works.
  final bool pdfStyle;

  /// "⋮" menu shown where the zoom % was (PDF): its items and selection.
  final PopupMenuItemBuilder<String>? menuItemsBuilder;
  final ValueChanged<String>? onMenuSelected;

  /// Study-timer countdown shown with the tools while it runs (PDF).
  final Widget? timerChip;

  /// Page thumbnails button, next to the "⋮" menu (PDF). [pagesOpen] shows
  /// it pressed while the thumbnails panel is open.
  final VoidCallback? onPagesTap;
  final bool pagesOpen;

  const WorkspaceTopToolbar({
    super.key,
    required this.controller,
    required this.stationName,
    required this.compact,
    required this.isDark,
    this.showBrand = true,
    this.showAddSlideButton = true,
    this.zoomPercent = 100,
    this.onZoomTap,
    this.onZoomOut,
    this.onZoomIn,
    required this.onBack,
    this.onAddSlide,
    this.onReorderSlides,
    this.onRefreshCache,
    this.isRefreshing = false,
    this.showLaserTool = false,
    this.onRecordLecture,
    this.isRecordingLecture = false,
    this.isOwner = false,
    this.recordingBar,
    this.pdfStyle = false,
    this.menuItemsBuilder,
    this.onMenuSelected,
    this.timerChip,
    this.onPagesTap,
    this.pagesOpen = false,
  });

  bool get _showRefresh => !pdfStyle || onRefreshCache != null;

  bool get _hasMenu => menuItemsBuilder != null;

  /// The "⋮" menu, with the page thumbnails button just before it.
  Widget _menuButton({required double iconExtent, required double iconSize}) {
    final menu = _moreMenu(iconExtent: iconExtent, iconSize: iconSize);
    if (onPagesTap == null) return menu;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      _pagesButton(iconExtent: iconExtent, iconSize: iconSize),
      const SizedBox(width: 4),
      menu,
    ]);
  }

  Widget _pagesButton({required double iconExtent, required double iconSize}) {
    return Tooltip(
      message: 'الصفحات',
      child: InkWell(
        onTap: onPagesTap,
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: iconExtent,
          height: iconExtent,
          decoration: BoxDecoration(
            color: pagesOpen
                ? workspacePurple.withValues(alpha: isDark ? 0.30 : 0.12)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            pagesOpen
                ? Icons.view_sidebar_rounded
                : Icons.view_sidebar_outlined,
            size: iconSize + 2,
            color: pagesOpen
                ? (isDark ? const Color(0xFFB9A8FF) : workspacePurple)
                : _foreground,
          ),
        ),
      ),
    );
  }

  Widget _moreMenu({required double iconExtent, required double iconSize}) {
    return PopupMenuButton<String>(
      tooltip: 'المزيد',
      offset: Offset(0, iconExtent + 6),
      color: isDark ? const Color(0xFF242038) : Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isDark ? const Color(0xFF3A3358) : const Color(0xFFE6E1F3),
        ),
      ),
      onSelected: onMenuSelected,
      itemBuilder: menuItemsBuilder!,
      child: SizedBox(
        width: iconExtent,
        height: iconExtent,
        child: Icon(Icons.more_vert_rounded,
            size: iconSize + 2, color: _foreground),
      ),
    );
  }

  /// Zoom -/+ buttons (slides only).
  List<Widget> _zoomControls({
    required double iconExtent,
    required double iconSize,
  }) =>
      pdfStyle
          ? const []
          : [
              _zoomGroup(iconExtent: iconExtent, iconSize: iconSize),
              const SizedBox(width: 10),
            ];

  /// What follows undo/redo in the tools row: zoom % (slides) or the timer
  /// countdown + "⋮" menu (PDF).
  List<Widget> _endTools({
    required double iconExtent,
    required double iconSize,
  }) =>
      pdfStyle
          ? [
              if (timerChip != null) ...[
                const SizedBox(width: 10),
                timerChip!,
              ],
              if (_hasMenu) ...[
                const SizedBox(width: 6),
                _menuButton(iconExtent: iconExtent, iconSize: iconSize),
              ],
            ]
          : [const SizedBox(width: 12), _zoomPercent()];

  /// Refresh / reorder / back at the end of the first row.
  List<Widget> _trailingButtons({
    required double iconExtent,
    required double iconSize,
    required double gap,
  }) =>
      [
        if (_showRefresh) ...[
          _refreshButton(iconExtent: iconExtent, iconSize: iconSize),
          SizedBox(width: gap),
        ],
        _reorderButton(iconExtent: iconExtent, iconSize: iconSize),
        if (onReorderSlides != null) SizedBox(width: gap),
        _backButton(iconExtent: iconExtent, iconSize: iconSize),
      ];

  static const _toolOrder = [
    WorkspaceTool.pen,
    WorkspaceTool.highlighter,
    WorkspaceTool.eraser,
  ];

  static const _toolIcons = {
    WorkspaceTool.pen: (Icons.edit_outlined, 'Pen'),
    WorkspaceTool.highlighter: (Icons.border_color_outlined, 'Highlighter'),
    WorkspaceTool.eraser: (Icons.crop_16_9_rounded, 'Eraser'),
    WorkspaceTool.shape: (Icons.category_outlined, 'Shapes'),
    WorkspaceTool.text: (Icons.text_fields_rounded, 'Text'),
    WorkspaceTool.laserDot: (Icons.adjust_rounded, 'Laser Dot'),
    WorkspaceTool.laserTrail: (Icons.auto_fix_high_rounded, 'Vanishing Laser'),
  };

  static const _colors = [
    Colors.black,
    workspacePurple,
    Colors.red,
    Colors.blue,
    Colors.green,
  ];

  bool get _showDrawingOptions =>
      controller.selectedTool == WorkspaceTool.pen ||
      controller.selectedTool == WorkspaceTool.highlighter ||
      controller.selectedTool == WorkspaceTool.eraser ||
      controller.selectedTool == WorkspaceTool.shape;

  bool get _showLaserOptions =>
      showLaserTool &&
      (controller.selectedTool == WorkspaceTool.laserDot ||
          controller.selectedTool == WorkspaceTool.laserTrail);

  /// Pen options (colors + stroke) or the laser size control.
  bool get _hasToolOptions => _showDrawingOptions || _showLaserOptions;

  Color get _foreground => isDark ? Colors.white : workspaceInk;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final isLargeLandscape =
        media.orientation == Orientation.landscape && media.size.width >= 900;
    final isLargePortrait =
        media.orientation == Orientation.portrait && media.size.width >= 760;
    final isPhone = media.size.width < 600;
    final iconExtent = isPhone ? 28.0 : (isLargeLandscape ? 34.0 : 36.0);
    final iconSize = isPhone ? 16.0 : 18.0;

    if (isLargeLandscape) {
      if (recordingBar != null) {
        return _buildLandscapeRecording(context,
            iconExtent: iconExtent, iconSize: iconSize);
      }
      return _buildLandscape(context, iconExtent: iconExtent, iconSize: iconSize);
    }

    if (recordingBar != null && !isPhone) {
      return _buildPortraitRecording(
        context,
        isLargePortrait: isLargePortrait,
        iconExtent: iconExtent,
        iconSize: iconSize,
      );
    }

    return _buildPortrait(
      context,
      isPhone: isPhone,
      isLargePortrait: isLargePortrait,
      iconExtent: iconExtent,
      iconSize: iconSize,
    );
  }

  Widget _buildLandscape(
    BuildContext context, {
    required double iconExtent,
    required double iconSize,
  }) {
    return SizedBox(
      height: 64,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
        child: Row(
          children: [
            if (showBrand) _brand(width: 112, height: 34),
            if (showBrand) const SizedBox(width: 24),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _toolGroup(
                        context,
                        iconExtent: iconExtent,
                        iconSize: iconSize,
                        includeColors: _showDrawingOptions,
                      ),
                      const SizedBox(width: 10),
                      if (_showDrawingOptions) ...[
                        _strokeWidthGroup(
                            iconExtent: iconExtent, iconSize: iconSize),
                        const SizedBox(width: 10),
                      ],
                      if (_showLaserOptions) ...[
                        _laserSizeGroup(
                            iconExtent: iconExtent, iconSize: iconSize),
                        const SizedBox(width: 10),
                      ],
                      ..._zoomControls(
                          iconExtent: iconExtent, iconSize: iconSize),
                      _historyButtons(
                          iconExtent: iconExtent, iconSize: iconSize),
                      ..._endTools(iconExtent: iconExtent, iconSize: iconSize),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 16),
            ..._trailingButtons(
                iconExtent: iconExtent, iconSize: iconSize, gap: 8),
          ],
        ),
      ),
    );
  }

  // ── Width estimates (only used to decide 1 or 2 header rows) ──────────

  int get _toolIconCount =>
      _toolOrder.length +
      (showLaserTool ? 1 : 0) +
      (onRecordLecture != null ? 1 : 0) +
      (onAddSlide != null && showAddSlideButton ? 1 : 0) +
      (pdfStyle ? 1 : 2); // add image (+ study mode on slides)

  double _toolGroupWidth(double iconExtent, {required bool includeColors}) =>
      (compact ? 8 : 14) +
      2 +
      _toolIconCount * iconExtent +
      (includeColors ? 15 + (_colors.length + 1) * 29 : 0);

  double _strokeGroupWidth(double iconExtent) => 8 + 2 * iconExtent + 24;

  double _zoomGroupWidth(double iconExtent) => 8 + 2 * iconExtent;

  static const double _zoomPercentWidth = 56;
  static const double _timerChipWidth = 92;

  /// Width of what follows the tool options in the tools row.
  double _endToolsWidth(double iconExtent) => pdfStyle
      ? 2 * iconExtent +
          (timerChip != null ? 10 + _timerChipWidth : 0) +
          (_hasMenu ? 6 + iconExtent : 0) +
          (_hasMenu && onPagesTap != null ? 4 + iconExtent : 0)
      : _zoomGroupWidth(iconExtent) +
          10 +
          2 * iconExtent +
          12 +
          _zoomPercentWidth;

  /// Large landscape while recording: brand, recording bar, tools. The pen
  /// colors / stroke move to a second row only when they don't fit.
  Widget _buildLandscapeRecording(
    BuildContext context, {
    required double iconExtent,
    required double iconSize,
  }) {
    const firstRowHeight = 64.0;
    const secondRowHeight = 52.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final fixedWidth = 36 +
            (showBrand ? 112 + 20 : 0) +
            PdfLectureRecordingBar.denseWidth +
            16 +
            16 +
            (_showRefresh ? iconExtent + 8 : 0) +
            (onReorderSlides != null ? iconExtent + 8 : 0) +
            iconExtent; // back
        final available = constraints.maxWidth - fixedWidth;
        final optionsWidth = _showDrawingOptions
            ? _toolGroupWidth(iconExtent, includeColors: true) -
                _toolGroupWidth(iconExtent, includeColors: false) +
                _strokeGroupWidth(iconExtent) +
                10
            : (_showLaserOptions ? _laserGroupWidth(iconExtent) + 10 : 0);
        final oneRowTools = _toolGroupWidth(iconExtent, includeColors: false) +
            optionsWidth +
            10 +
            _endToolsWidth(iconExtent);
        // Allow a slight shrink before wrapping to a second row.
        final optionsInline =
            _hasToolOptions && oneRowTools * 0.9 <= available;
        final optionsBelow = _hasToolOptions && !optionsInline;
        final drawingInline = _showDrawingOptions && optionsInline;
        final laserInline = _showLaserOptions && optionsInline;

        return SizedBox(
          height: firstRowHeight + (optionsBelow ? secondRowHeight : 0),
          child: Column(
            children: [
              SizedBox(
                height: firstRowHeight,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
                  child: Row(
                    children: [
                      if (showBrand) _brand(width: 112, height: 34),
                      if (showBrand) const SizedBox(width: 20),
                      recordingBar!,
                      const SizedBox(width: 16),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _toolGroup(
                                  context,
                                  iconExtent: iconExtent,
                                  iconSize: iconSize,
                                  includeColors: drawingInline,
                                ),
                                const SizedBox(width: 10),
                                if (drawingInline) ...[
                                  _strokeWidthGroup(
                                      iconExtent: iconExtent,
                                      iconSize: iconSize),
                                  const SizedBox(width: 10),
                                ],
                                if (laserInline) ...[
                                  _laserSizeGroup(
                                      iconExtent: iconExtent,
                                      iconSize: iconSize),
                                  const SizedBox(width: 10),
                                ],
                                ..._zoomControls(
                                    iconExtent: iconExtent,
                                    iconSize: iconSize),
                                _historyButtons(
                                    iconExtent: iconExtent,
                                    iconSize: iconSize),
                                ..._endTools(iconExtent: iconExtent, iconSize: iconSize),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      ..._trailingButtons(
                          iconExtent: iconExtent, iconSize: iconSize, gap: 8),
                    ],
                  ),
                ),
              ),
              if (optionsBelow)
                SizedBox(
                  height: secondRowHeight,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: _toolOptions(
                            iconExtent: iconExtent,
                            iconSize: iconSize,
                            isPhone: false,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// Tablet portrait while recording: brand + recording bar + undo/back on
  /// the first row; tools, zoom and pen options on the second.
  Widget _buildPortraitRecording(
    BuildContext context, {
    required bool isLargePortrait,
    required double iconExtent,
    required double iconSize,
  }) {
    const firstRowHeight = 56.0;
    const secondRowHeight = 52.0;

    return SizedBox(
      height: firstRowHeight + secondRowHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: [
            SizedBox(
              height: firstRowHeight,
              child: Row(
                children: [
                  if (showBrand)
                    _brand(
                      width: isLargePortrait ? 112 : 104,
                      height: isLargePortrait ? 34 : 32,
                    ),
                  if (showBrand) const SizedBox(width: 18),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: recordingBar!,
                      ),
                    ),
                  ),
                  if (timerChip != null) ...[
                    const SizedBox(width: 10),
                    timerChip!,
                  ],
                  const SizedBox(width: 10),
                  _historyButtons(iconExtent: iconExtent, iconSize: iconSize),
                  if (_hasMenu) ...[
                    const SizedBox(width: 6),
                    _menuButton(iconExtent: iconExtent, iconSize: iconSize),
                  ],
                  const SizedBox(width: 8),
                  ..._trailingButtons(
                      iconExtent: iconExtent, iconSize: iconSize, gap: 8),
                ],
              ),
            ),
            SizedBox(
              height: secondRowHeight,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _toolGroup(
                        context,
                        iconExtent: iconExtent,
                        iconSize: iconSize,
                        includeColors: false,
                      ),
                      if (!pdfStyle) ...[
                        const SizedBox(width: 10),
                        _zoomGroup(iconExtent: iconExtent, iconSize: iconSize),
                        const SizedBox(width: 6),
                        _zoomPercent(),
                      ],
                      if (_hasToolOptions) ...[
                        const SizedBox(width: 10),
                        ..._toolOptions(
                          iconExtent: iconExtent,
                          iconSize: iconSize,
                          isPhone: false,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPortrait(
    BuildContext context, {
    required bool isPhone,
    required bool isLargePortrait,
    required double iconExtent,
    required double iconSize,
  }) {
    final firstRowHeight = isPhone ? 44.0 : 56.0;
    final secondRowHeight = isPhone ? 44.0 : 52.0;

    if (isLargePortrait) {
      return SizedBox(
        height: firstRowHeight + (_hasToolOptions ? secondRowHeight : 0),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            children: [
              SizedBox(
                height: firstRowHeight,
                child: Row(
                  children: [
                    if (showBrand) _brand(width: 112, height: 34),
                    if (showBrand) const SizedBox(width: 18),
                    _toolGroup(
                      context,
                      iconExtent: iconExtent,
                      iconSize: iconSize,
                      includeColors: false,
                    ),
                    const Spacer(),
                    if (!pdfStyle) ...[
                      _zoomGroup(
                        iconExtent: iconExtent,
                        iconSize: iconSize,
                        showPercentInside: true,
                      ),
                      const SizedBox(width: 10),
                    ],
                    if (timerChip != null) ...[
                      timerChip!,
                      const SizedBox(width: 10),
                    ],
                    _historyButtons(iconExtent: iconExtent, iconSize: iconSize),
                    if (_hasMenu) ...[
                      const SizedBox(width: 6),
                      _menuButton(iconExtent: iconExtent, iconSize: iconSize),
                    ],
                    const SizedBox(width: 8),
                    ..._trailingButtons(
                        iconExtent: iconExtent, iconSize: iconSize, gap: 8),
                  ],
                ),
              ),
              if (_hasToolOptions)
                SizedBox(
                  height: secondRowHeight,
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: _toolOptions(
                          iconExtent: iconExtent,
                          iconSize: iconSize,
                          isPhone: false,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    return SizedBox(
      height: firstRowHeight + (_hasToolOptions ? secondRowHeight : 0),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: isPhone ? 6 : 16),
        child: Column(
          children: [
            SizedBox(
              height: firstRowHeight,
              child: Row(
                children: [
                  // Phones: the running timer takes the brand's place.
                  if (isPhone && timerChip != null) ...[
                    timerChip!,
                    const SizedBox(width: 6),
                  ] else if (showBrand) ...[
                    _brand(
                      width: isPhone ? 64 : 104,
                      height: isPhone ? 29 : 32,
                    ),
                    SizedBox(width: isPhone ? 8 : 22),
                  ],
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: _toolGroup(
                          context,
                          iconExtent: iconExtent,
                          iconSize: iconSize,
                          includeColors: false,
                        ),
                      ),
                    ),
                  ),
                  if (!isPhone && timerChip != null) ...[
                    const SizedBox(width: 10),
                    timerChip!,
                  ],
                  SizedBox(width: isPhone ? 2 : 10),
                  _historyButtons(iconExtent: iconExtent, iconSize: iconSize),
                  if (_hasMenu) ...[
                    SizedBox(width: isPhone ? 0 : 6),
                    _menuButton(iconExtent: iconExtent, iconSize: iconSize),
                  ],
                  SizedBox(width: isPhone ? 2 : 8),
                  ..._trailingButtons(
                      iconExtent: iconExtent,
                      iconSize: iconSize,
                      gap: isPhone ? 2 : 8),
                ],
              ),
            ),
            if (_hasToolOptions)
              SizedBox(
                height: secondRowHeight,
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ..._toolOptions(
                          iconExtent: iconExtent,
                          iconSize: iconSize,
                          isPhone: isPhone,
                        ),
                        if (!pdfStyle) ...[
                          SizedBox(width: isPhone ? 6 : 10),
                          _zoomGroup(
                              iconExtent: iconExtent, iconSize: iconSize),
                          SizedBox(width: isPhone ? 7 : 12),
                          _zoomPercent(),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _brand({required double width, required double height}) {
    return WorkspaceLogo(
      color: isDark ? const Color(0xFF8B75FF) : workspacePurple,
      width: width,
      height: height,
    );
  }

  Widget _toolGroup(
    BuildContext context, {
    required double iconExtent,
    required double iconSize,
    required bool includeColors,
  }) {
    return ToolbarCapsule(
      isDark: isDark,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 4 : 7,
        vertical: compact ? 3 : 5,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final tool in _toolOrder)
            WorkspaceIconButton(
              icon: _toolIcons[tool]!.$1,
              tooltip: _toolIcons[tool]!.$2,
              selected: controller.selectedTool == tool,
              foregroundColor: _foreground,
              size: iconExtent,
              iconSize: iconSize,
              onTap: () => controller.selectTool(tool),
            ),
          if (showLaserTool)
            PopupMenuButton<WorkspaceTool>(
              tooltip: 'أداة الليزر',
              offset: const Offset(0, 42),
              color: isDark ? const Color(0xFF242038) : Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              onSelected: (tool) {
                controller.selectTool(tool);
              },
              itemBuilder: (ctx) => [
                PopupMenuItem(
                  value: WorkspaceTool.laserDot,
                  child: Directionality(
                    textDirection: TextDirection.rtl,
                    child: Row(
                      children: [
                        const Icon(Icons.adjust_rounded, color: Colors.redAccent, size: 18),
                        const SizedBox(width: 8),
                        Text(
                          'مؤشر ليزري وميضي (Dot)',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                        if (controller.selectedTool == WorkspaceTool.laserDot) ...[
                          const Spacer(),
                          const Icon(Icons.check, size: 16, color: Color(0xFF7C5CFC)),
                        ],
                      ],
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: WorkspaceTool.laserTrail,
                  child: Directionality(
                    textDirection: TextDirection.rtl,
                    child: Row(
                      children: [
                        const Icon(Icons.auto_fix_high_rounded, color: Colors.redAccent, size: 18),
                        const SizedBox(width: 8),
                        Text(
                          'قلم ليزري متلاشي (Trail)',
                          style: TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                        if (controller.selectedTool == WorkspaceTool.laserTrail) ...[
                          const Spacer(),
                          const Icon(Icons.check, size: 16, color: Color(0xFF7C5CFC)),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
              child: WorkspaceIconButton(
                icon: controller.selectedTool == WorkspaceTool.laserTrail
                    ? Icons.auto_fix_high_rounded
                    : Icons.adjust_rounded,
                tooltip: 'أداة الليزر',
                selected: controller.selectedTool == WorkspaceTool.laserDot ||
                    controller.selectedTool == WorkspaceTool.laserTrail,
                foregroundColor: (controller.selectedTool == WorkspaceTool.laserDot ||
                        controller.selectedTool == WorkspaceTool.laserTrail)
                    ? const Color(0xFFFF3B30)
                    : _foreground,
                size: iconExtent,
                iconSize: iconSize,
                onTap: () {
                  if (controller.selectedTool == WorkspaceTool.laserDot) {
                    controller.selectTool(WorkspaceTool.laserTrail);
                  } else if (controller.selectedTool == WorkspaceTool.laserTrail) {
                    controller.selectTool(WorkspaceTool.pan);
                  } else {
                    controller.selectTool(WorkspaceTool.laserDot);
                  }
                },
              ),
            ),
          if (onRecordLecture != null)
            WorkspaceIconButton(
              icon: isRecordingLecture ? Icons.mic_rounded : Icons.mic_none_rounded,
              tooltip: isRecordingLecture ? 'جاري تسجيل الشرح' : 'تسجيل شرح للمحاضرة',
              selected: isRecordingLecture,
              foregroundColor: isRecordingLecture ? const Color(0xFFFF3B30) : _foreground,
              size: iconExtent,
              iconSize: iconSize,
              onTap: onRecordLecture,
            ),
          if (onAddSlide != null && showAddSlideButton)
            WorkspaceIconButton(
              icon: Icons.add_box_outlined,
              tooltip: 'Add slide',
              foregroundColor: _foreground,
              size: iconExtent,
              iconSize: iconSize,
              onTap: onAddSlide,
            ),
          if (!pdfStyle) // study mode eye: slides only
            WorkspaceIconButton(
              icon: controller.isStudyMode
                  ? Icons.visibility_rounded
                  : Icons.visibility_off_rounded,
              tooltip:
                  controller.isStudyMode ? 'Study mode on' : 'Study mode off',
              selected: !controller.isStudyMode,
              foregroundColor: _foreground,
              size: iconExtent,
              iconSize: iconSize,
              onTap: controller.toggleStudyMode,
            ),
          WorkspaceIconButton(
            icon: Icons.image_search_outlined,
            tooltip: 'Add image to workspace',
            foregroundColor: _foreground,
            size: iconExtent,
            iconSize: iconSize,
            onTap: () async {
              final source = await showModalBottomSheet<ImageSource>(
                context: context,
                backgroundColor: isDark ? const Color(0xFF1E1B30) : Colors.white,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
                ),
                builder: (sheetCtx) => SafeArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        leading: Icon(Icons.camera_alt_outlined, color: isDark ? Colors.white : Colors.black87),
                        title: Text('Take Photo', style: TextStyle(color: isDark ? Colors.white : Colors.black87)),
                        onTap: () => Navigator.pop(sheetCtx, ImageSource.camera),
                      ),
                      ListTile(
                        leading: Icon(Icons.photo_library_outlined, color: isDark ? Colors.white : Colors.black87),
                        title: Text('Choose from Gallery', style: TextStyle(color: isDark ? Colors.white : Colors.black87)),
                        onTap: () => Navigator.pop(sheetCtx, ImageSource.gallery),
                      ),
                    ],
                  ),
                ),
              );

              if (source == null) return;

              final picker = ImagePicker();
              final pickedFile = await picker.pickImage(
                source: source,
                imageQuality: 85,
                maxWidth: 1920,
                maxHeight: 1920,
              );
              if (pickedFile == null) return;

              final bytes = await pickedFile.readAsBytes();
              if (bytes.lengthInBytes > 3 * 1024 * 1024) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Please choose an image smaller than 3 MB.'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
                }
                return;
              }

              final decoded = await decodeImageFromList(bytes);

              if (context.mounted) {
                final error = await controller.addImageObject(
                  bytes,
                  pickedFile.name,
                  originalWidth: decoded.width.toDouble(),
                  originalHeight: decoded.height.toDouble(),
                );
                if (error != null && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(error), backgroundColor: Colors.redAccent),
                  );
                }
              }
            },
          ),
          if (includeColors) ...[
            const SizedBox(width: 5),
            SizedBox(
              height: 26,
              child: VerticalDivider(
                width: 10,
                thickness: 1,
                color:
                    isDark ? const Color(0xFF4A4364) : const Color(0xFFE6E1F3),
              ),
            ),
            for (final color in _colors)
              ColorDot(
                color: color,
                selected:
                    controller.selectedColor.toARGB32() == color.toARGB32(),
                onTap: () => controller.selectColor(color),
              ),
            ColorDot(
              color: Colors.pink,
              rainbow: true,
              selected: false,
              onTap: () => controller.selectColor(Colors.pink),
            ),
          ],
        ],
      ),
    );
  }

  /// Options of the selected tool: pen colors + stroke, or the laser size.
  List<Widget> _toolOptions({
    required double iconExtent,
    required double iconSize,
    required bool isPhone,
  }) {
    if (_showDrawingOptions) {
      return [
        _colorGroup(isPhone: isPhone),
        SizedBox(width: isPhone ? 6 : 10),
        _strokeWidthGroup(iconExtent: iconExtent, iconSize: iconSize),
      ];
    }
    if (_showLaserOptions) {
      return [_laserSizeGroup(iconExtent: iconExtent, iconSize: iconSize)];
    }
    return const [];
  }

  double _laserGroupWidth(double iconExtent) => 8 + 2 * iconExtent + 50;

  /// Laser size -/+ (saved on the device and in recorded laser events).
  Widget _laserSizeGroup({
    required double iconExtent,
    required double iconSize,
  }) {
    const laserRed = Color(0xFFFF3B30);
    return ToolbarCapsule(
      isDark: isDark,
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          WorkspaceIconButton(
            icon: Icons.remove_rounded,
            tooltip: 'تصغير الليزر',
            foregroundColor: _foreground,
            size: iconExtent,
            iconSize: iconSize,
            onTap: controller.canShrinkLaser ? controller.shrinkLaser : null,
          ),
          SizedBox(
            width: 50,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.adjust_rounded, color: laserRed, size: 13),
                  const SizedBox(width: 2),
                  Text(
                    '${(controller.laserSize * 100).round()}%',
                    style: const TextStyle(
                      color: laserRed,
                      fontWeight: FontWeight.w800,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
          WorkspaceIconButton(
            icon: Icons.add_rounded,
            tooltip: 'تكبير الليزر',
            foregroundColor: _foreground,
            size: iconExtent,
            iconSize: iconSize,
            onTap: controller.canGrowLaser ? controller.growLaser : null,
          ),
        ],
      ),
    );
  }

  Widget _colorGroup({required bool isPhone}) {
    return ToolbarCapsule(
      isDark: isDark,
      padding: EdgeInsets.symmetric(
        horizontal: isPhone ? 4 : 7,
        vertical: isPhone ? 5 : 7,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final color in _colors)
            ColorDot(
              color: color,
              selected: controller.selectedColor.toARGB32() == color.toARGB32(),
              onTap: () => controller.selectColor(color),
            ),
          ColorDot(
            color: Colors.pink,
            rainbow: true,
            selected: false,
            onTap: () => controller.selectColor(Colors.pink),
          ),
        ],
      ),
    );
  }

  Widget _strokeWidthGroup({
    required double iconExtent,
    required double iconSize,
  }) {
    return ToolbarCapsule(
      isDark: isDark,
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          WorkspaceIconButton(
            icon: Icons.remove_rounded,
            tooltip: 'Smaller stroke',
            foregroundColor: _foreground,
            size: iconExtent,
            iconSize: iconSize,
            onTap: () => controller.setStrokeWidth(controller.strokeWidth - 1),
          ),
          SizedBox(
            width: 24,
            child: Text(
              '${controller.strokeWidth.round()}',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: _foreground,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ),
          WorkspaceIconButton(
            icon: Icons.add_rounded,
            tooltip: 'Larger stroke',
            foregroundColor: _foreground,
            size: iconExtent,
            iconSize: iconSize,
            onTap: () => controller.setStrokeWidth(controller.strokeWidth + 1),
          ),
        ],
      ),
    );
  }

  Widget _zoomGroup({
    required double iconExtent,
    required double iconSize,
    bool showPercentInside = false,
  }) {
    return ToolbarCapsule(
      isDark: isDark,
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          WorkspaceIconButton(
            icon: Icons.zoom_out_rounded,
            tooltip:
                showPercentInside ? 'Zoom out - $zoomPercent%' : 'Zoom out',
            foregroundColor: _foreground,
            size: showPercentInside ? iconExtent + 28 : iconExtent,
            iconSize: iconSize,
            label: showPercentInside ? '$zoomPercent%' : null,
            onTap: onZoomOut,
          ),
          WorkspaceIconButton(
            icon: Icons.zoom_in_rounded,
            tooltip: showPercentInside ? 'Zoom in - $zoomPercent%' : 'Zoom in',
            foregroundColor: _foreground,
            size: showPercentInside ? iconExtent + 28 : iconExtent,
            iconSize: iconSize,
            label: showPercentInside ? '$zoomPercent%' : null,
            onTap: onZoomIn,
          ),
        ],
      ),
    );
  }

  Widget _historyButtons({
    required double iconExtent,
    required double iconSize,
  }) {
    // PDF (RTL): the arrow pointing right undoes, the one pointing left redoes.
    final undo = controller.canUndo ? controller.undo : null;
    final redo = controller.canRedo ? controller.redo : null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        WorkspaceIconButton(
          icon: Icons.undo_rounded,
          tooltip: pdfStyle ? 'إعادة' : 'Undo',
          foregroundColor: _foreground,
          size: iconExtent,
          iconSize: iconSize,
          onTap: pdfStyle ? redo : undo,
        ),
        WorkspaceIconButton(
          icon: Icons.redo_rounded,
          tooltip: pdfStyle ? 'تراجع' : 'Redo',
          foregroundColor: _foreground,
          size: iconExtent,
          iconSize: iconSize,
          onTap: pdfStyle ? undo : redo,
        ),
      ],
    );
  }

  Widget _zoomPercent() {
    return Tooltip(
      message: 'Reset zoom',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onZoomTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 8),
          child: Text(
            '$zoomPercent%',
            style: TextStyle(
              color: _foreground,
              fontWeight: FontWeight.w800,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }

  Widget _reorderButton({
    required double iconExtent,
    required double iconSize,
  }) {
    if (onReorderSlides == null) return const SizedBox.shrink();
    return WorkspaceIconButton(
      icon: Icons.swap_vert_rounded,
      tooltip: 'ترتيب الشرائح',
      foregroundColor: _foreground,
      size: iconExtent,
      iconSize: iconSize,
      onTap: onReorderSlides,
    );
  }

  Widget _refreshButton({
    required double iconExtent,
    required double iconSize,
  }) {
    return Tooltip(
      message: 'تحديث الكاش وإعادة التنزيل',
      child: SizedBox(
        width: iconExtent,
        height: iconExtent,
        child: isRefreshing
            ? Center(
                child: SizedBox(
                  width: iconSize + 4,
                  height: iconSize + 4,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      isDark ? const Color(0xFF8B75FF) : workspacePurple,
                    ),
                  ),
                ),
              )
            : InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: onRefreshCache,
                child: Center(
                  child: Icon(
                    Icons.refresh_rounded,
                    size: iconSize,
                    color: _foreground,
                  ),
                ),
              ),
      ),
    );
  }

  Widget _backButton({
    required double iconExtent,
    required double iconSize,
  }) {
    return WorkspaceIconButton(
      icon: pdfStyle ? Icons.arrow_forward_rounded : Icons.arrow_back_rounded,
      tooltip: pdfStyle ? 'خروج' : 'Back',
      foregroundColor: _foreground,
      size: iconExtent,
      iconSize: iconSize,
      onTap: onBack,
    );
  }
}
