import 'package:flutter/material.dart';

import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import 'course_palette.dart';

const Color _star = Color(0xFFF5A623);

/// [courseErrorText] says "could not save" for an unknown database error;
/// here nothing was being saved.
String _loadErrorText(Object e) {
  final text = courseErrorText(e);
  return text.startsWith('تعذّر الحفظ')
      ? 'تعذّر التحميل. تحقق من الاتصال وحاول مرة أخرى.'
      : text;
}

/// The student's rating of a course: stars, and an opinion if he wants.
/// [load] gives what he sent before; [save] sends the new one (the opinion
/// is null when the database cannot keep it yet). Returns the saved stars,
/// or null when he closed the sheet.
Future<int?> showCourseRatingSheet(
  BuildContext context, {
  required bool dark,
  required Future<MyCourseReview> Function() load,
  required Future<void> Function(int stars, String? comment) save,
}) =>
    showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: CoursePalette(dark).card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _RatingSheet(dark: dark, load: load, save: save),
    );

class _RatingSheet extends StatefulWidget {
  final bool dark;
  final Future<MyCourseReview> Function() load;
  final Future<void> Function(int stars, String? comment) save;
  const _RatingSheet(
      {required this.dark, required this.load, required this.save});

  @override
  State<_RatingSheet> createState() => _RatingSheetState();
}

class _RatingSheetState extends State<_RatingSheet> {
  final _comment = TextEditingController();
  MyCourseReview? _before;
  int _stars = 0;
  bool _saving = false;
  String? _error;

  CoursePalette get pal => CoursePalette(widget.dark);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  /// Read first: sending an empty field must not erase an older opinion he
  /// was never shown.
  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final r = await widget.load();
      if (!mounted) return;
      setState(() {
        _before = r;
        _stars = r.stars ?? 0;
        _comment.text = r.comment;
      });
    } catch (e) {
      if (mounted) setState(() => _error = _loadErrorText(e));
    }
  }

  Future<void> _send() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.save(
          _stars, _before!.canComment ? _comment.text.trim() : null);
      if (mounted) Navigator.pop(context, _stars);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = courseErrorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final before = _before;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text((before?.stars ?? 0) > 0 ? 'تقييمك للكورس' : 'قيّم الكورس',
                    textAlign: TextAlign.center,
                    style: pal.style(17, weight: FontWeight.w800)),
                const SizedBox(height: 12),
                if (before == null && _error == null)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                if (before != null) ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    textDirection: TextDirection.ltr,
                    children: [
                      for (var i = 1; i <= 5; i++)
                        IconButton(
                          iconSize: 40,
                          tooltip: '$i',
                          onPressed:
                              _saving ? null : () => setState(() => _stars = i),
                          icon: Icon(
                            i <= _stars
                                ? Icons.star_rounded
                                : Icons.star_outline_rounded,
                            color: _star,
                          ),
                        ),
                    ],
                  ),
                  if (before.canComment) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _comment,
                      enabled: !_saving,
                      minLines: 3,
                      maxLines: 6,
                      maxLength: 500,
                      style: pal.style(14, weight: FontWeight.w500),
                      decoration: InputDecoration(
                        hintText:
                            'اكتب رأيك إذا كانت لديك أي ملاحظات (اختياري)',
                        hintStyle: pal.style(14,
                            weight: FontWeight.w500, color: pal.muted),
                        helperText:
                            'يصل رأيك إلى إدارة المنصة، ويراه المحاضر بدون اسمك.',
                        helperMaxLines: 2,
                        helperStyle: pal.style(12, color: pal.muted),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ],
                ],
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(_error!,
                      textAlign: TextAlign.center,
                      style: pal.style(13,
                          weight: FontWeight.w600,
                          color: const Color(0xFFE5484D))),
                ],
                const SizedBox(height: 14),
                SizedBox(
                  height: 48,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: CoursePalette.primary,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: _saving
                        ? null
                        : before == null
                            ? (_error == null ? null : _load)
                            : (_stars == 0 ? null : _send),
                    child: _saving
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                                strokeWidth: 2.5, color: Colors.white),
                          )
                        : Text(
                            before == null && _error != null
                                ? 'إعادة المحاولة'
                                : 'إرسال التقييم',
                            style: const TextStyle(
                                fontFamily: 'Cairo',
                                fontSize: 15,
                                fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The stars and opinions the students sent, for the owner (with names) and
/// the course's lecturer (without). [notice]: why he cannot rate himself,
/// shown on top.
Future<void> showCourseReviewsSheet(
  BuildContext context, {
  required bool dark,
  required Future<List<CourseReview>> Function() load,
  String? notice,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: CoursePalette(dark).card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) =>
        _ReviewsSheet(pal: CoursePalette(dark), load: load, notice: notice),
  );
}

class _ReviewsSheet extends StatefulWidget {
  final CoursePalette pal;
  final Future<List<CourseReview>> Function() load;
  final String? notice;
  const _ReviewsSheet({required this.pal, required this.load, this.notice});

  @override
  State<_ReviewsSheet> createState() => _ReviewsSheetState();
}

class _ReviewsSheetState extends State<_ReviewsSheet> {
  // Asked for here, not before the sheet opens: an early error would have
  // nobody listening and never show.
  late final Future<List<CourseReview>> reviews = widget.load();

  CoursePalette get pal => widget.pal;
  String? get notice => widget.notice;

  Widget _note(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
        child: Text(text,
            textAlign: TextAlign.center,
            style: pal.style(14, color: pal.muted)),
      );

  Widget _noticeBox(String text) => Container(
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(20, 18, 20, 0),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: _star.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: _star.withValues(alpha: 0.45)),
        ),
        child: Row(children: [
          const Icon(Icons.info_outline_rounded, size: 20, color: _star),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: pal.style(14, weight: FontWeight.w700)),
          ),
        ]),
      );

  Widget _review(CourseReview r) {
    final at = r.at;
    final who = [
      if (r.studentName.isNotEmpty) r.studentName,
      if (at != null) '${at.year}/${at.month}/${at.day}',
    ].join('  ·  ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Row(
            textDirection: TextDirection.ltr,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 1; i <= 5; i++)
                Icon(
                    i <= r.stars
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
                    size: 18,
                    color: _star),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(who,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: pal.style(12, color: pal.muted)),
          ),
        ]),
        if (r.comment.isNotEmpty) ...[
          const SizedBox(height: 6),
          SelectableText(r.comment,
              style:
                  pal.style(14, weight: FontWeight.w500).copyWith(height: 1.6)),
        ],
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: FutureBuilder<List<CourseReview>>(
          future: reviews,
          builder: (_, snap) {
            final list = snap.data;
            return Column(mainAxisSize: MainAxisSize.min, children: [
              if (notice != null) _noticeBox(notice!),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                child: Text(
                    list == null || list.isEmpty
                        ? 'آراء الطلاب'
                        : 'آراء الطلاب (${list.length})',
                    style: pal.style(17, weight: FontWeight.w800)),
              ),
              if (snap.hasError)
                _note(_loadErrorText(snap.error!))
              else if (list == null)
                const Padding(
                  padding: EdgeInsets.all(40),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (list.isEmpty)
                _note('لا توجد تقييمات بعد')
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                    itemCount: list.length,
                    separatorBuilder: (_, __) =>
                        Divider(height: 1, color: pal.border),
                    itemBuilder: (_, i) => _review(list[i]),
                  ),
                ),
            ]);
          },
        ),
      );
}
