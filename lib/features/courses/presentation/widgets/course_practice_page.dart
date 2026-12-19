import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:provider/provider.dart';

import '../../../../core/models/question.dart';
import '../../../../core/providers/app_provider.dart';
import '../../../../core/services/supabase_service.dart';
import '../../../../core/theme/colors.dart';
import '../../../../core/widgets/formatted_explanation.dart';
import '../../../practice/presentation/screens/question_viewer_screen.dart'
    show CachedQuestionImage;
import '../../../practice/presentation/widgets/question_highlights.dart';
import '../../../reports/presentation/widgets/submit_report_dialog.dart';
import '../../../slide_workspace/presentation/screens/pdf_workspace_screen.dart'
    show WorkspacePanBlock;
import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import 'course_palette.dart';

/// The MCQ of a lecture: an open page after the last PDF page, as tall as
/// the screen, laid out like the questions page (a bit smaller). The PDF
/// snaps it into place when the reader scrolls onto it; its question part
/// scrolls on its own, and dragging its header or footer goes back to the
/// PDF pages.
class CoursePractice {
  CoursePractice._();

  /// The page after the last PDF page; null when the lecture has no MCQ.
  /// Students without access see a small locked card instead.
  static Widget Function(BuildContext, double, double)? trailing(
          CourseItem item, bool hasAccess) =>
      item.links.isEmpty
          ? null
          : (_, width, height) => hasAccess
              ? CoursePracticeCard(item: item, width: width, height: height)
              : CoursePracticePeek(item: item, hasAccess: false, width: width);
}

/// The small card after the last PDF page.
class CoursePracticePeek extends StatelessWidget {
  final CourseItem item;
  final bool hasAccess;
  final double width;

