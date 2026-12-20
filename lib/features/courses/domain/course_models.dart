// Theory course ("نظري") data, as stored in Supabase (phase 1 migration).

enum CourseStatus { draft, pendingReview, published, archived }

CourseStatus courseStatusFrom(String? value) {
  switch (value) {
    case 'pending_review':
      return CourseStatus.pendingReview;
    case 'published':
      return CourseStatus.published;
    case 'archived':
      return CourseStatus.archived;
    default:
      return CourseStatus.draft;
  }
}

extension CourseStatusX on CourseStatus {
  String get dbValue => switch (this) {
        CourseStatus.draft => 'draft',
        CourseStatus.pendingReview => 'pending_review',
        CourseStatus.published => 'published',
        CourseStatus.archived => 'archived',
      };

  String get label => switch (this) {
        CourseStatus.draft => 'مسودة',
        CourseStatus.pendingReview => 'بانتظار المراجعة',
        CourseStatus.published => 'منشور',
        CourseStatus.archived => 'مؤرشف',
      };
}

class Course {
  final String id;
  final String title;
  final String description;
  final String? coverPath;

  /// Lecturer's photo on the course card and page. The database copies it
  /// from his profile photo (users.photo_url); a course of a lecturer without
  /// one keeps the photo uploaded for it before. Null = initials.
  final String? lecturerPhotoPath;

  /// First stage (courses.stage); older app builds read only this.
  final String stage;

  /// Every stage the course is for (course_stages), first stage included.
  final List<String> stages;

  /// 'طب' for now (courses.specialty).
  final String specialty;
  final String lecturerId;
  final CourseStatus status;
  final num? listPrice;
  final num? minPrice;

  /// Discounted price set by the owner or an admin; null = no discount.
  final num? offerPrice;

  /// The discount ends then; null = until removed.
  final DateTime? offerEndsAt;
  final DateTime? publishedAt;

  /// Telegram account that activates this course, set by the owner; null =
  /// the main account (kActivationTelegram).
  final String? activationTelegram;
  final List<String> universities;
  final int itemCount;

  Course({
    required this.id,
    required this.title,
    required this.description,
    required this.coverPath,
    this.lecturerPhotoPath,
    required this.stage,
    List<String>? stages,
    this.specialty = 'طب',
    required this.lecturerId,
    required this.status,
    required this.listPrice,
    required this.minPrice,
    this.offerPrice,
    this.offerEndsAt,
    required this.publishedAt,
    this.activationTelegram,
    required this.universities,
    required this.itemCount,
  }) : stages = stages ?? (stage.isEmpty ? const [] : [stage]);

  /// "المرحلة الرابعة، المرحلة الخامسة"
  String get stagesLabel => stages.join('، ');

  /// A discount is on now (set, below the price, not ended).
  bool get offerActive {
    final o = offerPrice, l = listPrice;
    if (o == null || l == null || o >= l) return false;
    final end = offerEndsAt;
    return end == null || end.isAfter(DateTime.now());
  }

  /// What a student pays now: the discounted price while it is on.
  num? get price => offerActive ? offerPrice : listPrice;

  /// "20" for 20% off; 0 without a discount.
  int get offerPercent => offerActive && (listPrice ?? 0) > 0
      ? (((listPrice! - offerPrice!) / listPrice!) * 100).round()
      : 0;

  /// Once published (even if later archived) lectures are hidden, never
  /// deleted, so students' notes on them survive.
  bool get wasPublished => publishedAt != null;

  factory Course.fromJson(Map<String, dynamic> j) {
    final unis = (j['course_universities'] as List? ?? const [])
        .map((e) => (e as Map)['university']?.toString() ?? '')
        .where((u) => u.isNotEmpty)
        .toList()
      ..sort();
    final stage = j['stage']?.toString() ?? '';
    // First stage first, the others in the official order.
    final stageRows = (j['course_stages'] as List? ?? const [])
        .map((e) => (e as Map)['stage']?.toString().trim() ?? '')
        .where((s) => s.isNotEmpty)
        .toSet();
    final stages = <String>[
      if (stage.trim().isNotEmpty) stage.trim(),
      ...(stageRows.toList()..sort(_stageOrder))
          .where((s) => s != stage.trim()),
    ];
    final countList = j['course_items'] as List?;
    final count = (countList != null && countList.isNotEmpty)
        ? ((countList.first as Map)['count'] as num?)?.toInt() ?? 0
        : 0;
    return Course(
      id: j['id'].toString(),
      title: j['title']?.toString() ?? '',
      description: j['description']?.toString() ?? '',
      coverPath: j['cover_path']?.toString(),
      lecturerPhotoPath: j['lecturer_photo_path']?.toString(),
      stage: stage,
      stages: stages,
      specialty: (j['specialty']?.toString().trim().isNotEmpty ?? false)
          ? j['specialty'].toString().trim()
          : 'طب',
      lecturerId: j['lecturer_id']?.toString() ?? '',
      status: courseStatusFrom(j['status']?.toString()),
      listPrice: j['list_price'] as num?,
      minPrice: j['min_price'] as num?,
      offerPrice: j['offer_price'] as num?,
      offerEndsAt:
          DateTime.tryParse(j['offer_ends_at']?.toString() ?? '')?.toLocal(),
      publishedAt: DateTime.tryParse(j['published_at']?.toString() ?? ''),
      activationTelegram: j['activation_telegram']?.toString(),
      universities: unis,
      itemCount: count,
    );
  }
}

