import 'package:flutter/material.dart';

import '../../../../core/constants/universities.dart'
    show kSpecialties, kStages, kUniversities;
import '../../domain/course_models.dart';
import 'course_palette.dart';

class CourseFormResult {
  final String title;
  final String description;
  final String specialty;

  /// One or more, in the official order; the first is courses.stage.
  final List<String> stages;
  final List<String> universities;

  const CourseFormResult({
    required this.title,
    required this.description,
    required this.specialty,
    required this.stages,
    required this.universities,
  });
}

/// Create / edit a course: name, description, specialty, ONE OR MORE
/// stages, ONE OR MORE universities. Returns null when cancelled.
Future<CourseFormResult?> showCourseFormSheet(
  BuildContext context, {
  required bool dark,
  Course? course,
}) {
  return showModalBottomSheet<CourseFormResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: CoursePalette(dark).card,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (_) => _CourseFormSheet(dark: dark, course: course),
  );
}

class _CourseFormSheet extends StatefulWidget {
  final bool dark;
  final Course? course;
  const _CourseFormSheet({required this.dark, this.course});

  @override
  State<_CourseFormSheet> createState() => _CourseFormSheetState();
}

class _CourseFormSheetState extends State<_CourseFormSheet> {
  late final TextEditingController _title =
      TextEditingController(text: widget.course?.title ?? '');
  late final TextEditingController _desc =
      TextEditingController(text: widget.course?.description ?? '');
  late String _specialty = widget.course?.specialty ?? kSpecialties.first;
  late final Set<String> _stages = {...?widget.course?.stages};
  late final Set<String> _unis = {...?widget.course?.universities};
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    super.dispose();
  }

  void _submit() {
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'اكتب اسم الكورس');
      return;
    }
    if (_stages.isEmpty) {
      setState(() => _error = 'اختر مرحلة واحدة على الأقل');
      return;
    }
    if (_unis.isEmpty) {
      setState(() => _error = 'اختر جامعة واحدة على الأقل');
      return;
    }
    // Keep the order of the official list.
    final ordered = kUniversities.where(_unis.contains).toList()
      ..addAll(_unis.where((u) => !kUniversities.contains(u)));
    Navigator.pop(
      context,
      CourseFormResult(
        title: title,
        description: _desc.text.trim(),
        specialty: _specialty,
        stages: [
          ...kStages.where(_stages.contains),
          ..._stages.where((s) => !kStages.contains(s)),
        ],
        universities: ordered,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = CoursePalette(widget.dark);
    final editing = widget.course != null;
    final specialties = {...kSpecialties, _specialty}.toList();

    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.9),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: pal.border,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: Text(editing ? 'تعديل الكورس' : 'كورس جديد',
                  style: pal.style(18, weight: FontWeight.w800)),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
                children: [
                  TextField(
                    controller: _title,
                    style: pal.style(15),
                    decoration: const InputDecoration(
                      labelText: 'اسم الكورس',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _desc,
                    minLines: 2,
                    maxLines: 4,
                    style: pal.style(14, weight: FontWeight.w500),
                    decoration: const InputDecoration(
                      labelText: 'وصف مختصر (اختياري)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: _specialty,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'التخصص',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final sp in specialties)
                        DropdownMenuItem(
                            value: sp, child: Text(sp, style: pal.style(14))),
                    ],
                    onChanged: (v) =>
                        setState(() => _specialty = v ?? _specialty),
                  ),
                  const SizedBox(height: 16),
                  // A course can serve more than one stage.
                  Text('المراحل (${_stages.length})',
                      style: pal.style(14, weight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final st in {...kStages, ..._stages})
                        FilterChip(
                          label: Text(st,
                              style: pal.style(12, weight: FontWeight.w600)),
                          selected: _stages.contains(st),
                          selectedColor:
                              CoursePalette.primary.withValues(alpha: 0.18),
                          checkmarkColor: CoursePalette.primary,
                          onSelected: (on) => setState(() {
                            on ? _stages.add(st) : _stages.remove(st);
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Text('الجامعات (${_unis.length})',
                            style: pal.style(14, weight: FontWeight.w800)),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          if (_unis.length == kUniversities.length) {
                            _unis.clear();
                          } else {
                            _unis.addAll(kUniversities);
                          }
                        }),
                        child: Text(
                          _unis.length == kUniversities.length
                              ? 'إلغاء الكل'
                              : 'تحديد الكل',
                          style: pal.style(12.5, color: CoursePalette.primary),
                        ),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final u in {...kUniversities, ..._unis})
                        FilterChip(
                          label: Text(u,
                              style: pal.style(12, weight: FontWeight.w600)),
                          selected: _unis.contains(u),
                          selectedColor:
                              CoursePalette.primary.withValues(alpha: 0.18),
                          checkmarkColor: CoursePalette.primary,
                          onSelected: (on) => setState(() {
                            on ? _unis.add(u) : _unis.remove(u);
                          }),
                        ),
                    ],
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!,
                        style: pal.style(13, color: const Color(0xFFE5484D))),
                  ],
                ],
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
                child: SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: CoursePalette.primary,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: _submit,
                    child: Text(editing ? 'حفظ التعديلات' : 'إنشاء الكورس',
                        style: const TextStyle(
                            fontFamily: 'Cairo',
                            fontWeight: FontWeight.w800,
                            fontSize: 15)),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
