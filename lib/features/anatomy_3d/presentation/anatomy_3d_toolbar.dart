import 'package:flutter/material.dart';

import '../../slide_workspace/presentation/widgets/slide_workspace_chrome.dart';
import 'anatomy_3d_session.dart';

/// 3D chrome shown while a 3D box is open.
///
/// Phones: one bar at the top (right under the PDF screen's own toolbar) with
/// all the tools. Tablets (iPad): the top bar keeps the figure title and the
/// window buttons, and the tools move to [Anatomy3DSideRail] on the left; the
/// PDF moves aside to make room for it.
class Anatomy3DToolbar extends StatelessWidget {
  const Anatomy3DToolbar({
    super.key,
    required this.session,
    required this.isDark,
    required this.onShowAttribution,
    this.onGoToPage,
  });

  final Anatomy3DSession session;
  final bool isDark;
  final VoidCallback onShowAttribution;
  final ValueChanged<int>? onGoToPage;

  static const double rowHeight = 46;
  static const double subRowHeight = 42;

  static double heightFor(Anatomy3DSession s) {
    final t = s.tools;
    return rowHeight +
        (t.clipAxis != null ? subRowHeight : 0) +
        (_showSteps(s) ? subRowHeight : 0) +
        (_showLayers(s) ? subRowHeight : 0);
  }

  static bool _showSteps(Anatomy3DSession s) => s.tools.steps > 0 && s.toolEnabled('steps');
  static bool _showLayers(Anatomy3DSession s) => s.layersOpen && s.layersAvailable;

  /// Tablets get the tools in a side rail.
  static bool useSideRail(BuildContext context) => MediaQuery.sizeOf(context).shortestSide >= 600;

  @override
  Widget build(BuildContext context) {
    final kit = _ToolKit(session: session, isDark: isDark);
    final t = session.tools;
    final mode = session.mode;
    final rail = useSideRail(context);
    final title = session.active?.titleFor('en') ?? '';

    return Material(
      color: kit.bg,
      elevation: 2,
      shadowColor: const Color(0x33000000),
      child: Container(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: kit.line))),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: rowHeight,
              child: Row(
                children: [
                  const SizedBox(width: 8),
                  kit.badge(),
                  if (rail && title.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: kit.fg),
                      ),
                    ),
                  ] else ...[
                    const SizedBox(width: 6),
                    Expanded(
                      child: rail
                          ? const SizedBox.shrink()
                          : SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(children: kit.tools()),
                            ),
                    ),
                  ],
                  Container(width: 1, height: 24, color: kit.line, margin: const EdgeInsets.symmetric(horizontal: 4)),
                  // Window buttons only while the floating window is allowed:
                  // otherwise the model always stays inside its box.
                  if (Anatomy3DSession.floatingAllowed) ...[
                    kit.tool(
                      icon: Icons.article_outlined,
                      tip: 'على الصفحة',
                      selected: mode == Anatomy3DMode.inline,
                      onTap: () {
                        final page = session.active?.pageNumber;
                        session.setMode(Anatomy3DMode.inline);
                        if (page != null) onGoToPage?.call(page);
                      },
                    ),
                    kit.tool(
                      icon: Icons.picture_in_picture_alt_rounded,
                      tip: 'نافذة عائمة (اسحبها حيث تريد)',
                      selected: mode == Anatomy3DMode.floating,
                      onTap: () => session.setMode(Anatomy3DMode.floating),
                    ),
                    kit.tool(
                      icon: Icons.layers_clear_outlined,
                      tip: session.clearBackground ? 'إظهار الخلفية' : 'بدون خلفية',
                      selected: session.clearBackground,
                      onTap: session.toggleBackground,
                    ),
                  ],
                  if (rail)
                    kit.tool(icon: Icons.info_outline_rounded, tip: 'المصدر والترخيص', onTap: onShowAttribution),
                  kit.closeButton(),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            if (t.clipAxis != null) kit.clipRow(t),
            if (Anatomy3DToolbar._showLayers(session)) kit.layersRow(t),
            if (Anatomy3DToolbar._showSteps(session)) kit.stepsRow(t),
          ],
        ),
      ),
    );
  }
}

/// Vertical tool rail on the left of the PDF (tablets). Zero width while no
/// 3D box is open, so the PDF keeps its full width.
class Anatomy3DSideRail extends StatelessWidget {
  const Anatomy3DSideRail({super.key, required this.session, required this.isDark});

  final Anatomy3DSession session;
  final bool isDark;

  static const double width = 58;