/// Sorts stage names by their number (الأولى .. السادسة, then the rest).
int _stageOrder(String a, String b) {
  const order = [
    'الأولى',
    'الثانية',
    'الثالثة',
    'الرابعة',
    'الخامسة',
    'السادسة',
    'امتياز',
    'مقيم',
    'أخصائي',
    'استشاري',
  ];
  int rank(String s) {
    final i = order.indexWhere(s.contains);
    return i < 0 ? order.length : i;
  }

  final r = rank(a).compareTo(rank(b));
  return r != 0 ? r : a.compareTo(b);
}

class CourseFolder {
  final String id;
  final String courseId;
  final String? parentId;
  final String title;
  final int orderIndex;
  final bool isHidden;

  const CourseFolder({
    required this.id,
    required this.courseId,
    required this.parentId,
    required this.title,
    required this.orderIndex,
    required this.isHidden,
  });

  factory CourseFolder.fromJson(Map<String, dynamic> j) => CourseFolder(
        id: j['id'].toString(),
        courseId: j['course_id'].toString(),
        parentId: j['parent_id']?.toString(),
        title: j['title']?.toString() ?? '',
        orderIndex: (j['order_index'] as num?)?.toInt() ?? 0,
        isHidden: j['is_hidden'] == true,
      );
}

/// One "practice this lecture" link to a question bank.
/// A bank question the lecturer may add to a lecture's MCQ.
class BankQuestionPick {
  final int id;
  final String preview;
  final String? subTitle;
  final String? source;
  const BankQuestionPick({
    required this.id,
    required this.preview,
    this.subTitle,
    this.source,
  });
}

class CourseItemLink {
  final String id;
  final String itemId;
  final String linkType; // subject | title | subtitle | question
  final int subjectId;
  final String subjectName;
  final String? title;
  final String? subTitle;
  final int? titleRowId;

  /// One picked question (link_type 'question').
  final int? questionId;

  /// Start of that question's text, shown to the lecturer.
  final String? label;

  const CourseItemLink({
    required this.id,
    required this.itemId,
    required this.linkType,
    required this.subjectId,
    required this.subjectName,
    required this.title,
    required this.subTitle,
    required this.titleRowId,
    this.questionId,
    this.label,
  });

  bool get isQuestion => linkType == 'question';

  String get display => switch (linkType) {
        'subject' => '$subjectName (كل المادة)',
        'title' => '$subjectName › $title',
        'question' => 'سؤال: ${label ?? '#$questionId'}',
        _ => '$subjectName › $title › $subTitle',
      };

  factory CourseItemLink.fromJson(Map<String, dynamic> j) => CourseItemLink(
        id: j['id'].toString(),
        itemId: j['item_id'].toString(),
        linkType: j['link_type']?.toString() ?? 'subject',
        subjectId: (j['subject_id'] as num).toInt(),
        subjectName: (j['subjects'] as Map?)?['name']?.toString() ?? '',
        title: j['title']?.toString(),
        subTitle: j['sub_title']?.toString(),
        titleRowId: (j['title_row_id'] as num?)?.toInt(),
        questionId: (j['question_id'] as num?)?.toInt(),
        label: j['label']?.toString(),
      );
}

/// One PDF lecture. [slideId] is the PDF's identity for notes and recordings.
class CourseItem {
  final String id;
  final String courseId;
  final String? folderId;
  final String slideId;
  final String title;
  final int orderIndex;
  final bool isFreePreview;
  final bool isHidden;
  final String pdfPath;
  final String stationId;
  final List<CourseItemLink> links;

