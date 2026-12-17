import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/services/pdf_storage_service.dart';
import '../domain/course_models.dart';
import 'course_file_cache.dart';
import 'course_storage.dart';

/// Bytes of one download, for "3.2 / 8.5 MB" and the progress circle.
class CourseDownload {
  final int received;

  /// 0 when the server did not say how big the file is.
  final int total;
  const CourseDownload(this.received, this.total);

  /// 0..1, or null while the size is unknown or nothing came yet (the
  /// circle then spins without a value).
  double? get fraction => total > 0 && received > 0
      ? (received / total).clamp(0, 1).toDouble()
      : null;

  static String _mb(int bytes) {
    final mb = bytes / (1024 * 1024);
    return mb < 10 ? mb.toStringAsFixed(1) : mb.toStringAsFixed(0);
  }

  /// "3.2 / 8.5 MB", or "3.2 MB" while the size is unknown.
  String get label =>
      total > 0 ? '${_mb(received)} / ${_mb(total)} MB' : '${_mb(received)} MB';
}

/// Course lecture downloads that go on when the student leaves the course
/// page, puts the app in the background or closes it (Android WorkManager /
/// iOS background URLSession, through background_downloader), with a
/// progress notification.
///
/// The file is written as `cached_pdfs/<slide_id>.pdf.part`; when it is
/// complete (now, or the next time the app runs) it is checked, renamed to
/// `<slide_id>.pdf` and its `.path` marker written, exactly like a download
/// made in the app.
class CourseDownloads extends ChangeNotifier {
  CourseDownloads._();
  static final CourseDownloads instance = CourseDownloads._();

  static const String group = 'course_pdfs';
  static const String _askedKey = 'course_dl_notifications_asked';

  final Map<String, CourseDownload> _running = {}; // item id -> bytes
  final _completed = StreamController<String>.broadcast();
  final _failed = StreamController<String>.broadcast();
  final Set<String> _stopped = {};
  Future<void>? _ready;

  /// Lecture (item id) downloads in progress.
  Map<String, CourseDownload> get running => Map.unmodifiable(_running);
  bool isRunning(String itemId) => _running.containsKey(itemId);

  /// Item ids whose file is ready on the phone.
  Stream<String> get completed => _completed.stream;

  /// Item ids whose download failed (not when the student stopped it).
  Stream<String> get failed => _failed.stream;

  /// Registers the callbacks, then lets the plugin deliver what happened
  /// while the app was closed. Safe to call many times.
  Future<void> init() => _ready ??= _init();

  Future<void> _init() async {
    final d = FileDownloader();
    d.registerCallbacks(
      group: group,
      taskStatusCallback: _onStatus,
      taskProgressCallback: _onProgress,
    );
    d.configureNotificationForGroup(
      group,
      running: const TaskNotification('جاري تنزيل المحاضرة', '{displayName}'),
      complete: const TaskNotification('اكتمل تنزيل المحاضرة', '{displayName}'),
      error: const TaskNotification('تعذّر تنزيل المحاضرة', '{displayName}'),
      progressBar: true,
    );
    try {
      await d.start(autoCleanDatabase: true);
      // Downloads still running from before (the app was reopened).
      for (final t in await d.allTasks(group: group)) {
        _running.putIfAbsent(t.taskId, () => const CourseDownload(0, 0));
      }
      // Finished while the app was closed but not renamed yet.
      for (final r in await d.database.allRecords(group: group)) {
        if (r.status == TaskStatus.complete) await _finish(r.task);
      }
    } catch (e) {
      debugPrint('[CourseDownloads] start failed: $e');
    }
    notifyListeners();
  }

  /// Starts (or keeps) the download of [item]. False if it could not start.
  Future<bool> start(CourseItem item) async {
    await init();
    if (_running.containsKey(item.id)) return true;
    if (item.pdfPath.isEmpty || item.stationId.isEmpty) return false;
    _running[item.id] = const CourseDownload(0, 0);
    _stopped.remove(item.id);
    notifyListeners();
    try {
      unawaited(_askNotificationsOnce());
      await clearStaleCopy(item.slideId);
      // A signed link of 5 minutes: the request starts at once, and the
      // file then keeps coming after the link expires.
      final url = await CourseStorage.resolveReadUrl(item.pdfPath);
      final ok = await FileDownloader().enqueue(DownloadTask(
        taskId: item.id,
        url: url,
        filename: '${item.slideId}.pdf.part',
        directory: PdfStorageService.cachedPdfsFolder,
        baseDirectory: BaseDirectory.applicationSupport,
        group: group,
        updates: Updates.statusAndProgress,
        retries: 1,
        allowPause: true,
        displayName: item.title,
        metaData: jsonEncode({
          'pdfPath': item.pdfPath,
          'slideId': item.slideId,
          'courseId': item.courseId,
          'free': item.isFreePreview,
        }),
      ));
      if (!ok) throw StateError('not enqueued');
      return true;
    } catch (e) {
      debugPrint('[CourseDownloads] could not start ${item.id}: $e');
      _running.remove(item.id);
      notifyListeners();
      return false;
    }
  }

