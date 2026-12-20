import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/constants/universities.dart';
import '../../../core/services/cache_service.dart';
import '../../../core/services/pdf_storage_service.dart';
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

  static const String _courseSelectBase =
      '*, course_universities(university), course_items(count)';

  /// False after the database answered that course_stages does not exist
  /// (classification migration not run yet): courses are then read
  /// without their extra stages.
  static bool _stagesTable = true;

  String get _courseSelect => _stagesTable
      ? '$_courseSelectBase, course_stages(stage)'
      : _courseSelectBase;

  /// Runs a courses query; if course_stages is unknown to the database,
  /// runs it once more without it.
  Future<T> _withStages<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on PostgrestException catch (e) {
      if (_stagesTable && _isMissing(e, 'course_stages')) {
        _stagesTable = false;
        return await run();
      }
      rethrow;
    }
  }

  /// "Relation / column / relationship does not exist" for [name].
  static bool _isMissing(PostgrestException e, String name) =>
      const {'PGRST200', 'PGRST204', 'PGRST205', '42P01', '42703'}
          .contains(e.code) &&
      '${e.message} ${e.details}'.contains(name);
  static const String _itemSelect =
      '*, slides(pdf_url, station_id), course_item_links(*, subjects(name))';

  // ── Courses ─────────────────────────────────────────────────────────────

  /// Courses this user manages: the owner sees all, a lecturer his own and
  /// those he is a member of.
  Future<List<Course>> fetchManagedCourses({required bool isOwner}) async {
    final uid = _uid;
    if (uid == null) return const [];
    return _withStages(() => _managedCourses(uid, isOwner));
  }

  Future<List<Course>> _managedCourses(String uid, bool isOwner) async {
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
    final row = await _withStages(() => _db
        .from('courses')
        .select(_courseSelect)
        .eq('id', courseId)
        .maybeSingle());
    return row == null ? null : Course.fromJson(Map<String, dynamic>.from(row));
  }

  /// Creates the course, its universities and its hidden PDF station, then
  /// its other stages and its specialty.
  Future<String> createCourse({
    required String title,
    required List<String> stages,
    required List<String> universities,
    String specialty = 'طب',
    String? description,
  }) async {
    final id = (await _db.rpc('create_course', params: {
      'p_title': title,
      'p_stage': stages.first,
      'p_universities': universities,
      'p_description': (description ?? '').trim().isEmpty ? null : description,
    }))
        .toString();
    // The database lists the first stage itself (trigger). A database
    // without the classification migration keeps the first stage only.
    try {
      if (stages.length > 1) {
        await _db.from('course_stages').upsert(
          [
            for (final s in stages.skip(1)) {'course_id': id, 'stage': s}
          ],
          onConflict: 'course_id,stage',
          ignoreDuplicates: true,
        );
      }
      if (specialty != 'طب') {
        await _db.from('courses').update({'specialty': specialty}).eq('id', id);
      }
    } on PostgrestException catch (e) {
      if (!_isMissing(e, 'course_stages') && !_isMissing(e, 'specialty')) {
        rethrow;
      }
    }
    return id;
  }

  Future<void> updateCourse({
    required Course course,
    required String title,
    required String description,
    required List<String> stages,
    required List<String> universities,
    String specialty = 'طب',
  }) async {
    await _db.from('courses').update({
      'title': title,
      'description': description.trim().isEmpty ? null : description,
      'stage': stages.first,
      if (specialty != course.specialty) 'specialty': specialty,
    }).eq('id', course.id);

    // Stages: add first, then remove, so the course always has one.
    final addedStages =
        stages.where((s) => !course.stages.contains(s)).toList();
    final removedStages =
        course.stages.where((s) => !stages.contains(s)).toList();
    if (addedStages.isNotEmpty) {
      await _db.from('course_stages').upsert(
        [
          for (final s in addedStages) {'course_id': course.id, 'stage': s}
        ],
        onConflict: 'course_id,stage',
        ignoreDuplicates: true,
      );
    }
    if (removedStages.isNotEmpty) {
      await _db
          .from('course_stages')
          .delete()
          .eq('course_id', course.id)
          .inFilter('stage', removedStages);
    }

    final removed =
        course.universities.where((u) => !universities.contains(u)).toList();
    final added =
        universities.where((u) => !course.universities.contains(u)).toList();
    // Add first, then remove: the course never has zero universities.
    if (added.isNotEmpty) {
      await _db.from('course_universities').insert([
        for (final u in added) {'course_id': course.id, 'university': u}
      ]);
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
  /// Price and minimum: the owner only (the database refuses others).
  Future<void> setCoursePrice(String courseId,
      {required num? listPrice, required num? minPrice}) async {
    await _db.from('courses').update({
      'list_price': listPrice,
      'min_price': minPrice,
    }).eq('id', courseId);
  }

  /// The Telegram account that activates this course (null = the main one).
  /// The owner only (the database refuses others).
  Future<void> setActivationTelegram(String courseId, String? account) async {
    await _db
        .from('courses')
        .update({'activation_telegram': account}).eq('id', courseId);
  }

  /// Discount: the owner and the admins. [offerPrice] null removes it;
  /// [endsAt] null = no end date.
  Future<void> setCourseOffer(String courseId,
      {required num? offerPrice, DateTime? endsAt}) async {
    await _db.rpc('set_course_offer', params: {
      'p_course_id': courseId,
      'p_offer_price': offerPrice,
      'p_ends_at': endsAt?.toUtc().toIso8601String(),
    });
  }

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
    await _db
        .from('course_folders')
        .update({'title': title}).eq('id', folderId);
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
    await _db
        .from('course_items')
        .update({'is_hidden': hidden}).eq('id', itemId);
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

  /// Every published course the user may see (any stage and university
  /// since the classification migration), plus archived ones he has access
  /// to (RLS decides), with lecturer name and lock. The explore tab filters
  /// them; the Theory Courses tab keeps only those he can open.
  /// Also removes downloaded lectures the user can no longer open.
  Future<List<StudentCourse>> fetchStudentCourses() async {
    final results = await Future.wait<dynamic>([
      _withStages(() async => await _db
          .from('courses')
          .select(_courseSelect)
          .inFilter('status', ['published', 'archived']).order('published_at',
              ascending: false)),
      _courseCards(),
    ]);
    final cards = <String, Map<String, dynamic>>{
      for (final r in (results[1] as List))
        (r as Map)['course_id'].toString(): Map<String, dynamic>.from(r),
    };
    final list = <StudentCourse>[];
    for (final r in (results[0] as List)) {
      final course = Course.fromJson(Map<String, dynamic>.from(r as Map));
      final card = cards[course.id];
      final stats = card != null && card.containsKey('pdf_count');
      list.add(StudentCourse(
        course: course,
        lecturerName: card?['lecturer_name']?.toString() ?? '',
        hasAccess: card?['has_access'] == true,
        pdfCount: stats
            ? (card['pdf_count'] as num?)?.toInt() ?? 0
            : course.itemCount,
        freeCount: (card?['free_count'] as num?)?.toInt() ?? 0,
        voiceMs: (card?['voice_ms'] as num?)?.toInt() ?? 0,
        hasBank: card?['has_bank'] == true,
        ratingAvg: (card?['rating_avg'] as num?)?.toDouble(),
        ratingCount: (card?['rating_count'] as num?)?.toInt() ?? 0,
        myRating: (card?['my_rating'] as num?)?.toInt(),
      ));
    }
    lastCourses = list;
    await CourseFileCache.pruneTo(
      coursesWithAccess: {
        for (final e in cards.entries)
          if (e.value['has_access'] == true) e.key,
      },
      visibleCourses: cards.keys.toSet(),
    );
    return list;
  }

  /// One row per visible course: lecturer name, access, and the explore
  /// card numbers (PDFs, voice length, stars). A database without the
  /// explore migration yet has only my_course_cards (no numbers).
  /// The last lists the explore tab loaded, so a course page can offer the
  /// bundles that hold it and a bundle page can show its courses.
  static List<CourseBundle> lastBundles = const [];
  static List<StudentCourse> lastCourses = const [];

  /// Bundles on sale. Empty (never an error) before the bundles SQL is
  /// applied or if the read fails: the courses must still show.
  Future<List<CourseBundle>> fetchBundles() async {
    try {
      final rows = await _db.rpc('explore_bundle_cards') as List;
      final list = [
        for (final r in rows)
          CourseBundle.fromJson(Map<String, dynamic>.from(r as Map)),
      ];
      lastBundles = list;
      return list;
    } catch (e) {
      debugPrint('bundles not loaded: $e');
      return lastBundles;
    }
  }

  /// The bundles that hold [courseId] (from the last explore load).
  static List<CourseBundle> bundlesWith(String courseId) => [
        for (final b in lastBundles)
          if (b.courseIds.contains(courseId)) b
      ];

  /// The courses of [bundle] that the last explore load knows, in order.
  static List<StudentCourse> coursesOf(CourseBundle bundle) {
    final byId = {for (final c in lastCourses) c.course.id: c};
    return [
      for (final id in bundle.courseIds)
        if (byId[id] != null) byId[id]!,
    ];
  }

  Future<List> _courseCards() async {
    try {
      return await _db.rpc('explore_course_cards') as List;
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') {
        return await _db.rpc('my_course_cards') as List;
      }
      rethrow;
    }
  }

  /// The course as its explore card shows it (lecturer name, numbers,
  /// stars), for the lecturer's preview. Null if the database has no row.
  Future<StudentCourse?> fetchCardPreview(Course course) async {
    final rows = await _courseCards();
    for (final r in rows) {
      final card = Map<String, dynamic>.from(r as Map);
      if (card['course_id'].toString() != course.id) continue;
      return StudentCourse(
        course: course,
        lecturerName: card['lecturer_name']?.toString() ?? '',
        hasAccess: false,
        pdfCount: (card['pdf_count'] as num?)?.toInt() ?? course.itemCount,
        freeCount: (card['free_count'] as num?)?.toInt() ?? 0,
        voiceMs: (card['voice_ms'] as num?)?.toInt() ?? 0,
        hasBank: card['has_bank'] == true,
        ratingAvg: (card['rating_avg'] as num?)?.toDouble(),
        ratingCount: (card['rating_count'] as num?)?.toInt() ?? 0,
      );
    }
    return null;
  }

  /// Saves this user's stars (1-5) for a course he is subscribed to.
  /// RLS refuses non-subscribers and the course's own lecturers. [comment]:
  /// his opinion, '' removes it, null leaves it as it is.
  Future<void> rateCourse(String courseId, int stars, {String? comment}) async {
    final uid = _uid;
    if (uid == null) throw const AuthException('سجّل الدخول أولاً');
    final text = comment?.trim();
    await _db.from('course_ratings').upsert(
      {
        'course_id': courseId,
        'user_id': uid,
        'stars': stars,
        if (text != null) 'comment': text.isEmpty ? null : text,
      },
      onConflict: 'course_id,user_id',
    );
  }

  /// What this user sent for a course before.
  Future<MyCourseReview> fetchMyReview(String courseId) async {
    final uid = _uid;
    if (uid == null) throw const AuthException('سجّل الدخول أولاً');
    Future<Map<String, dynamic>?> read(String columns) => _db
        .from('course_ratings')
        .select(columns)
        .eq('course_id', courseId)
        .eq('user_id', uid)
        .maybeSingle();
    try {
      final row = await read('stars, comment');
      return MyCourseReview(
        stars: (row?['stars'] as num?)?.toInt(),
        comment: row?['comment']?.toString() ?? '',
      );
    } on PostgrestException catch (e) {
      if (!_isMissing(e, 'comment')) rethrow;
      final row = await read('stars');
      return MyCourseReview(
          stars: (row?['stars'] as num?)?.toInt(), canComment: false);
    }
  }

  /// The ratings and opinions of a course, newest first. The owner and the
  /// course's lecturers only (the database refuses others).
  Future<List<CourseReview>> fetchReviews(String courseId) async {
    try {
      final rows = await _db
          .rpc('course_reviews', params: {'p_course_id': courseId}) as List;
      return [
        for (final r in rows)
          CourseReview.fromJson(Map<String, dynamic>.from(r as Map)),
      ];
    } on PostgrestException catch (e) {
      if (e.code != 'PGRST202' && e.code != '42883') rethrow;
      throw const PostgrestException(
          message: 'صفحة الآراء غير مفعّلة في قاعدة البيانات بعد.');
    }
  }

  // ── Practice questions inside the PDF ───────────────────────────────────

  /// MCQ of one lecture. Read once and kept on the device next to its PDF
  /// (`cached_pdfs/<slide_id>.mcq.json`), so opening the PDF again downloads
  /// nothing. Read again after [_mcqLifespan] or when the lecturer changed
  /// the links; the kept copy is used when the network fails. The file goes
  /// with the PDF (sign-out, access lost: [CourseFileCache]).
  /// [universities]: those of the course, see [fetchLinkedQuestions].
  Future<List<Map<String, dynamic>>> fetchLectureQuestions(CourseItem item,
      {List<String> universities = const []}) async {
    final sig = [
      for (final l in item.links)
        '${l.id}|${l.linkType}|${l.subjectName}|${l.title}|${l.subTitle}|${l.questionId}',
      'U:${universities.join(',')}',
    ].join(';');
    File? file;
    Map? saved;
    try {
      file = await lectureQuestionsFile(item.slideId);
      if (await file.exists()) {
        final j = jsonDecode(await file.readAsString());
        if (j is Map && j['sig'] == sig && j['rows'] is List) saved = j;
      }
    } catch (_) {}
    List<Map<String, dynamic>> rowsOf(Map m) => [
          for (final r in m['rows'] as List) Map<String, dynamic>.from(r as Map)
        ];
    final at = (saved?['at'] as num?)?.toInt() ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (saved != null && now - at < _mcqLifespan.inMilliseconds) {
      return rowsOf(saved);
    }
    try {
      final rows =
          await fetchLinkedQuestions(item.links, universities: universities);
      if (file != null) {
        try {
          await file
              .writeAsString(jsonEncode({'sig': sig, 'at': now, 'rows': rows}));
        } catch (_) {}
      }
      return rows;
    } catch (e) {
      if (saved != null) return rowsOf(saved);
      rethrow;
    }
  }

  static const Duration _mcqLifespan = Duration(days: 7);

  static Future<File> lectureQuestionsFile(String slideId) async {
    final dir = await PdfStorageService.getPdfCacheDirectory();
    return File('${dir.path}/$slideId.mcq.json');
  }

  /// Questions of a bank the phone already keeps (the student opened that
  /// bank, or its linked part: AppProvider caches it and keeps it up to
  /// date), or null.
  static List<Map<String, dynamic>>? _keptBank(
      String subjectName, Map<String, List<Map<String, dynamic>>?> memo) {
    return memo.putIfAbsent(subjectName.trim().toLowerCase(), () {
      try {
        final cache = CacheService();
        dynamic data;
        // The whole bank, else the linked part (it holds every course link
        // of this student, so this lecture's part too).
        for (final key in [
          cache.getQuestionsKey(subjectName),
          cache.getLinkQuestionsKey(subjectName),
        ]) {
          data = cache.getCache(key) ?? cache.getCacheAllowExpired(key);
          if (data is List && data.isNotEmpty) break;
        }
        if (data is! List || data.isEmpty) return null;
        final rows = [
          for (final r in data)
            if (r is Map && r['is_deleted'] != true)
              Map<String, dynamic>.from(r)
        ]..sort((a, b) =>
            ((a['id'] as num?) ?? 0).compareTo((b['id'] as num?) ?? 0));
        return rows;
      } catch (_) {
        return null;
      }
    });
  }

  static String _norm(Object? v) => (v ?? '').toString().trim().toLowerCase();

  /// Questions of a lecture's bank links, in link order. Taken from a bank
  /// kept on the phone when there is one, otherwise from the server (RLS
  /// returns only what the user may read: the linked part for a course
  /// subscriber). A linked subject, title or subtitle gives only the
  /// questions of the course's [universities] (empty = all of them); a
  /// question picked by hand always shows. No stage filter: the link decides.
  Future<List<Map<String, dynamic>>> fetchLinkedQuestions(
      List<CourseItemLink> links,
      {List<String> universities = const []}) async {
    String exact(String v) => v
        .trim()
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    final kept = <String, List<Map<String, dynamic>>?>{};
    final seen = <int>{};
    final out = <Map<String, dynamic>>[];
    // Single questions: from a kept bank, the rest fetched together.
    final byId = <int, Map<String, dynamic>>{};
    final missing = <int>[];
    for (final l in links) {
      if (!l.isQuestion || l.questionId == null) continue;
      Map<String, dynamic>? hit;
      for (final r in _keptBank(l.subjectName, kept) ?? const []) {
        if ((r['id'] as num?)?.toInt() == l.questionId) {
          hit = r;
          break;
        }
      }
      if (hit != null) {
        byId[l.questionId!] = hit;
      } else {
        missing.add(l.questionId!);
      }
    }
    for (var i = 0; i < missing.length; i += 100) {
      final rows = await _db
          .from('questions')
          .select('*')
          .inFilter(
              'id', missing.sublist(i, (i + 100).clamp(0, missing.length)))
          .eq('is_deleted', false);
      for (final r in rows as List) {
        final m = Map<String, dynamic>.from(r as Map);
        final id = (m['id'] as num?)?.toInt();
        if (id != null) byId[id] = m;
      }
    }
    void add(Map<String, dynamic> r) {
      final id = (r['id'] as num?)?.toInt();
      if (id != null && seen.add(id)) out.add(r);
    }

    void addOfBank(Map<String, dynamic> r) {
      if (fitsUniversities(r['university']?.toString(), universities)) add(r);
    }

    for (final link in links) {
      if (link.isQuestion) {
        final r = byId[link.questionId];
        if (r != null) add(r);
        continue;
      }
      final byTitle =
          link.linkType != 'subject' && (link.title ?? '').isNotEmpty;
      final bySub =
          link.linkType == 'subtitle' && (link.subTitle ?? '').isNotEmpty;
      final bank = _keptBank(link.subjectName, kept);
      if (bank != null) {
        final title = _norm(link.title);
        final sub = _norm(link.subTitle);
        for (final r in bank) {
          if (byTitle && _norm(r['title']) != title) continue;
          if (bySub && _norm(r['sub_title']) != sub) continue;
          addOfBank(r);
        }
        continue;
      }
      const pageSize = 1000;
      var from = 0;
      while (true) {
        var q = _db
            .from('questions')
            .select('*')
            .ilike('subject', exact(link.subjectName))
            .eq('is_deleted', false);
        if (byTitle) q = q.ilike('title', exact(link.title!));
        if (bySub) q = q.ilike('sub_title', exact(link.subTitle!));
        final rows = await q.order('id').range(from, from + pageSize - 1);
        final list = (rows as List)
            .map((r) => Map<String, dynamic>.from(r as Map))
            .toList();
        list.forEach(addOfBank);
        if (list.length < pageSize) break;
        from += pageSize;
      }
    }
    return out;
  }

  // ── Bank links ──────────────────────────────────────────────────────────

  /// Bank subjects of the course's stages. subjects.stage may list several
  /// stages; a subject found for two stages is listed once. Only subjects
  /// with questions of the course's universities, and total_questions counts
  /// just those.
  Future<List<Map<String, dynamic>>> fetchCourseSubjects(Course course) async {
    final byId = <int, Map<String, dynamic>>{};
    for (final stage in course.stages) {
      final rows = await _db
          .from('subjects')
          .select(
              'id, name, stage, university, total_questions, stage_question_counts')
          .ilike('stage', '%$stage%')
          .order('name');
      for (final r in rows as List) {
        final m = Map<String, dynamic>.from(r as Map);
        if (course.universities.isNotEmpty) {
          final count = subjectCountFor(m, course.universities);
          if (count == 0) continue;
          m['total_questions'] = count;
        }
        byId[(m['id'] as num).toInt()] = m;
      }
    }
    return byId.values.toList()
      ..sort((a, b) => a['name'].toString().compareTo(b['name'].toString()));
  }

  /// Questions of a bank subject that are for [universities], from
  /// subjects.stage_question_counts ("<university>|<stage>": count, kept by
  /// the database). A subject without those counts gives its whole total.
  static int subjectCountFor(
      Map<String, dynamic> subject, List<String> universities) {
    if (!fitsUniversities(subject['university']?.toString(), universities)) {
      return 0;
    }
    final counts = subject['stage_question_counts'];
    if (counts is! Map || counts.isEmpty) {
      return (subject['total_questions'] as num?)?.toInt() ?? 0;
    }
    var n = 0;
    counts.forEach((key, count) {
      if (count is num &&
          fitsUniversities(key.toString().split('|').first, universities)) {
        n += count.toInt();
      }
    });
    return n;
  }

  /// False when the database does not have course_bank_titles /
  /// course_bank_questions yet (SQL of 2026-12-20 not run): the lecturer
  /// then sees the questions of every university while linking.
  bool bankByUniversity = true;

  /// Runs the per-course function; null if the database does not know it.
  Future<List?> _courseBank(String function, Map<String, dynamic> params) async {
    try {
      final rows = await _db.rpc(function, params: params) as List;
      bankByUniversity = true;
      return rows;
    } on PostgrestException catch (e) {
      if (e.code != 'PGRST202' && e.code != '42883') rethrow;
      bankByUniversity = false;
      return null;
    }
  }

  /// Titles and subtitles of a bank subject that hold questions of the
  /// course's universities, with the count of those questions.
  Future<List<BankTitleRow>> fetchTitles(Course course, int subjectId) async {
    final rows = await _courseBank('course_bank_titles', {
          'p_course_id': course.id,
          'p_subject_id': subjectId,
        }) ??
        await _db
        .from('titles')
        .select(
            'id, name, sub_title, total_questions, title_order, subtitle_order')
        .eq('subject_id', subjectId)
        .order('title_order')
        .order('subtitle_order');
    return rows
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
    int? questionId,
    String? label,
    int orderIndex = 0,
  }) async {
    await _db.from('course_item_links').insert({
      'item_id': itemId,
      'link_type': linkType,
      'subject_id': subjectId,
      'title': title,
      'sub_title': subTitle,
      'title_row_id': titleRowId,
      if (questionId != null) 'question_id': questionId,
      if (label != null) 'label': label,
      'order_index': orderIndex,
    });
  }

  /// Questions of one bank title (or one of its subtitles) for the
  /// lecturer to pick from: id, the start of the text, subtitle, source.
  /// Only those of the course's universities.
  Future<List<BankQuestionPick>> fetchBankQuestionList({
    required String courseId,
    required int subjectId,
    required String title,
    String? subTitle,
  }) async {
    final params = {
      'p_subject_id': subjectId,
      'p_title': title,
      'p_sub_title': subTitle,
    };
    final rows = await _courseBank(
            'course_bank_questions', {'p_course_id': courseId, ...params}) ??
        await _db.rpc('course_bank_question_list', params: params) as List;
    return [
      for (final r in rows)
        BankQuestionPick(
          id: ((r as Map)['question_id'] as num).toInt(),
          preview: r['preview']?.toString() ?? '',
          subTitle: r['sub_title']?.toString(),
          source: r['ref']?.toString(),
        ),
    ];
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
  if (e is AuthException) return e.message;
  if (e is SocketException) return 'لا يوجد اتصال بالإنترنت';
  return 'حدث خطأ: $e';
}