  @override
  Widget build(BuildContext context) {
    final rail = Anatomy3DToolbar.useSideRail(context);
    return AnimatedBuilder(
      animation: session,
      builder: (context, _) {
        final open = rail && session.active != null && session.mode != Anatomy3DMode.closed;
        final kit = _ToolKit(session: session, isDark: isDark);
        return AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          width: open ? width : 0,
          decoration: BoxDecoration(
            color: kit.bg,
            border: Border(right: BorderSide(color: open ? kit.line : Colors.transparent)),
          ),
          clipBehavior: Clip.hardEdge,
          child: open
              ? OverflowBox(
                  alignment: Alignment.topCenter,
                  minWidth: width,
                  maxWidth: width,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      children: [
                        for (final w in kit.tools(vertical: true))
                          Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: w),
                      ],
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        );
      },
    );
  }
}

/// Buttons shared by the top bar and the side rail.
class _ToolKit {
  _ToolKit({required this.session, required this.isDark});

  final Anatomy3DSession session;
  final bool isDark;

  static const _views = <String, String>{
    'anterior': 'Anterior',
    'posterior': 'Posterior',
    'lateral': 'Lateral',
    'medial': 'Medial',
    'superior': 'Superior',
    'inferior': 'Inferior',
  };

  static const _layerNames = <String, String>{
    'bones': 'Bones',
    'muscles': 'Muscles',
    'arteries': 'Arteries',
    'veins': 'Veins',
    'nerves': 'Nerves',
    'ligaments': 'Ligaments',
  };

  static const _axes = <String, String>{
    'sagittal': 'Sagittal',
    'coronal': 'Coronal',
    'transverse': 'Transverse',
  };

  Color get bg => isDark ? const Color(0xFF1E1B30) : Colors.white;
  Color get fg => isDark ? Colors.white : workspaceInk;
  Color get line => isDark ? const Color(0x22FFFFFF) : const Color(0xFFE9E5F7);

  List<Widget> tools({bool vertical = false}) {
    final t = session.tools;
    final size = vertical ? 42.0 : 36.0;
    // config.tools (3D office): the owner chooses which tools a box shows.
    final on = session.toolEnabled;
    return [
      viewsMenu(vertical: vertical),
      if (on('labels'))
        tool(
          icon: Icons.label_outline_rounded,
          tip: 'التسميات',
          selected: t.labels,
          onTap: session.toggleLabels,
          size: size,
        ),
      if (session.layersAvailable)
        tool(
          icon: Icons.layers_outlined,
          tip: 'الطبقات (عظام، عضلات، أوعية، أعصاب)',
          selected: session.layersOpen,
          onTap: session.toggleLayersPanel,
          size: size,
        ),
      if (t.hasRegions && on('regions'))
        tool(
          icon: Icons.palette_outlined,
          tip: 'تلوين أجزاء العظم',
          selected: t.regions,
          onTap: session.toggleRegions,
          size: size,
        ),
      if (t.hasAttachments && on('attachments'))
        tool(
          child: _AttIcon(selected: t.attachments),
          tip: 'المنشأ والمرتكز (Origin / Insertion)',
          selected: t.attachments,
          onTap: session.toggleAttachments,
          size: size,
        ),
      if (on('cut'))
        tool(
          icon: Icons.content_cut_rounded,
          tip: 'قص (مقطع)',
          selected: t.clipAxis != null,
          onTap: () => t.clipAxis == null
              ? session.setClip('sagittal', offset: 0, flip: false)
              : session.setClip(null),
          size: size,
        ),
      if (on('xray'))
        tool(
          icon: Icons.blur_on_rounded,
          tip: 'شفافية',
          selected: t.xray,
          onTap: session.toggleXray,
          size: size,
        ),
      if (on('quiz'))
        tool(
          icon: Icons.quiz_outlined,
          tip: 'اختبار',
          selected: t.quiz,
          onTap: session.toggleQuiz,
          size: size,
        ),
      if (_extraItems(t).isNotEmpty) moreMenu(t, vertical: vertical),
      if (session.hasPaint)
        tool(
          icon: Icons.format_color_reset_outlined,
          tip: 'مسح الرسم على الـ3D',
          onTap: session.clearPaint,
          size: size,
        ),
      tool(
        icon: Icons.restart_alt_rounded,
        tip: 'إعادة المنظر',
        onTap: session.resetView,
        size: size,
      ),
    ];
  }