  /// Total length of the lecturer's voice recordings (ms), kept current by
  /// a database trigger (course_items.voice_ms). 0 = no recording.
  final int voiceMs;

  const CourseItem({
    required this.id,
    required this.courseId,
    required this.folderId,
    required this.slideId,
    required this.title,
    required this.orderIndex,
    required this.isFreePreview,
    required this.isHidden,
    required this.pdfPath,
    required this.stationId,
    required this.links,
    this.voiceMs = 0,
  });

  factory CourseItem.fromJson(Map<String, dynamic> j) {
    final slide = (j['slides'] as Map?) ?? const {};
    final links = (j['course_item_links'] as List? ?? const [])
        .map(
            (e) => CourseItemLink.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    return CourseItem(
      id: j['id'].toString(),
      courseId: j['course_id'].toString(),
      folderId: j['folder_id']?.toString(),
      slideId: j['slide_id'].toString(),
      title: j['title']?.toString() ?? '',
      orderIndex: (j['order_index'] as num?)?.toInt() ?? 0,
      isFreePreview: j['is_free_preview'] == true,
      isHidden: j['is_hidden'] == true,
      pdfPath: slide['pdf_url']?.toString() ?? '',
      stationId: slide['station_id']?.toString() ?? '',
      links: links,
      voiceMs: (j['voice_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Folders and lectures of one course.
class CourseTree {
  final List<CourseFolder> folders;
  final List<CourseItem> items;

  const CourseTree({required this.folders, required this.items});

  List<CourseFolder> childFolders(String? parentId) =>
      folders.where((f) => f.parentId == parentId).toList()
        ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

  List<CourseItem> childItems(String? folderId) =>
      items.where((i) => i.folderId == folderId).toList()
        ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

  /// The folder and every folder under it.
  Set<String> subtreeFolderIds(String folderId) {
    final out = <String>{folderId};
    var frontier = [folderId];
    while (frontier.isNotEmpty) {
      final next = folders
          .where((f) => f.parentId != null && frontier.contains(f.parentId))
          .map((f) => f.id)
          .where(out.add)
          .toList();
      frontier = next;
    }
    return out;
  }

  int itemCountUnder(String folderId) {
    final ids = subtreeFolderIds(folderId);
    return items
        .where((i) => i.folderId != null && ids.contains(i.folderId))
        .length;
  }

  /// "Folder A / Sub B" path, for the move picker.
  String folderPath(String folderId) {
    final byId = {for (final f in folders) f.id: f};
    final parts = <String>[];
    String? cur = folderId;
    var guard = 0;
    while (cur != null && byId.containsKey(cur) && guard++ < 50) {
      parts.insert(0, byId[cur]!.title);
      cur = byId[cur]!.parentId;
    }
    return parts.join(' / ');
  }
}

/// A row of the `titles` table, for the bank-link picker.
class BankTitleRow {
  /// titles.id; null when the questions have no row in titles.
  final int? id;
  final String name;
  final String subTitle;
  final int totalQuestions;

  const BankTitleRow({
    required this.id,
    required this.name,
    required this.subTitle,
    required this.totalQuestions,
  });

  factory BankTitleRow.fromJson(Map<String, dynamic> j) => BankTitleRow(
        id: (j['id'] as num?)?.toInt(),
        name: j['name']?.toString() ?? '',
        subTitle: j['sub_title']?.toString() ?? '',
        totalQuestions: (j['total_questions'] as num?)?.toInt() ?? 0,
      );
}

/// A course as a student sees it in the course lists (explore, الكورسات).
/// The numbers count only what students see (no hidden lectures).
class StudentCourse {
  final Course course;
  final String lecturerName;
  final bool hasAccess;
  final int pdfCount;
  final int freeCount;

  /// Total length of the lecturer's voice recordings (ms).
  final int voiceMs;

  /// At least one lecture has "practice this lecture" bank links.
  final bool hasBank;

  /// Average stars (1-5), null while nobody has rated.
  final double? ratingAvg;
  final int ratingCount;

  /// This user's own stars, null if he has not rated.
  final int? myRating;

  const StudentCourse({
    required this.course,
    required this.lecturerName,
    required this.hasAccess,
    this.pdfCount = 0,
    this.freeCount = 0,
    this.voiceMs = 0,
    this.hasBank = false,
    this.ratingAvg,
    this.ratingCount = 0,
    this.myRating,
  });

  /// Published within the last 21 days.
  bool get isNew {
    final at = course.publishedAt;
    return at != null && DateTime.now().difference(at).inDays < 21;
  }

  /// The same course after this user gave [stars]: average and count are
  /// updated here, so the screen does not wait for a reload.
  StudentCourse withMyRating(int stars) {
    final avg = ratingAvg ?? 0;
    final old = myRating;
    final count = old == null ? ratingCount + 1 : ratingCount;
    final sum = avg * ratingCount - (old ?? 0) + stars;
    return StudentCourse(
      course: course,
      lecturerName: lecturerName,
      hasAccess: hasAccess,
      pdfCount: pdfCount,
      freeCount: freeCount,
      voiceMs: voiceMs,
      hasBank: hasBank,
      ratingAvg: count == 0 ? null : sum / count,
      ratingCount: count,
      myRating: stars,
    );
  }
}

/// What this student sent for a course. [canComment] is false while the
/// database has no place for an opinion yet (SQL of 2026-12-20 not run).
class MyCourseReview {
  final int? stars;
  final String comment;
  final bool canComment;
  const MyCourseReview({this.stars, this.comment = '', this.canComment = true});
}

/// One student's rating as the owner and the course's lecturer read it.
/// [studentName] is empty for the lecturer.
class CourseReview {
  final int stars;
  final String comment;
  final String studentName;
  final DateTime? at;
  const CourseReview(
      {required this.stars, this.comment = '', this.studentName = '', this.at});

  factory CourseReview.fromJson(Map<String, dynamic> j) => CourseReview(
        stars: (j['stars'] as num?)?.toInt() ?? 0,
        comment: j['comment']?.toString().trim() ?? '',
        studentName: j['student_name']?.toString().trim() ?? '',
        at: DateTime.tryParse(j['rated_at']?.toString() ?? '')?.toLocal(),
      );
}

/// Several courses sold at one price (explore tab only). Activating it
/// gives ordinary course subscriptions, so after buying the student just
/// has the courses.
class CourseBundle {
  final String id;
  final String title;
  final String description;
  final num price;

  /// Its courses, in the order the admin chose.
  final List<String> courseIds;

  /// Sum of the courses' own prices ("بدل …").
  final num listTotal;

  /// How many of its courses this user can already open.
  final int ownedCount;

  /// What this user pays: the bundle price minus the shares of the courses
  /// he already has (each course's share = price * its list price / total).
  final num myPrice;

  const CourseBundle({
    required this.id,
    required this.title,
    this.description = '',
    required this.price,
    required this.courseIds,
    required this.listTotal,
    this.ownedCount = 0,
    num? myPrice,
  }) : myPrice = myPrice ?? price;

  factory CourseBundle.fromJson(Map<String, dynamic> j) => CourseBundle(
        id: j['bundle_id'].toString(),
        title: (j['title'] ?? '').toString(),
        description: (j['description'] ?? '').toString(),
        price: (j['price'] as num?) ?? 0,
        courseIds: [
          for (final id in (j['course_ids'] as List? ?? const [])) id.toString()
        ],
        listTotal: (j['list_total'] as num?) ?? 0,
        ownedCount: (j['owned_count'] as num?)?.toInt() ?? 0,
        myPrice: j['my_price'] as num?,
      );

  int get courseCount => courseIds.length;
  bool get ownsAll => courseCount > 0 && ownedCount >= courseCount;
  num get saving => listTotal > price ? listTotal - price : 0;

  /// He has some of its courses, so he pays less than the bundle price.
  bool get reducedForMe => ownedCount > 0 && !ownsAll && myPrice < price;

  /// Saving in whole percent of [listTotal]; 0 when there is none.
  int get savingPercent =>
      listTotal > 0 ? ((saving / listTotal) * 100).round() : 0;
}

/// "45 min", "2 h", "3 h 20 min": total voice length on cards and rows.
/// Rounded up, so a short recording still shows "1 min".
String formatVoiceDuration(int ms) {
  final minutes = (ms / 60000).ceil();
  if (minutes < 60) return '$minutes min';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '$h h' : '$h h $m min';
}

extension StudentTree on CourseTree {
  /// What a student sees: hidden folders (and everything under them) and
  /// hidden lectures are left out.
  CourseTree visibleToStudents() {
    final hiddenRoots = folders.where((f) => f.isHidden).map((f) => f.id);
    final hidden = <String>{};
    for (final id in hiddenRoots) {
      hidden.addAll(subtreeFolderIds(id));
    }
    return CourseTree(
      folders: folders.where((f) => !hidden.contains(f.id)).toList(),
      items: items
          .where((i) =>
              !i.isHidden &&
              (i.folderId == null || !hidden.contains(i.folderId)))
          .toList(),
    );
  }
}
