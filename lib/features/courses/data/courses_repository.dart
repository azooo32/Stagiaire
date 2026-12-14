import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';
import '../domain/course_models.dart';
import 'course_file_cache.dart';
import 'course_storage.dart';

/// Lecturer-side access to theory courses. Every rule (who edits what) is
/// enforced by Supabase RLS; this class only shapes the calls.
class CoursesRepository {
  CoursesRepository._();
  static final CoursesRepository _instance = CoursesRepository._();
  factory CoursesRepository() => _instance;

  SupabaseClient get _db => SupabaseService().client;
  String? get _uid => _db.auth.currentUser?.id;

  static const String _courseSelect =
      '*, course_universities(university), course_items(count)';
  static const String _itemSelect =
      '*, slides(pdf_url, station_id), course_item_links(*, subjects(name))';

  // ── Courses ─────────────────────────────────────────────────────────────

  /// Courses this user manages: the owner sees all, a lecturer his own and
  /// those he is a member of.
  Future<List<Course>> fetchManagedCourses({required bool isOwner}) async {
    final uid = _uid;
    if (uid == null) return const [];
    var query = _db.from('courses').select(_courseSelect);
    if (!isOwner) {
      final memberRows = await _db
          .from('course_members')
          .select('course_id')
          .eq('user_id', uid);
      final ids = (memberRows as List)
          .map((r) => (r as Map)['course_id'].toString())
          .toList();
      query = query.or(ids.isEmpty
          ? 'lecturer_id.eq.$uid'
          : 'lecturer_id.eq.$uid,id.in.(${ids.join(',')})');
    }
    final rows = await query.order('created_at', ascending: false);
    return (rows as List)
        .map((r) => Course.fromJson(Map<String, dynamic>.from(r as Map)))
        .toList();
  }

  Future<Course?> fetchCourse(String courseId) async {
    final row = await _db
        .from('courses')
        .select(_courseSelect)
        .eq('id', courseId)
        .maybeSingle();
    return row == null ? null : Course.fromJson(Map<String, dynamic>.from(row));
  }

  /// Creates the course, its universities and its hidden PDF station.
  Future<String> createCourse({
    required String title,
    required String stage,
    required List<String> universities,
    String? description,
  }) async {
    final id = await _db.rpc('create_course', params: {
      'p_title': title,
      'p_stage': stage,
      'p_universities': universities,
      'p_description': (description ?? '').trim().isEmpty ? null : description,
    });
    return id.toString();
  }

  Future<void> updateCourse({
    required Course course,
    required String title,
    required String description,
    required String stage,
    required List<String> universities,
  }) async {
    await _db.from('courses').update({
      'title': title,
      'description': description.trim().isEmpty ? null : description,
      'stage': stage,
    }).eq('id', course.id);

    final removed =
        course.universities.where((u) => !universities.contains(u)).toList();
    final added =
        universities.where((u) => !course.universities.contains(u)).toList();
    // Add first, then remove: the course never has zero universities.
    if (added.isNotEmpty) {
      await _db.from('course_universities').insert(
          [for (final u in added) {'course_id': course.id, 'university': u}]);
    }
    if (removed.isNotEmpty) {
      await _db
          .from('course_universities')
          .delete()
          .eq('course_id', course.id)
          .inFilter('university', removed);
    }
  }

  Future<String> setCover(Course course, File image) async {
    final path = await CourseStorage.uploadCover(course.id, image);
    await _db.from('courses').update({'cover_path': path}).eq('id', course.id);
    final old = course.coverPath;
    if (old != null && old.isNotEmpty && old != path) {
      await CourseStorage.removePaths([old]);
    }
    return path;
  }

  /// Lecturer: draft <-> pending_review. Owner: any status.
  Future<void> setStatus(String courseId, CourseStatus status) async {
    await _db
        .from('courses')
        .update({'status': status.dbValue}).eq('id', courseId);
  }

  // ── Tree ────────────────────────────────────────────────────────────────

