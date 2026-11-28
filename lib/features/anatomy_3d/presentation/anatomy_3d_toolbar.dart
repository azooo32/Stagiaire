import 'package:flutter/material.dart';

import '../../slide_workspace/presentation/widgets/slide_workspace_chrome.dart';
import 'anatomy_3d_session.dart';

/// 3D tools, shown right under the PDF screen's own toolbar while a 3D box is
/// open (all modes). The viewer itself draws no buttons.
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

  static double heightFor(Anatomy3DToolState t) =>
      rowHeight + (t.clipAxis != null ? subRowHeight : 0) + (t.steps > 0 ? subRowHeight : 0);

  static const _views = <String, String>{
    'anterior': 'Anterior',
    'posterior': 'Posterior',
    'lateral': 'Lateral',
    'medial': 'Medial',
    'superior': 'Superior',
    'inferior': 'Inferior',
  };

  static const _axes = <String, String>{
    'sagittal': 'Sagittal',
    'coronal': 'Coronal',
    'transverse': 'Transverse',
  };

  Color get _bg => isDark ? const Color(0xFF1E1B30) : Colors.white;
  Color get _fg => isDark ? Colors.white : workspaceInk;
  Color get _line => isDark ? const Color(0x22FFFFFF) : const Color(0xFFE9E5F7);

  @override
  Widget build(BuildContext context) {
    final t = session.tools;
    final mode = session.mode;
    final phone = MediaQuery.of(context).size.width < 600;
    final title = session.active?.titleFor('en') ?? '';

    return Material(
      color: _bg,
      elevation: 2,
      shadowColor: const Color(0x33000000),
      child: Container(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: _line))),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: rowHeight,
              child: Row(
                children: [
                  const SizedBox(width: 8),
                  _badge(),
                  if (!phone && title.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 220),
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: _fg),
                      ),
                    ),
                  ],
                  const SizedBox(width: 6),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _viewsMenu(),
                          _tool(
                            icon: Icons.label_outline_rounded,
                            tip: 'التسميات',
                            selected: t.labels,
                            onTap: session.toggleLabels,
                          ),
                          if (t.hasRegions)
                            _tool(
                              icon: Icons.palette_outlined,
                              tip: 'تلوين أجزاء العظم',
                              selected: t.regions,
                              onTap: session.toggleRegions,
                            ),
                          if (t.hasAttachments)
                            _tool(
                              child: _AttIcon(selected: t.attachments),
                              tip: 'المنشأ والمرتكز (Origin / Insertion)',
                              selected: t.attachments,
                              onTap: session.toggleAttachments,
                            ),
                          _tool(
                            icon: Icons.content_cut_rounded,
                            tip: 'قص (مقطع)',
                            selected: t.clipAxis != null,
                            onTap: () => t.clipAxis == null
                                ? session.setClip('sagittal', offset: 0, flip: false)
                                : session.setClip(null),
                          ),
                          _tool(
                            icon: Icons.blur_on_rounded,
                            tip: 'شفافية',
                            selected: t.xray,
                            onTap: session.toggleXray,
                          ),
                          _tool(
                            icon: Icons.quiz_outlined,
                            tip: 'اختبار',
                            selected: t.quiz,
                            onTap: session.toggleQuiz,
                          ),
                          _tool(
                            icon: Icons.restart_alt_rounded,
                            tip: 'إعادة المنظر',
                            onTap: session.resetView,
                          ),
                        ],
                      ),
                    ),
                  ),
                  Container(width: 1, height: 24, color: _line, margin: const EdgeInsets.symmetric(horizontal: 4)),
                  _tool(
                    icon: Icons.article_outlined,
                    tip: 'على الصفحة',
                    selected: mode == Anatomy3DMode.inline,
                    onTap: () {
                      final page = session.active?.pageNumber;
                      session.setMode(Anatomy3DMode.inline);
                      if (page != null) onGoToPage?.call(page);
                    },
                  ),
                  if (!phone || mode != Anatomy3DMode.floating)
                    _tool(
                      icon: Icons.picture_in_picture_alt_rounded,
                      tip: 'نافذة عائمة',
                      selected: mode == Anatomy3DMode.floating,
                      onTap: () => session.setMode(Anatomy3DMode.floating),
                    ),
                  _tool(
                    icon: mode == Anatomy3DMode.fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                    tip: mode == Anatomy3DMode.fullscreen ? 'خروج من ملء الشاشة' : 'ملء الشاشة',
                    selected: mode == Anatomy3DMode.fullscreen,
                    onTap: () => mode == Anatomy3DMode.fullscreen
                        ? session.exitFullscreen()
                        : session.setMode(Anatomy3DMode.fullscreen),
                  ),
                  if (!phone)
                    _tool(icon: Icons.info_outline_rounded, tip: 'المصدر والترخيص', onTap: onShowAttribution),
                  _closeButton(),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            if (t.clipAxis != null) _clipRow(t),
            if (t.steps > 0) _stepsRow(t),
          ],
        ),
      ),
    );
  }

  Widget _badge() {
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

  Widget _tool({IconData? icon, Widget? child, required String tip, bool selected = false, VoidCallback? onTap}) {
    final fg = selected ? Colors.white : _fg;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: tip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? workspacePurple : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: child ?? Icon(icon, size: 19, color: fg),
          ),
        ),
      ),
    );
  }

  Widget _viewsMenu() {
    return PopupMenuButton<String>(
      tooltip: 'المناظر',
      position: PopupMenuPosition.under,
      color: isDark ? const Color(0xFF242038) : Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      onSelected: session.setView,
      itemBuilder: (_) => [
        for (final e in _views.entries)
          PopupMenuItem<String>(
            value: e.key,
            height: 40,
            child: Text(e.value, style: TextStyle(color: _fg, fontWeight: FontWeight.w600)),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.threed_rotation_rounded, size: 19, color: _fg),
              Icon(Icons.arrow_drop_down_rounded, size: 18, color: _fg.withValues(alpha: 0.7)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _closeButton() {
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
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: on ? Colors.white : _fg),
          ),
        ),
      ),
    );
  }

  Widget _clipRow(Anatomy3DToolState t) {
    return Container(
      height: subRowHeight,
      decoration: BoxDecoration(border: Border(top: BorderSide(color: _line))),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          for (final e in _axes.entries)
            _chip(e.value, t.clipAxis == e.key, () => session.setClip(e.key)),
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
          _tool(
            icon: Icons.swap_horiz_rounded,
            tip: 'اقلب جهة القص',
            onTap: () => session.setClip(t.clipAxis, flip: !t.clipFlip),
          ),
        ],
      ),
    );
  }

  Widget _stepsRow(Anatomy3DToolState t) {
    final i = t.step < 0 ? 0 : t.step;
    final title = t.stepTitle.isEmpty ? 'Step ${i + 1}' : t.stepTitle;
    return Container(
      height: subRowHeight,
      decoration: BoxDecoration(border: Border(top: BorderSide(color: _line))),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          _tool(icon: Icons.chevron_left_rounded, tip: 'الخطوة السابقة', onTap: t.step > 0 ? () => session.stepBy(-1) : null),
          Expanded(
            child: Text(
              t.step < 0 ? 'Steps (${t.steps})' : '$title  (${i + 1}/${t.steps})',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: _fg),
            ),
          ),
          _tool(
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
