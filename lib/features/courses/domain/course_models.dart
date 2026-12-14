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
  final String stage;
  final String lecturerId;
  final CourseStatus status;
  final num? listPrice;
  final num? minPrice;
  final DateTime? publishedAt;
  final List<String> universities;
  final int itemCount;

  const Course({
    required this.id,
    required this.title,
    required this.description,
    required this.coverPath,
    required this.stage,
    required this.lecturerId,
    required this.status,
    required this.listPrice,
    required this.minPrice,
    required this.publishedAt,
    required this.universities,
    required this.itemCount,
  });

  /// Once published (even if later archived) lectures are hidden, never
  /// deleted, so students' notes on them survive.
  bool get wasPublished => publishedAt != null;

  factory Course.fromJson(Map<String, dynamic> j) {
    final unis = (j['course_universities'] as List? ?? const [])
        .map((e) => (e as Map)['university']?.toString() ?? '')
        .where((u) => u.isNotEmpty)
        .toList()
      ..sort();
    final countList = j['course_items'] as List?;
    final count = (countList != null && countList.isNotEmpty)
        ? ((countList.first as Map)['count'] as num?)?.toInt() ?? 0
        : 0;
    return Course(
      id: j['id'].toString(),
      title: j['title']?.toString() ?? '',
      description: j['description']?.toString() ?? '',
      coverPath: j['cover_path']?.toString(),
      stage: j['stage']?.toString() ?? '',
      lecturerId: j['lecturer_id']?.toString() ?? '',
      status: courseStatusFrom(j['status']?.toString()),
      listPrice: j['list_price'] as num?,
      minPrice: j['min_price'] as num?,
      publishedAt: DateTime.tryParse(j['published_at']?.toString() ?? ''),
      universities: unis,
      itemCount: count,
    );
  }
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
class CourseItemLink {
  final String id;
  final String itemId;
  final String linkType; // subject | title | subtitle
  final int subjectId;
  final String subjectName;
  final String? title;
  final String? subTitle;
  final int? titleRowId;

  const CourseItemLink({
    required this.id,
    required this.itemId,
    required this.linkType,
    required this.subjectId,
    required this.subjectName,
    required this.title,
    required this.subTitle,
    required this.titleRowId,
  });

  String get display => switch (linkType) {
        'subject' => '$subjectName (كل المادة)',
        'title' => '$subjectName › $title',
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
  });

  factory CourseItem.fromJson(Map<String, dynamic> j) {
    final slide = (j['slides'] as Map?) ?? const {};
    final links = (j['course_item_links'] as List? ?? const [])
        .map((e) => CourseItemLink.fromJson(Map<String, dynamic>.from(e as Map)))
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
    return items.where((i) => i.folderId != null && ids.contains(i.folderId)).length;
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
  final int id;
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
        id: (j['id'] as num).toInt(),
        name: j['name']?.toString() ?? '',
        subTitle: j['sub_title']?.toString() ?? '',
        totalQuestions: (j['total_questions'] as num?)?.toInt() ?? 0,
      );
}

/// A course as a student sees it in the "الكورسات" list.
class StudentCourse {
  final Course course;
  final String lecturerName;
  final bool hasAccess;

  const StudentCourse({
    required this.course,
    required this.lecturerName,
    required this.hasAccess,
  });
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
              !i.isHidden && (i.folderId == null || !hidden.contains(i.folderId)))
          .toList(),
    );
  }
}