  Future<CourseTree> fetchTree(String courseId) async {
    final results = await Future.wait([
      _db.from('course_folders').select().eq('course_id', courseId),
      _db.from('course_items').select(_itemSelect).eq('course_id', courseId),
    ]);
    final folders = (results[0] as List)
        .map((r) => CourseFolder.fromJson(Map<String, dynamic>.from(r as Map)))
        .toList();
    final items = (results[1] as List)
        .map((r) => CourseItem.fromJson(Map<String, dynamic>.from(r as Map)))
        .toList();
    return CourseTree(folders: folders, items: items);
  }

  // ── Folders ─────────────────────────────────────────────────────────────

  Future<void> createFolder({
    required String courseId,
    required String? parentId,
    required String title,
    required int orderIndex,
  }) async {
    await _db.from('course_folders').insert({
      'course_id': courseId,
      'parent_id': parentId,
      'title': title,
      'order_index': orderIndex,
    });
  }

  Future<void> renameFolder(String folderId, String title) async {
    await _db.from('course_folders').update({'title': title}).eq('id', folderId);
  }

  Future<void> setFolderHidden(String folderId, bool hidden) async {
    await _db
        .from('course_folders')
        .update({'is_hidden': hidden}).eq('id', folderId);
  }

  /// Hard delete, only before the first publish (RLS refuses later).
  /// Lectures inside go too; their files are removed from storage after.
  Future<void> deleteFolder(CourseTree tree, CourseFolder folder) async {
    final ids = tree.subtreeFolderIds(folder.id);
    final inside = tree.items
        .where((i) => i.folderId != null && ids.contains(i.folderId))
        .toList();
    await _db.from('course_folders').delete().eq('id', folder.id);
    await CourseStorage.removePaths(inside.map((i) => i.pdfPath));
    for (final item in inside) {
      await CourseStorage.removeLectureAudios(item.courseId, item.slideId);
    }
  }

  // ── Lectures ────────────────────────────────────────────────────────────

  /// Uploads the PDF, then registers it (slides row + course_items row).
  /// If registering fails the uploaded file is removed again.
  Future<String> uploadPdf({
    required String courseId,
    required String? folderId,
    required File file,
    required String title,
    bool isFreePreview = false,
  }) async {
    final path = await CourseStorage.uploadPdf(courseId, file);
    try {
      final res = await _db.rpc('course_add_pdf', params: {
        'p_course_id': courseId,
        'p_folder_id': folderId,
        'p_title': title,
        'p_storage_path': path,
        'p_is_free_preview': isFreePreview,
      });
      return (res as Map)['item_id'].toString();
    } catch (e) {
      await CourseStorage.removePaths([path]);
      rethrow;
    }
  }

  Future<void> renameItem(CourseItem item, String title) async {
    await _db.from('course_items').update({'title': title}).eq('id', item.id);
    // The PDF player shows slides.title as the page heading.
    await _db.from('slides').update({'title': title}).eq('id', item.slideId);
  }

  /// New file, same lecture: slide_id stays, so students keep their notes
  /// and the lecturer's recordings stay attached.
  Future<void> replaceItemPdf(CourseItem item, File file) async {
    final newPath = await CourseStorage.uploadPdf(item.courseId, file);
    try {
      await _db.from('slides').update({
        'pdf_url': newPath,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }).eq('id', item.slideId);
    } catch (e) {
      await CourseStorage.removePaths([newPath]);
      rethrow;
    }
    await CourseStorage.removePaths([item.pdfPath]);
  }

  Future<void> setItemFreePreview(String itemId, bool value) async {
    await _db
        .from('course_items')
        .update({'is_free_preview': value}).eq('id', itemId);
  }

  Future<void> setItemHidden(String itemId, bool hidden) async {
    await _db.from('course_items').update({'is_hidden': hidden}).eq('id', itemId);
  }

  Future<void> moveItem(String itemId, String? folderId, int orderIndex) async {
    await _db.from('course_items').update({
      'folder_id': folderId,
      'order_index': orderIndex,
    }).eq('id', itemId);
  }

  /// Hard delete, only before the first publish (RLS refuses later).
  /// The database removes the slides row; the files are removed here.
  Future<void> deleteItem(CourseItem item) async {
    await _db.from('course_items').delete().eq('id', item.id);
    await CourseStorage.removePaths([item.pdfPath]);
    await CourseStorage.removeLectureAudios(item.courseId, item.slideId);
  }