  /// Extra tools the owner switched on (config.tools), in one menu so the
  /// bar stays short. Every switched-on tool is listed from the start; one
  /// that cannot work yet is greyed with the reason (null action).
  List<(String, String, IconData, bool, VoidCallback?)> _extraItems(Anatomy3DToolState t) {
    final on = session.toolEnabled;
    final loaded = t.parts > 0;
    final multi = t.parts >= 2;
    final sel = t.selPart != null;
    return [
      if (on('isolate', fallback: false)) ...[
        ('isolate', sel ? 'إظهار هذا الجزء وحده' : 'إظهار جزء وحده (اضغط على جزء أولاً)',
            Icons.center_focus_strong_outlined, false, sel ? session.isolateSelected : null),
        ('hide', sel ? 'إخفاء هذا الجزء' : 'إخفاء جزء (اضغط على جزء أولاً)',
            Icons.visibility_off_outlined, false, sel ? session.hideSelected : null),
      ],
      if (t.hiddenParts > 0)
        ('showAll', 'إظهار كل الأجزاء', Icons.visibility_outlined, false, session.showAllParts),
      if (on('ghost', fallback: false) && (multi || !loaded))
        ('ghost', 'الأجزاء الأخرى شفافة (عند اختيار جزء)', Icons.blur_circular_outlined, t.ghost,
            multi ? session.toggleGhost : null),
      if (on('explode', fallback: false) && (multi || !loaded))
        ('explode', 'تفكيك العظام', Icons.open_with_rounded, t.explode > 0, multi ? session.toggleExplode : null),
      if (on('autorotate', fallback: false))
        ('autorotate', 'دوران تلقائي', Icons.threesixty_rounded, t.autoRotate, loaded ? session.toggleAutoRotate : null),
      if (on('measure', fallback: false))
        ('measure', 'قياس المسافة (ملم)', Icons.straighten_rounded, t.measure, loaded ? session.toggleMeasure : null),
    ];
  }