  /// Sign-out: every course download stops.
  Future<void> stopAll() async {
    _stopped.addAll(_running.keys);
    _running.clear();
    notifyListeners();
    try {
      await FileDownloader().cancelAll(group: group);
    } catch (_) {}
  }

  /// Stops a download; its part file is removed.
  Future<void> stop(CourseItem item) async {
    _stopped.add(item.id);
    _running.remove(item.id);
    notifyListeners();
    try {
      await FileDownloader().cancelTaskWithId(item.id);
    } catch (_) {}
  }

  void _onProgress(TaskProgressUpdate u) {
    if (_stopped.contains(u.task.taskId)) return;
    if (u.progress < 0) return; // final states come as status updates
    final total = u.expectedFileSize > 0 ? u.expectedFileSize : 0;
    _running[u.task.taskId] =
        CourseDownload((u.progress * total).round(), total);
    notifyListeners();
  }

  Future<void> _onStatus(TaskStatusUpdate u) async {
    final id = u.task.taskId;
    switch (u.status) {
      case TaskStatus.complete:
        final ok = await _finish(u.task);
        _running.remove(id);
        notifyListeners();
        (ok ? _completed : _failed).add(id);
      case TaskStatus.failed:
      case TaskStatus.notFound:
        _running.remove(id);
        notifyListeners();
        await _removePart(u.task);
        _failed.add(id);
      case TaskStatus.canceled:
        _running.remove(id);
        notifyListeners();
        await _removePart(u.task);
        if (!_stopped.remove(id)) _failed.add(id);
      default:
        // enqueued, running, waitingToRetry, paused: still on its way.
        _running.putIfAbsent(id, () => const CourseDownload(0, 0));
        notifyListeners();
    }
  }

  /// The part file becomes `<slide_id>.pdf` with its `.path` marker, if it
  /// is a real PDF.
  Future<bool> _finish(Task task) async {
    try {
      final meta = jsonDecode(task.metaData) as Map<String, dynamic>;
      final part = File(await task.filePath());
      final target = await localFile(meta['slideId'] as String);
      if (!await part.exists()) return await target.exists();
      if (!await isPdfFile(part)) {
        await part.delete();
        return false;
      }
      if (await target.exists()) await target.delete();
      await part.rename(target.path);
      await File('${target.path}.path')
          .writeAsString(meta['pdfPath'] as String);
      // Known to the course file list, so sign-out or lost access removes
      // it even if it was never opened.
      final courseId = meta['courseId'] as String?;
      if (courseId != null) {
        await CourseFileCache.register(meta['slideId'] as String, courseId,
            freePreview: meta['free'] == true);
      }
      return true;
    } catch (e) {
      debugPrint('[CourseDownloads] finishing ${task.taskId} failed: $e');
      return false;
    }
  }

  Future<void> _removePart(Task task) async {
    try {
      final part = File(await task.filePath());
      if (await part.exists()) await part.delete();
    } catch (_) {}
  }

  /// Asks once for the notification permission (Android 13+, iOS), so the
  /// download shows its progress outside the app.
  Future<void> _askNotificationsOnce() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_askedKey) == true) return;
      await prefs.setBool(_askedKey, true);
      final p = FileDownloader().permissions;
      if (await p.status(PermissionType.notifications) !=
          PermissionStatus.granted) {
        await p.request(PermissionType.notifications);
      }
    } catch (_) {}
  }

  // ── Files ───────────────────────────────────────────────────────────────

  static Future<File> localFile(String slideId) async {
    final dir = await PdfStorageService.getPdfCacheDirectory();
    return File('${dir.path}/$slideId.pdf');
  }

  static Future<bool> isPdfFile(File f) async {
    try {
      if (await f.length() < 1024) return false;
      final raf = await f.open();
      final head = await raf.read(5);
      await raf.close();
      return String.fromCharCodes(head).startsWith('%PDF');
    } catch (_) {
      return false;
    }
  }

  /// Old file and its rendered pages go; the student's notes
  /// (saved_annotations.json) and lecture audio files stay.
  static Future<void> clearStaleCopy(String slideId) async {
    final local = await localFile(slideId);
    for (final f in [
      local,
      File('${local.path}.path'),
      File('${local.path}.tmp'),
      File('${local.path}.part'),
    ]) {
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    try {
      await PdfStorageService.clearPdfSounds(slideId);
      final tmp = await getTemporaryDirectory();
      final pages = Directory('${tmp.path}/pdf_pages_cache/$slideId');
      if (await pages.exists()) {
        for (final f in pages.listSync()) {
          if (f is! File) continue;
          final name = f.uri.pathSegments.last;
          if (name == 'saved_annotations.json' || name.startsWith('lecture_')) {
            continue;
          }
          try {
            f.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
}