  /// Writes a new order for one list of siblings (folders or lectures).
  Future<void> saveOrder(String table, List<String> idsInOrder) async {
    for (var i = 0; i < idsInOrder.length; i++) {
      await _db.from(table).update({'order_index': i}).eq('id', idsInOrder[i]);
    }
  }

  // ── Student side ────────────────────────────────────────────────────────

  /// Cheap check: does this user see at least one published course?
  /// The "الكورسات" switch only appears when he does, so nothing changes
  /// for students before the first course is published for them.
  Future<bool> hasVisibleCourses() async {
    final rows = await _db
        .from('courses')
        .select('id')
        .inFilter('status', ['published', 'archived'])
        .limit(1);
    return (rows as List).isNotEmpty;
  }

  /// Published courses of the user's stage and university, plus archived
  /// ones he is subscribed to (RLS decides), with lecturer name and lock.
  /// Also removes downloaded lectures the user can no longer open.
  Future<List<StudentCourse>> fetchStudentCourses() async {
    final results = await Future.wait<dynamic>([
      _db
          .from('courses')
          .select(_courseSelect)
          .inFilter('status', ['published', 'archived'])
          .order('published_at', ascending: false),
      _db.rpc('my_course_cards'),
    ]);
    final cards = <String, Map<String, dynamic>>{
      for (final r in (results[1] as List))
        (r as Map)['course_id'].toString(): Map<String, dynamic>.from(r),
    };
    final list = <StudentCourse>[];
    for (final r in (results[0] as List)) {
      final course = Course.fromJson(Map<String, dynamic>.from(r as Map));
      final card = cards[course.id];
      list.add(StudentCourse(
        course: course,
        lecturerName: card?['lecturer_name']?.toString() ?? '',
        hasAccess: card?['has_access'] == true,
      ));
    }
    await CourseFileCache.pruneTo(
      coursesWithAccess: {
        for (final e in cards.entries)
          if (e.value['has_access'] == true) e.key,
      },
      visibleCourses: cards.keys.toSet(),
    );
    return list;
  }

  // ── Bank links ──────────────────────────────────────────────────────────

  /// Bank subjects of one stage. subjects.stage may list several stages.
  Future<List<Map<String, dynamic>>> fetchStageSubjects(String stage) async {
    final rows = await _db
        .from('subjects')
        .select('id, name, stage, total_questions')
        .ilike('stage', '%$stage%')
        .order('name');
    return (rows as List).map((r) => Map<String, dynamic>.from(r as Map)).toList();
  }

  Future<List<BankTitleRow>> fetchTitles(int subjectId) async {
    final rows = await _db
        .from('titles')
        .select('id, name, sub_title, total_questions, title_order, subtitle_order')
        .eq('subject_id', subjectId)
        .order('title_order')
        .order('subtitle_order');
    return (rows as List)
        .map((r) => BankTitleRow.fromJson(Map<String, dynamic>.from(r as Map)))
        .toList();
  }

  Future<void> addLink({
    required String itemId,
    required String linkType,
    required int subjectId,
    String? title,
    String? subTitle,
    int? titleRowId,
    int orderIndex = 0,
  }) async {
    await _db.from('course_item_links').insert({
      'item_id': itemId,
      'link_type': linkType,
      'subject_id': subjectId,
      'title': title,
      'sub_title': subTitle,
      'title_row_id': titleRowId,
      'order_index': orderIndex,
    });
  }

  Future<void> deleteLink(String linkId) async {
    await _db.from('course_item_links').delete().eq('id', linkId);
  }
}

/// Short Arabic text for a Supabase error, for snack bars.
String courseErrorText(Object e) {
  if (e is PostgrestException) {
    final m = e.message.trim();
    // Messages raised by our SQL functions/triggers are already Arabic.
    if (RegExp(r'[؀-ۿ]').hasMatch(m)) return m;
    if (e.code == '42501') return 'غير مصرح لك بهذا الإجراء';
    return 'تعذّر الحفظ: $m';
  }
  if (e is StorageException) {
    return 'تعذّر رفع الملف أو حذفه: ${e.message}';
  }
  if (e is SocketException) return 'لا يوجد اتصال بالإنترنت';
  return 'حدث خطأ: $e';
}
