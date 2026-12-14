import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/providers/app_provider.dart';
import '../../practice/presentation/screens/question_viewer_screen.dart';
import '../../slide_workspace/presentation/screens/pdf_workspace_screen.dart';
import '../../subjects/presentation/screens/subject_topics_screen.dart';
import '../domain/course_models.dart';
import 'widgets/course_palette.dart';

/// Opens the bank part a lecture links to ("تدرّب على هذه المحاضرة").
///
/// Supabase RLS already lets a course subscriber read exactly the linked
/// questions; this only navigates there. A whole-subject link opens the
/// subject page; a title or subtitle link opens its questions directly.
class CoursePracticeNavigator {
  CoursePracticeNavigator._();

  /// The bank links of a lecture, as the PDF player shows them. Locked when
  /// the student only sees the lecture as a free preview.
  static List<PdfPracticeLink> linksFor(CourseItem item, {required bool hasAccess}) => [
        for (final l in item.links)
          PdfPracticeLink(label: l.display, locked: !hasAccess, payload: l),
      ];

  static Future<void> open(BuildContext context, PdfPracticeLink practice) async {
    final link = practice.payload;
    if (link is! CourseItemLink) return;
    if (practice.locked) {
      showCourseSnack(context, 'أسئلة هذه المحاضرة متاحة لمشتركي الكورس');
      return;
    }

    final provider = Provider.of<AppProvider>(context, listen: false);
    final name = link.subjectName;
    if (!provider.isSubjectUnlockedByName(name)) {
      // A link added after the app loaded its access list.
      await provider.fetchUnlockedSubjects();
    }
    if (!context.mounted) return;
    if (!provider.isSubjectUnlockedByName(name)) {
      showCourseSnack(context, 'هذا الجزء من البنك غير متاح لك حالياً');
      return;
    }

    if (link.linkType == 'subject') {
      provider.selectSubject(name);
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => SubjectTopicsScreen(subjectName: name),
      ));
      return;
    }

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      await provider.selectSubject(name);
    } finally {
      if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    }
    if (!context.mounted) return;

    String norm(String? v) => (v ?? '').toLowerCase().trim();
    final questions = provider.questions
        .where((q) =>
            norm(q.topic) == norm(link.title) &&
            (link.linkType == 'title' || norm(q.subTopic) == norm(link.subTitle)))
        .toList();
    if (questions.isEmpty) {
      showCourseSnack(context, 'لا توجد أسئلة لهذا الجزء حالياً');
      return;
    }
    provider.startPracticeSession(questions);
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => const QuestionViewerScreen(),
    ));
  }
}
