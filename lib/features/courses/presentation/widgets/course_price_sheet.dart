import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/services/activation_contact.dart';
import '../../data/courses_repository.dart';
import '../../domain/course_models.dart';
import 'course_explore_card.dart' show formatCoursePrice, homeAccent;
import 'course_palette.dart';

/// "السعر والخصم" of one course. The owner edits the price, the minimum
/// and the Telegram account that activates it; the owner and the admins set a discount (as a price or a
/// percentage, with an optional end date). The discount never goes under
/// the minimum. Returns true when something was saved.
Future<bool> showCoursePriceSheet(
  BuildContext context, {
  required Course course,
  required bool dark,
  required bool isOwner,
}) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: CoursePalette(dark).card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (_) => _PriceSheet(course: course, dark: dark, isOwner: isOwner),
  );
  return saved == true;
}

class _PriceSheet extends StatefulWidget {
  final Course course;
  final bool dark;
  final bool isOwner;
  const _PriceSheet(
      {required this.course, required this.dark, required this.isOwner});

  @override
  State<_PriceSheet> createState() => _PriceSheetState();
}

class _PriceSheetState extends State<_PriceSheet> {
  static String _plain(num? v) => v == null ? '' : v.round().toString();

  late final _list =
      TextEditingController(text: _plain(widget.course.listPrice));
  late final _min = TextEditingController(text: _plain(widget.course.minPrice));
  late bool _offerOn = widget.course.offerActive;
  late bool _byPercent = false;
  late final _offer = TextEditingController(
      text: widget.course.offerActive ? _plain(widget.course.offerPrice) : '');
  late DateTime? _endsAt =
      widget.course.offerActive ? widget.course.offerEndsAt : null;
  late final _telegram =
      TextEditingController(text: widget.course.activationTelegram ?? '');
  bool _saving = false;
  String? _error;

  CoursePalette get pal => CoursePalette(widget.dark);

  @override
  void dispose() {
    _list.dispose();
    _min.dispose();
    _offer.dispose();
    _telegram.dispose();
    super.dispose();
  }

  static num? _num(TextEditingController c) {
    final t = c.text.replaceAll(',', '').trim();
    return t.isEmpty ? null : num.tryParse(t);
  }

  /// The typed account (null when the field is empty).
  String? get _telegramValue => telegramAccount(_telegram.text);

  num? get _listValue => _num(_list);
  num? get _minValue => _num(_min);

  /// The discounted price, from the price field or the percentage field.
  num? get _offerValue {
    final v = _num(_offer);
    final list = _listValue;
    if (v == null) return null;
    if (!_byPercent) return v;
    if (list == null || v <= 0 || v >= 100) return null;
    return (list * (100 - v) / 100).round();
  }

  /// Why the form cannot be saved yet; null when it can.
  String? get _problem {
    final list = _listValue, min = _minValue;
    if (list != null && list <= 0) return 'السعر يجب أن يكون أكبر من صفر';
    if (min != null && list != null && min > list) {
      return 'الحد الأدنى أكبر من السعر';
    }
    if (widget.isOwner &&
        _telegram.text.trim().isNotEmpty &&
        _telegramValue == null) {
      return 'حساب تيليجرام غير صحيح. اكتب المعرّف مثل @name أو الرابط t.me/name';
    }
    if (!_offerOn) return null;
    if (list == null) return 'حدّد سعر الكورس أولاً';
    final o = _offerValue;
    if (o == null) {
      return _byPercent ? 'اكتب نسبة خصم بين 1 و99' : 'اكتب السعر بعد الخصم';
    }
    if (o >= list) return 'السعر بعد الخصم يجب أن يكون أقل من السعر';
    if (min != null && o < min) {
      return 'السعر بعد الخصم أقل من الحد الأدنى (${formatCoursePrice(min)})';
    }
    if (_endsAt != null && !_endsAt!.isAfter(DateTime.now())) {
      return 'تاريخ انتهاء الخصم يجب أن يكون في المستقبل';
    }
    return null;
  }

  Future<void> _pickEnd() async {
    final now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      initialDate: _endsAt ?? now.add(const Duration(days: 7)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      helpText: 'ينتهي الخصم في',
    );
    if (day == null) return;
    // Until the end of that day.
    setState(() => _endsAt = DateTime(day.year, day.month, day.day, 23, 59));
  }