  const CoursePracticePeek({
    super.key,
    required this.item,
    required this.hasAccess,
    required this.width,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Provider.of<AppProvider>(context).isDarkTheme;
    final pal = CoursePalette(dark);
    final colors = dark
        ? const [Color(0xFF6047D6), Color(0xFF4930B6)]
        : const [Color(0xFF7B5EFF), Color(0xFF5B3EEF)];
    return Container(
      width: width,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          colors: colors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        boxShadow: [
          BoxShadow(
            color: colors.last.withValues(alpha: 0.3),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Row(children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                    hasAccess ? Icons.quiz_rounded : Icons.lock_outline_rounded,
                    color: Colors.white),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('MCQ',
                        style: pal.style(16,
                            weight: FontWeight.w700, color: Colors.white)),
                    const SizedBox(height: 2),
                    Text(
                      hasAccess
                          ? 'أسئلة هذه المحاضرة'
                          : 'أسئلة هذه المحاضرة متاحة لمشتركي الكورس',
                      style: pal.style(12,
                          weight: FontWeight.w500,
                          color: Colors.white.withValues(alpha: 0.85)),
                    ),
                  ],
                ),
              ),
              if (hasAccess)
                Container(
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text('ابدأ',
                        style: pal.style(14,
                            weight: FontWeight.w700, color: colors.last)),
                    const SizedBox(width: 2),
                    Icon(Icons.keyboard_arrow_up_rounded,
                        size: 20, color: colors.last),
                  ]),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The MCQ page of one lecture, like the questions page: purple header
/// with the tools and the source, the question in a scrolling sheet, and a
/// fixed footer (previous · n of N · next). [height] = the visible area.
class CoursePracticeCard extends StatefulWidget {
  final CourseItem item;
  final double width;
  final double height;

  /// Shows these questions without asking Supabase (screenshots, tests).
  @visibleForTesting
  final List<Question>? initialQuestions;

  const CoursePracticeCard({
    super.key,
    required this.item,
    required this.width,
    required this.height,
    this.initialQuestions,
  });

  @override
  State<CoursePracticeCard> createState() => _CoursePracticeCardState();
}

class _CoursePracticeCardState extends State<CoursePracticeCard> {
  // A step smaller than the questions page (16 there).
  static const List<double> _fontSizes = [13, 15, 17, 20];
  int _fontIndex = 1;
  double get _fs => _fontSizes[_fontIndex];

  List<Question> _questions = const [];
  int _index = 0;
  bool _forward = true;
  bool _loading = true;
  String? _error;
  final ScrollController _scroll = ScrollController();

  final Map<int, List<Map<String, dynamic>>> _images = {};
  final Set<int> _loadingImages = {};

  // Highlight / eraser, as on the questions page: drag over the question
  // to paint it yellow; with the eraser, touch a highlight to remove it.
  // Saved per question, so the bank shows the same highlights.
  bool _highlightMode = false;
  bool _eraserMode = false;

  void _toggleMode({required bool highlight}) {
    setState(() {
      if (highlight) {
        _highlightMode = !_highlightMode;
        if (_highlightMode) _eraserMode = false;
      } else {
        _eraserMode = !_eraserMode;
        if (_eraserMode) _highlightMode = false;
      }
    });
    final on = highlight ? _highlightMode : _eraserMode;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
        highlight
            ? (on ? 'تم تفعيل وضع التظليل' : 'تم إلغاء وضع التظليل')
            : (on ? 'الممحاة مفعلة: المس التظليل لحذفه' : 'تم إلغاء وضع الممحاة'),
        style: const TextStyle(fontFamily: 'Cairo'),
      ),
      duration: const Duration(milliseconds: 800),
    ));
  }

  @override
  void initState() {
    super.initState();
    final given = widget.initialQuestions;
    if (given != null) {
      _questions = given;
      _loading = false;
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await CoursesRepository().fetchLectureQuestions(widget.item);
      if (!mounted) return;
      final answers =
          Provider.of<AppProvider>(context, listen: false).userAnswers;
      final list = rows.map(Question.fromJson).toList();
      // Questions answered elsewhere show as answered.
      for (final q in list) {
        final a = answers[q.id.toString()];
        final idx = a is Map ? a['answer'] as int? : null;
        if (idx != null && q.options.isNotEmpty) {
          q.isSolved = true;
          q.userAnswer = idx.clamp(0, q.options.length - 1);
        }
      }
      setState(() => _questions = list);
    } catch (e) {
      if (mounted) setState(() => _error = courseErrorText(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _ensureImages(Question q) async {
    if (_images.containsKey(q.id) || _loadingImages.contains(q.id)) return;
    _loadingImages.add(q.id);
    try {
      _images[q.id] = await SupabaseService().getQuestionImages(q.id);
    } catch (_) {
      _images[q.id] = const [];
    } finally {
      _loadingImages.remove(q.id);
      if (mounted) setState(() {});
    }
  }

  /// Same rules as the question screen: a full URL as is, otherwise a path
  /// in the public 'question-images' bucket.
  static String _imageUrl(Map<String, dynamic> record) {
    const keys = [
      'url',
      'image_url',
      'public_url',
      'file_url',
      'signed_url',
      'src',
      'path',
      'file_path',
      'storage_path',
      'image_path',
      'file_name',
      'filename',
    ];
    String normalize(String raw) {
      final v = raw.trim();
      if (v.isEmpty) return '';
      if (v.startsWith('http://') ||
          v.startsWith('https://') ||
          v.startsWith('data:image') ||
          v.startsWith('blob:')) {
        return v;
      }
      var path = v.replaceFirst(RegExp(r'^/+'), '');
      const prefix = 'question-images/';
      final i = path.indexOf(prefix);
      if (i >= 0) path = path.substring(i + prefix.length);
      if (path.isEmpty) return '';
      return SupabaseService()
          .client
          .storage
          .from('question-images')
          .getPublicUrl(path);
    }

    String find(Map<String, dynamic> r) {
      for (final k in keys) {
        final v = r[k]?.toString();
        if (v == null) continue;
        final n = normalize(v);
        if (n.isNotEmpty) return n;
      }
      return '';
    }

    final nested = record['question_images'];
    if (nested is Map) {
      final url = find(Map<String, dynamic>.from(nested));
      if (url.isNotEmpty) return url;
    }
    return find(record);
  }

  List<String> _urls(Question q, {required bool questionImages}) =>
      (_images[q.id] ?? const [])
          .where((r) => (r['is_question_image'] == true) == questionImages)
          .map(_imageUrl)
          .where((u) => u.isNotEmpty)
          .toList();

  void _go(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= _questions.length) return;
    setState(() {
      _forward = delta > 0;
      _index = next;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _answer(Question q, int i) async {
    if (q.isSolved) return;
    await Provider.of<AppProvider>(context, listen: false).answerQuestion(q, i);
    if (mounted) setState(() {});
  }

  void _enlarge(String url) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(12),
        child: Stack(children: [
          InteractiveViewer(
            maxScale: 5,
            child: Center(
              child: CachedQuestionImage(
                url: url,
                fit: BoxFit.contain,
                loading: const Center(child: CircularProgressIndicator()),
                error: const Icon(Icons.broken_image_outlined,
                    color: Colors.white54),
              ),
            ),
          ),
          Positioned(
            top: 6,
            right: 6,
            child: IconButton(
              icon: const Icon(Icons.close_rounded, color: Colors.white),
              onPressed: () => Navigator.pop(ctx),
            ),
          ),
        ]),
      ),
    );
  }

  // ── Colours (as on the questions page) ─────────────────────────────────

  late bool _dark;
  Color get _surface => _dark ? AppColors.surface : Colors.white;
  Color get _surfaceAlt => _dark ? AppColors.surface2 : const Color(0xFFF8FAFC);
  Color get _border => _dark ? AppColors.border : const Color(0xFFE2E8F0);
  Color get _text => _dark ? AppColors.text : const Color(0xFF191C1D);
  Color get _muted => _dark ? AppColors.textDim : const Color(0xFF64748B);
  List<Color> get _gradient => _dark
      ? const [Color(0xFF6047D6), Color(0xFF4930B6)]
      : const [Color(0xFF7B5EFF), Color(0xFF5B3EEF)];

  TextStyle _cairo(double size,
          {FontWeight weight = FontWeight.w500, Color? color}) =>
      TextStyle(
          fontFamily: 'Cairo',
          fontSize: size,
          fontWeight: weight,
          color: color ?? _text);

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);
    _dark = provider.isDarkTheme;
    final q = _questions.isEmpty ? null : _questions[_index];

    return Container(
      width: widget.width,
      height: widget.height.clamp(360.0, double.infinity),
      decoration: BoxDecoration(
        color: _dark ? AppColors.indigo : const Color(0xFF5B3EEF),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: _dark ? 0.3 : 0.12),
            blurRadius: 12,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        _header(provider, q),
        Expanded(
          // A finger that starts here scrolls the question, not the PDF.
          child: Listener(
            onPointerDown: (e) => WorkspacePanBlock.block(e.pointer),
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: _surface,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(12)),
              ),
              clipBehavior: Clip.antiAlias,
              child: _sheet(q),
            ),
          ),
        ),
        if (q != null) _footer(),
      ]),
    );
  }

  /// Gradient header: close, lecture name, then the tools (left) and the
  /// source of the question (right). No topic path: the questions belong
  /// to this lecture.
  Widget _header(AppProvider provider, Question? q) {
    final fav = q != null && provider.favorites.contains(q.id);
    Widget tool(IconData icon, VoidCallback? onTap,
            {String? tip, Color color = Colors.white, double size = 20}) =>
        Padding(
          padding: const EdgeInsets.only(right: 4),
          child: IconButton(
            tooltip: tip,
            visualDensity: VisualDensity.compact,
            onPressed: onTap,
            icon: Icon(icon,
                size: size,
                color: onTap == null ? color.withValues(alpha: 0.4) : color),
          ),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 10, 12, 8),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: _gradient,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Column(children: [
        // A handle: drag here (or the footer) to go back to the pages.
        Container(
          width: 36,
          height: 4,
          margin: const EdgeInsets.only(bottom: 6),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        Row(children: [
          const SizedBox(width: 8),
          const Icon(Icons.quiz_rounded, color: Colors.white, size: 18),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'MCQ · ${widget.item.title}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _cairo(14, weight: FontWeight.w600, color: Colors.white),
            ),
          ),
        ]),
        const SizedBox(height: 4),
        if (q != null)
          Directionality(
            textDirection: TextDirection.ltr,
            child: Row(children: [
              tool(Icons.zoom_out,
                  _fontIndex > 0 ? () => setState(() => _fontIndex--) : null,
                  tip: 'تصغير الخط'),
              tool(
                  Icons.zoom_in,
                  _fontIndex < _fontSizes.length - 1
                      ? () => setState(() => _fontIndex++)
                      : null,
                  tip: 'تكبير الخط'),
              _modeTool(
                active: _highlightMode,
                activeColor: const Color(0xFFF59E0B),
                tip: 'تظليل',
                onTap: () => _toggleMode(highlight: true),
                child: Icon(Icons.border_color,
                    size: 16,
                    color: Colors.white
                        .withValues(alpha: _highlightMode ? 1 : 0.9)),
              ),
              _modeTool(
                active: _eraserMode,
                activeColor: const Color(0xFFEF4444),
                tip: 'ممحاة التظليل',
                onTap: () => _toggleMode(highlight: false),
                child: FaIcon(FontAwesomeIcons.eraser,
                    size: 14, color: Colors.white.withValues(alpha: 0.9)),
              ),
              tool(fav ? Icons.bookmark : Icons.bookmark_border,
                  () => provider.toggleFavorite(q.id),
                  tip: 'المفضلة',
                  color: fav ? const Color(0xFFF59E0B) : Colors.white,
                  size: 22),
              // Report, as on the questions page.
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => showDialog(
                  context: context,
                  builder: (_) => SubmitReportDialog(questionId: q.id),
                ),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEF4444).withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: const Color(0xFFEF4444).withValues(alpha: 0.4)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.outlined_flag_rounded,
                        size: 16, color: Color(0xFFEF4444)),
                    const SizedBox(width: 3),
                    Text('إبلاغ',
                        style: _cairo(12,
                            weight: FontWeight.w700,
                            color: const Color(0xFFEF4444))),
                  ]),
                ),
              ),
              // Source of the question: takes the room left by the tools
              // and shortens itself (…) on narrow phones.
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: (q.ref ?? '').trim().isEmpty
                      ? const SizedBox.shrink()
                      : Container(
                          constraints: const BoxConstraints(maxWidth: 120),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(q.ref!.trim().toUpperCase(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: _cairo(12,
                                  weight: FontWeight.w700,
                                  color: Colors.white)),
                        ),
                ),
              ),
            ]),
          ),
      ]),
    );
  }

  /// Round on/off tool of the header (highlight, eraser), as on the
  /// questions page: filled with [activeColor] while on.
  Widget _modeTool({
    required bool active,
    required Color activeColor,
    required String tip,
    required VoidCallback onTap,
    required Widget child,
  }) =>
      Tooltip(
        message: tip,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: active ? activeColor : Colors.transparent,
                shape: BoxShape.circle,
                border: Border.all(
                  color: active
                      ? activeColor
                      : Colors.white.withValues(alpha: 0.3),
                  width: 1.5,
                ),
              ),
              child: child,
            ),
          ),
        ),
      );

  Widget _sheet(Question? q) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return _message(Icons.cloud_off_rounded, _error!,
          action: ('إعادة المحاولة', _load));
    }
    if (q == null) {
      return _message(
          Icons.inbox_outlined, 'لا توجد أسئلة متاحة لهذه المحاضرة حالياً.');
    }
    final brushing = _highlightMode || _eraserMode;
    return GestureDetector(
      // Swipe sideways for the next / previous question (off while
      // highlighting or erasing: the drag paints / erases instead).
      onHorizontalDragEnd: brushing
          ? null
          : (d) {
              final v = d.primaryVelocity ?? 0;
              if (v.abs() < 300) return;
              _go(v < 0 ? 1 : -1);
            },
      child: SingleChildScrollView(
        controller: _scroll,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 20),
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 800),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              layoutBuilder: (current, previous) => Stack(
                alignment: Alignment.topCenter,
                children: [...previous, if (current != null) current],
              ),
              transitionBuilder: (child, anim) {
                final incoming = child.key == ValueKey(q.id);
                final dir = _forward ? 1.0 : -1.0;
                return ClipRect(
                  child: SlideTransition(
                    position: Tween(
                            begin: Offset(incoming ? dir : -dir, 0),
                            end: Offset.zero)
                        .animate(anim),
                    child: FadeTransition(opacity: anim, child: child),
                  ),
                );
              },
              child: KeyedSubtree(key: ValueKey(q.id), child: _questionBody(q)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _message(IconData icon, String text,
          {(String, VoidCallback)? action}) =>
      Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 42, color: _muted),
            const SizedBox(height: 10),
            Text(text,
                textAlign: TextAlign.center, style: _cairo(14, color: _muted)),
            if (action != null)
              TextButton(
                onPressed: action.$2,
                child:
                    Text(action.$1, style: _cairo(14, weight: FontWeight.w700)),
              ),
          ]),
        ),
      );

  Widget _questionBody(Question q) {
    _ensureImages(q);
    final questionImgs = _urls(q, questionImages: true);
    final explanationImgs = _urls(q, questionImages: false);
    const glow = Color(0xFF6B4EFF);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The question, in its glowing frame.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: _dark ? const Color(0xFF1A1828) : Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _dark
                    ? const Color(0xFF8B7CFF).withValues(alpha: 0.42)
                    : glow.withValues(alpha: 0.36),
              ),
              boxShadow: [
                BoxShadow(
                  color: glow.withValues(alpha: _dark ? 0.30 : 0.18),
                  blurRadius: 14,
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _questionText(q),
                for (final url in questionImgs)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: _image(url, 280),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < q.options.length; i++) _option(q, i),
          if (q.isSolved) _explanation(q, explanationImgs),
        ],
      ),
    );
  }

  /// The question with its highlights; while highlighting or erasing, a
  /// drag over it paints or removes highlight (whole words).
  Widget _questionText(Question q) {
    final provider = Provider.of<AppProvider>(context);
    final highlights = provider.getQuestionHighlights(q.id);
    Widget text(List<String> extra) => QuestionHighlights.richText(
          q.text,
          [...highlights, ...extra],
          _fs,
          textColor: _text,
          textAlign: TextAlign.justify,
          isSelectable: false,
        );
    if (!_highlightMode && !_eraserMode) return text(const []);
    return BrushSelectableText(
      text: q.text,
      previewEnabled: _highlightMode,
      encodeRange: QuestionHighlights.encode,
      onCommit: (start, end) {
        final selected = TextFormatRange(start: start, end: end, text: '');
        if (_highlightMode) {
          QuestionHighlights.save(provider,
              questionId: q.id,
              text: q.text,
              highlights: highlights,
              selected: selected);
        } else {
          QuestionHighlights.erase(provider,
              questionId: q.id,
              text: q.text,
              highlights: highlights,
              selected: selected);
        }
      },
      builder: text,
    );
  }

  Widget _image(String url, double maxHeight) => GestureDetector(
        onTap: () => _enlarge(url),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: CachedQuestionImage(
              url: url,
              fit: BoxFit.contain,
              loading: const SizedBox(
                  height: 100,
                  child:
                      Center(child: CircularProgressIndicator(strokeWidth: 2))),
              error: Icon(Icons.broken_image_outlined, color: _muted),
            ),
          ),
        ),
      );

  /// An option as on the questions page: letter circle, colours for the
  /// right / wrong answer, the share of students per option once solved.
  Widget _option(Question q, int i) {
    final solved = q.isSolved;
    final isCorrect = i == q.correct;
    final isChosen = q.userAnswer == i;
    var bg = _surfaceAlt;
    var border = _border;
    var borderWidth = 1.0;
    var fg = _text;
    var badge = const Color(0xFF4F46E5);
    var bar = _dark ? AppColors.textDim : const Color(0xFF94A3B8);
    if (solved) badge = const Color(0xFF94A3B8);
    if (solved && isCorrect) {
      bg = _dark ? const Color(0xFF123526) : const Color(0xFFECFDF5);
      border = _dark ? const Color(0xFF5EE9A8) : const Color(0xFF10B981);
      borderWidth = 2;
      fg = _dark ? const Color(0xFFDCFCE7) : const Color(0xFF047857);
      badge = const Color(0xFF10B981);
      bar = border;
    } else if (solved && isChosen) {
      bg = _dark ? const Color(0xFF3A161A) : const Color(0xFFFEF2F2);
      border = _dark ? const Color(0xFFFF8A8A) : const Color(0xFFEF4444);
      fg = _dark ? const Color(0xFFFFE4E6) : const Color(0xFFB91C1C);
      badge = const Color(0xFFEF4444);
      bar = border;
    }
    final pct = solved ? q.answersDistribution[i]?.percent : null;
    final optionHighlights = Provider.of<AppProvider>(context)
        .getQuestionHighlights(q.id, elementType: 'option', optionIndex: i);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: solved ? null : () => _answer(q, i),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: border, width: borderWidth),
            ),
            child: Stack(children: [
              if (pct != null)
                Positioned.fill(
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: (pct / 100).clamp(0, 1).toDouble(),
                    child: ColoredBox(color: bar.withValues(alpha: 0.08)),
                  ),
                ),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 24,
                      height: 24,
                      alignment: Alignment.center,
                      decoration:
                          BoxDecoration(color: badge, shape: BoxShape.circle),
                      child: Text(String.fromCharCode(65 + i),
                          style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.white)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: optionHighlights.isEmpty
                          ? Text(q.options[i],
                              style: _cairo(_fs - 1, color: fg)
                                  .copyWith(height: 1.4))
                          : QuestionHighlights.richText(
                              q.options[i], optionHighlights, _fs - 1,
                              textColor: fg, isSelectable: false),
                    ),
                    if (pct != null) ...[
                      const SizedBox(width: 8),
                      Text('${pct.round()}%',
                          style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: bar.withValues(alpha: 0.7))),
                    ],
                  ],
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _explanation(Question q, List<String> imgs) {
    final text = q.explanation.trim();
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: _dark
            ? AppColors.surface2
            : const Color(0xFFECFDF5).withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _dark
              ? AppColors.borderBright
              : const Color(0xFF10B981).withValues(alpha: 0.2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FormattedExplanation(
            text.isEmpty ? 'لا يوجد شرح متوفر.' : text,
            baseFontSize: _fs - 1,
            textColor: _text,
            mutedColor: _muted,
            boldRanges: q.explanationBoldRanges,
            underlineRanges: q.explanationUnderlineRanges,
          ),
          for (final url in imgs)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _image(url, MediaQuery.sizeOf(context).height * 0.55),
            ),
        ],
      ),
    );
  }

  /// Fixed at the bottom, as on the questions page.
  Widget _footer() {
    final canNext = _index < _questions.length - 1;
    final canPrev = _index > 0;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 14, 8),
      decoration: BoxDecoration(
        color: _surface,
        border: Border(top: BorderSide(color: _border)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // Next (gradient), as on the questions page.
          _footerButton(
            label: 'التالي',
            icon: Icons.chevron_left_rounded,
            iconAfter: true,
            onTap: canNext ? () => _go(1) : null,
            gradient: canNext ? _gradient : null,
            fg: Colors.white,
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: _surfaceAlt,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _border),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.format_list_bulleted,
                  size: 14, color: Color(0xFF3525CD)),
              const SizedBox(width: 4),
              Text('${_index + 1} من ${_questions.length}',
                  style: _cairo(12, weight: FontWeight.w700)),
            ]),
          ),
          _footerButton(
            label: 'السابق',
            icon: Icons.chevron_right_rounded,
            iconAfter: false,
            onTap: canPrev ? () => _go(-1) : null,
            color: _dark ? AppColors.surface2 : const Color(0xFFE2DFFF),
            fg: _dark ? AppColors.text : const Color(0xFF3525CD),
          ),
        ],
      ),
    );
  }

  Widget _footerButton({
    required String label,
    required IconData icon,
    required bool iconAfter,
    required VoidCallback? onTap,
    List<Color>? gradient,
    Color? color,
    required Color fg,
  }) {
    final disabled = onTap == null;
    final textColor = disabled ? Colors.grey.shade500 : fg;
    final children = [
      if (!iconAfter) Icon(icon, size: 18, color: textColor),
      Text(label, style: _cairo(13, weight: FontWeight.w700, color: textColor)),
      if (iconAfter) Icon(icon, size: 18, color: textColor),
    ];
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          height: 40,
          constraints: const BoxConstraints(minWidth: 96),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: disabled
                ? (_dark ? AppColors.surface2 : Colors.grey.shade200)
                : (gradient == null ? color : null),
            gradient: disabled || gradient == null
                ? null
                : LinearGradient(colors: gradient),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }
}