  Widget moreMenu(Anatomy3DToolState t, {bool vertical = false}) {
    final items = _extraItems(t);
    final anyOn = items.any((e) => e.$4);
    return PopupMenuButton<String>(
      tooltip: 'أدوات أخرى',
      position: vertical ? PopupMenuPosition.over : PopupMenuPosition.under,
      offset: vertical ? const Offset(Anatomy3DSideRail.width, 0) : Offset.zero,
      color: isDark ? const Color(0xFF242038) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      onSelected: (k) {
        for (final e in _extraItems(session.tools)) {
          if (e.$1 == k) e.$5?.call();
        }
      },
      itemBuilder: (_) => [
        for (final e in items)
          PopupMenuItem<String>(
            value: e.$1,
            height: 42,
            enabled: e.$5 != null,
            child: Row(
              textDirection: TextDirection.rtl,
              children: [
                Icon(e.$3, size: 19, color: e.$4 ? workspacePurple : fg.withValues(alpha: e.$5 != null ? 1 : 0.4)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    e.$2,
                    textDirection: TextDirection.rtl,
                    style: TextStyle(
                      color: fg.withValues(alpha: e.$5 != null ? 1 : 0.45),
                      fontWeight: e.$4 ? FontWeight.w800 : FontWeight.w600,
                      fontSize: 13,
                    ),
                  ),
                ),
                if (e.$4) const Icon(Icons.check_rounded, size: 18, color: workspacePurple),
              ],
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Container(
          width: vertical ? 42 : 36,
          height: vertical ? 42 : 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: anyOn ? workspacePurple : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(Icons.more_horiz_rounded, size: vertical ? 21 : 19, color: anyOn ? Colors.white : fg),
        ),
      ),
    );
  }

  Widget badge() {
    return Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(color: workspacePurple, borderRadius: BorderRadius.circular(12)),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.view_in_ar_rounded, color: Colors.white, size: 15),
          SizedBox(width: 3),
          Text('3D', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 12, height: 1)),
        ],
      ),
    );
  }

  Widget tool({
    IconData? icon,
    Widget? child,
    required String tip,
    bool selected = false,
    VoidCallback? onTap,
    double size = 36,
  }) {
    final color = selected ? Colors.white : fg;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: tip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? workspacePurple : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: child ?? Icon(icon, size: size > 38 ? 21 : 19, color: color),
          ),
        ),
      ),
    );
  }

  Widget viewsMenu({bool vertical = false}) {
    return PopupMenuButton<String>(
      tooltip: 'المناظر',
      position: vertical ? PopupMenuPosition.over : PopupMenuPosition.under,
      offset: vertical ? const Offset(Anatomy3DSideRail.width, 0) : Offset.zero,
      color: isDark ? const Color(0xFF242038) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      onSelected: session.setView,
      itemBuilder: (_) => [
        for (final e in _views.entries)
          PopupMenuItem<String>(
            value: e.key,
            height: 40,
            child: Text(e.value, style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Container(
          height: vertical ? 42 : 36,
          width: vertical ? 42 : null,
          padding: EdgeInsets.symmetric(horizontal: vertical ? 0 : 6),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.threed_rotation_rounded, size: vertical ? 21 : 19, color: fg),
              if (!vertical) Icon(Icons.arrow_drop_down_rounded, size: 18, color: fg.withValues(alpha: 0.7)),
            ],
          ),
        ),
      ),
    );
  }

  Widget closeButton() {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Tooltip(
        message: 'إغلاق 3D',
        child: Material(
          color: workspacePurple,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: session.close,
            child: const SizedBox(
              width: 32,
              height: 32,
              child: Icon(Icons.close_rounded, size: 18, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, bool on, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? workspacePurple : (isDark ? const Color(0xFF2F2A48) : const Color(0xFFF1EEFC)),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Text(
            label,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: on ? Colors.white : fg),
          ),
        ),
      ),
    );
  }

  Widget clipRow(Anatomy3DToolState t) {
    return Container(
      height: Anatomy3DToolbar.subRowHeight,
      decoration: BoxDecoration(border: Border(top: BorderSide(color: line))),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          for (final e in _axes.entries) _chip(e.value, t.clipAxis == e.key, () => session.setClip(e.key)),
          Expanded(
            child: SliderTheme(
              data: const SliderThemeData(trackHeight: 3, overlayShape: RoundSliderOverlayShape(overlayRadius: 14)),
              child: Slider(
                value: t.clipOffset.clamp(-1.0, 1.0).toDouble(),
                min: -1,
                max: 1,
                activeColor: workspacePurple,
                onChanged: (v) => session.setClip(t.clipAxis, offset: v),
              ),
            ),
          ),
          tool(
            icon: Icons.swap_horiz_rounded,
            tip: 'اقلب جهة القص',
            onTap: () => session.setClip(t.clipAxis, flip: !t.clipFlip),
          ),
        ],
      ),
    );
  }

  /// Layer chips (tap = show/hide) and one opacity slider for the layer
  /// tapped last.
  Widget layersRow(Anatomy3DToolState t) {
    final focus = t.layers.where((l) => l.id == session.layerFocus).firstOrNull ??
        t.layers.where((l) => l.id != 'bones').firstOrNull ??
        t.layers.first;
    return Container(
      height: Anatomy3DToolbar.subRowHeight,
      decoration: BoxDecoration(border: Border(top: BorderSide(color: line))),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          Flexible(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final l in t.layers)
                    _chip(_layerNames[l.id] ?? l.id, l.on, () {
                      session.focusLayer(l.id);
                      session.setLayer(l.id, visible: !l.on);
                    }),
                ],
              ),
            ),
          ),
          Icon(Icons.opacity_rounded, size: 16, color: fg.withValues(alpha: 0.7)),
          SizedBox(
            width: 110,
            child: SliderTheme(
              data: const SliderThemeData(trackHeight: 3, overlayShape: RoundSliderOverlayShape(overlayRadius: 14)),
              child: Slider(
                value: focus.opacity,
                min: 0.1,
                max: 1,
                activeColor: workspacePurple,
                onChanged: (v) => session.setLayer(focus.id, opacity: v),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget stepsRow(Anatomy3DToolState t) {
    final i = t.step < 0 ? 0 : t.step;
    final title = t.stepTitle.isEmpty ? 'Step ${i + 1}' : t.stepTitle;
    return Container(
      height: Anatomy3DToolbar.subRowHeight,
      decoration: BoxDecoration(border: Border(top: BorderSide(color: line))),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          tool(icon: Icons.chevron_left_rounded, tip: 'الخطوة السابقة', onTap: t.step > 0 ? () => session.stepBy(-1) : null),
          Expanded(
            child: Text(
              t.step < 0 ? 'Steps (${t.steps})' : '$title  (${i + 1}/${t.steps})',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: fg),
            ),
          ),
          tool(
            icon: Icons.chevron_right_rounded,
            tip: 'الخطوة التالية',
            onTap: t.step < t.steps - 1 ? () => session.stepBy(1) : null,
          ),
        ],
      ),
    );
  }
}

/// Two dots: blue = origin, red = insertion.
class _AttIcon extends StatelessWidget {
  const _AttIcon({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    Widget dot(Color c) => Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: c,
            shape: BoxShape.circle,
            border: Border.all(color: selected ? Colors.white : Colors.transparent, width: 1.2),
          ),
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        dot(const Color(0xFF2B45C9)),
        const SizedBox(width: 3),
        dot(const Color(0xFFD42A2A)),
      ],
    );
  }
}