  Future<void> _save() async {
    if (_problem != null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = CoursesRepository();
    final c = widget.course;
    try {
      final list = _listValue, min = _minValue;
      final offer = _offerOn ? _offerValue : null;
      final priceChanged = list != c.listPrice || min != c.minPrice;
      // A discount that the new price would break goes first.
      if (priceChanged && c.offerPrice != null) {
        final keeps = offer != null &&
            list != null &&
            offer < list &&
            (min == null || offer >= min);
        if (!keeps) await repo.setCourseOffer(c.id, offerPrice: null);
      }
      if (widget.isOwner && priceChanged) {
        await repo.setCoursePrice(c.id, listPrice: list, minPrice: min);
      }
      final offerChanged = offer != (c.offerActive ? c.offerPrice : null) ||
          (offer != null && _endsAt != c.offerEndsAt);
      if (offerChanged) {
        await repo.setCourseOffer(c.id, offerPrice: offer, endsAt: _endsAt);
      }
      if (widget.isOwner && _telegramValue != c.activationTelegram) {
        await repo.setActivationTelegram(c.id, _telegramValue);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = courseErrorText(e);
        });
      }
    }
  }

  Widget _numberField(TextEditingController c, String label,
      {bool enabled = true, String? suffix}) {
    return TextField(
      controller: c,
      enabled: enabled,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      textDirection: TextDirection.ltr,
      onChanged: (_) => setState(() {}),
      style: pal.style(16, weight: FontWeight.w600),
      decoration: InputDecoration(
        labelText: label,
        suffixText: suffix ?? 'د.ع',
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        isDense: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = homeAccent(pal.dark);
    final list = _listValue;
    final offer = _offerOn ? _offerValue : null;
    final percent = (offer != null && list != null && list > 0 && offer < list)
        ? (((list - offer) / list) * 100).round()
        : null;
    final problem = _problem;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: pal.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text('السعر والخصم', style: pal.style(18, weight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(widget.course.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    pal.style(14, weight: FontWeight.w500, color: pal.muted)),
            const SizedBox(height: 16),

            // Price and minimum (owner only).
            Row(children: [
              Expanded(
                  child: _numberField(_list, 'سعر الكورس',
                      enabled: widget.isOwner)),
              const SizedBox(width: 12),
              Expanded(
                  child: _numberField(_min, 'الحد الأدنى',
                      enabled: widget.isOwner)),
            ]),
            if (!widget.isOwner)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('السعر والحد الأدنى يحددهما مالك المنصة.',
                    style: pal.style(12, color: pal.muted)),
              ),
            const SizedBox(height: 16),

            // Discount.
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _offerOn,
              onChanged: (v) => setState(() => _offerOn = v),
              title: Text('خصم على الكورس',
                  style: pal.style(16, weight: FontWeight.w700)),
              subtitle: Text('لا يقل عن الحد الأدنى للكورس',
                  style: pal.style(12, color: pal.muted)),
            ),
            if (_offerOn) ...[
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('السعر بعد الخصم')),
                  ButtonSegment(value: true, label: Text('نسبة الخصم')),
                ],
                selected: {_byPercent},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() {
                  // Keep the same discount when switching the way it is typed.
                  final before = _offerValue;
                  _byPercent = s.first;
                  if (before != null && list != null && list > 0) {
                    _offer.text = _byPercent
                        ? (((list - before) / list) * 100).round().toString()
                        : before.round().toString();
                  }
                }),
              ),
              const SizedBox(height: 12),
              _numberField(
                _offer,
                _byPercent ? 'نسبة الخصم' : 'السعر بعد الخصم',
                suffix: _byPercent ? '%' : 'د.ع',
              ),
              const SizedBox(height: 12),
              // End date.
              Material(
                color: pal.cardAlt,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _pickEnd,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 12),
                    child: Row(children: [
                      Icon(Icons.event_outlined, size: 20, color: accent),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _endsAt == null
                              ? 'بدون تاريخ انتهاء'
                              : 'ينتهي في ${_endsAt!.year}/${_endsAt!.month}/${_endsAt!.day}',
                          style: pal.style(14, weight: FontWeight.w600),
                        ),
                      ),
                      if (_endsAt != null)
                        IconButton(
                          tooltip: 'بدون تاريخ انتهاء',
                          icon: Icon(Icons.close_rounded,
                              size: 20, color: pal.muted),
                          onPressed: () => setState(() => _endsAt = null),
                        )
                      else
                        Text('اختيار',
                            style: pal.style(14,
                                weight: FontWeight.w600, color: accent)),
                    ]),
                  ),
                ),
              ),
              if (offer != null && percent != null && list != null) ...[
                const SizedBox(height: 12),
                // What students will see.
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: pal.dark ? 0.18 : 0.07),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(children: [
                    Text(formatCoursePrice(offer),
                        style: pal.style(18, weight: FontWeight.w700)),
                    const SizedBox(width: 8),
                    Text(formatCoursePrice(list),
                        style: pal
                            .style(14, color: pal.muted)
                            .copyWith(decoration: TextDecoration.lineThrough)),
                    const Spacer(),
                    Text('خصم $percent%',
                        style: pal.style(14,
                            weight: FontWeight.w700, color: accent)),
                  ]),
                ),
              ],
            ],
            // Who activates this course (owner only).
            if (widget.isOwner) ...[
              const SizedBox(height: 16),
              TextField(
                controller: _telegram,
                keyboardType: TextInputType.url,
                autocorrect: false,
                textDirection: TextDirection.ltr,
                onChanged: (_) => setState(() {}),
                style: pal.style(16, weight: FontWeight.w600),
                decoration: InputDecoration(
                  labelText: 'حساب تيليجرام لتفعيل هذا الكورس',
                  hintText: '@name',
                  hintTextDirection: TextDirection.ltr,
                  helperText:
                      'زر التفعيل يفتح هذا الحساب. اتركه فارغاً للحساب الأساسي.',
                  helperStyle: pal.style(12, color: pal.muted),
                  helperMaxLines: 2,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12)),
                  isDense: true,
                ),
              ),
            ],
            if (problem != null || _error != null) ...[
              const SizedBox(height: 12),
              Text(_error ?? problem!,
                  style: pal.style(13,
                      weight: FontWeight.w600, color: const Color(0xFFE5484D))),
            ],
            const SizedBox(height: 16),
            SizedBox(
              height: 48,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: CoursePalette.primary,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _saving || problem != null ? null : _save,
                child: _saving
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.5, color: Colors.white),
                      )
                    : const Text('حفظ',
                        style: TextStyle(
                            fontFamily: 'Cairo',
                            fontSize: 16,
                            fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
