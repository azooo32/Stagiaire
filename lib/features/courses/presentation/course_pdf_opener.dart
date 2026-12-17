import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

export '../data/course_downloads.dart' show CourseDownload, CourseDownloads;

import '../../slide_workspace/domain/entities/slide_workspace_models.dart';
import '../../slide_workspace/presentation/screens/pdf_workspace_screen.dart';
import '../data/course_downloads.dart';
import '../data/course_file_cache.dart';
import '../data/course_storage.dart';
import '../domain/course_models.dart';

/// Opens a course PDF in the existing PDF player.
///
/// The PDF is downloaded ONCE into the app's private cache
/// (`cached_pdfs/<slide_id>.pdf`) and opened from there afterwards, offline
/// too. The signed URL (5 minutes) is only used to start the download.
/// A `.path` file next to the PDF remembers which storage path it came from:
/// when the lecturer replaces the file the path changes and the app
/// downloads the new one. (Comparing the signed URL instead would re-download
/// on every open, because a signed URL is different every time.)
class CoursePdfOpener {
  CoursePdfOpener._();

  static final Map<String, HttpClient> _clients = {};

  static Future<File> _localFile(CourseItem item) =>
      CourseDownloads.localFile(item.slideId);

  /// The lecture is on the phone, complete, and the lecturer's latest file.
  static Future<bool> isDownloaded(CourseItem item) async {
    if (item.pdfPath.isEmpty) return false;
    final local = await _localFile(item);
    final marker = File('${local.path}.path');
    return await local.exists() &&
        await marker.exists() &&
        (await marker.readAsString()).trim() == item.pdfPath &&
        await CourseDownloads.isPdfFile(local);
  }

  /// Downloads the lecture, reporting the bytes as they arrive. False on
  /// failure or when [cancel] was called.
  static Future<bool> download(
    CourseItem item, {
    void Function(CourseDownload progress)? onProgress,
  }) async {
    if (item.pdfPath.isEmpty || item.stationId.isEmpty) return false;
    final local = await _localFile(item);
    final marker = File('${local.path}.path');
    await CourseDownloads.clearStaleCopy(item.slideId);

    final tmp = File('${local.path}.tmp');
    final client = HttpClient();
    _clients[item.id] = client;
    try {
      final url = await CourseStorage.resolveReadUrl(item.pdfPath);
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close();
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      final total = res.contentLength > 0 ? res.contentLength : 0;
      onProgress?.call(CourseDownload(0, total));
      final sink = tmp.openWrite();
      var received = 0;
      var lastReport = 0;
      try {
        await for (final chunk in res) {
          sink.add(chunk);
          received += chunk.length;
          // About every 64 KB: smooth, without rebuilding on every packet.
          if (received - lastReport >= 64 * 1024) {
            lastReport = received;
            onProgress?.call(CourseDownload(received, total));
          }
        }
      } finally {
        await sink.close();
      }
      onProgress?.call(CourseDownload(received, total));
      if (!await CourseDownloads.isPdfFile(tmp)) {
        throw const FormatException('not a PDF');
      }
      if (await local.exists()) await local.delete();
      await tmp.rename(local.path);
      await marker.writeAsString(item.pdfPath);
      return true;
    } catch (e) {
      debugPrint('[CoursePdfOpener] download failed: $e');
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return false;
    } finally {
      _clients.remove(item.id);
      client.close(force: true);
    }
  }

  /// Stops a running download of [item] (its [download] returns false).
  static void cancel(CourseItem item) =>
      _clients.remove(item.id)?.close(force: true);

  static bool isDownloading(CourseItem item) => _clients.containsKey(item.id);

  /// Opens a lecture that is already on the phone.
  static Future<void> openDownloaded(
    BuildContext context, {
    required CourseItem item,
    bool canManageLectures = false,
    Widget Function(
            BuildContext context, double pageWidth, double viewportHeight)?
        trailingBuilder,
  }) async {
    final local = await _localFile(item);
    await CourseFileCache.register(item.slideId, item.courseId,
        freePreview: item.isFreePreview);
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PdfWorkspaceScreen(
        stationName: item.title,
        stationDbId: item.stationId,
        pdfSlide: WorkspaceSlide(
          id: item.slideId,
          index: item.orderIndex,
          title: item.title,
          subtitle: '',
          imageAsset: '',
          pdfUrl: item.pdfPath,
          questions: const [],
        ),
        localPdfPath: local.path,
        canManageLectures: canManageLectures,
        trailingBuilder: trailingBuilder,
      ),
    ));
  }

  /// Downloads if needed (in a small window with the circle and the MB),
  /// then opens. Used by the lecturer's editor; the student's course page
  /// downloads inside the lecture row instead.
  static Future<void> open(
    BuildContext context, {
    required CourseItem item,
    bool canManageLectures = false,
    Widget Function(
            BuildContext context, double pageWidth, double viewportHeight)?
        trailingBuilder,
  }) async {
    if (item.pdfPath.isEmpty || item.stationId.isEmpty) {
      _snack(context, 'ملف المحاضرة غير متوفر');
      return;
    }
    if (!await isDownloaded(item)) {
      if (!context.mounted) return;
      final ok = await _downloadWithDialog(context, item);
      if (!ok) {
        if (context.mounted) {
          _snack(context, 'تعذّر تنزيل الملف. تحقق من الاتصال وحاول مرة أخرى.');
        }
        return;
      }
    }
    if (!context.mounted) return;
    await openDownloaded(context,
        item: item,
        canManageLectures: canManageLectures,
        trailingBuilder: trailingBuilder);
  }

  static Future<bool> _downloadWithDialog(
      BuildContext context, CourseItem item) async {
    final progress = ValueNotifier<CourseDownload>(const CourseDownload(0, 0));
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: ValueListenableBuilder<CourseDownload>(
            valueListenable: progress,
            builder: (_, p, __) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CourseDownloadCircle(progress: p, size: 48),
                const SizedBox(height: 14),
                const Text(
                  'جاري تنزيل المحاضرة',
                  style: TextStyle(
                      fontFamily: 'Cairo', fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  p.label,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(fontFamily: 'Cairo', fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      ),
    ));
    final ok = await download(item, onProgress: (p) => progress.value = p);
    // `progress` is not disposed: the closing dialog may still listen to it.
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    return ok;
  }

  static void _snack(BuildContext context, String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text, style: const TextStyle(fontFamily: 'Cairo')),
    ));
  }
}

/// The download circle: fills with the bytes received, spins while the size
/// is still unknown. A small square in the middle means "tap to stop".
class CourseDownloadCircle extends StatelessWidget {
  final CourseDownload progress;
  final double size;
  final Color? color;
  final bool showStop;
  const CourseDownloadCircle({
    super.key,
    required this.progress,
    this.size = 36,
    this.color,
    this.showStop = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = color ?? const Color(0xFF6B4EFF);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(alignment: Alignment.center, children: [
        SizedBox(
          width: size,
          height: size,
          child: TweenAnimationBuilder<double>(
            // Moves smoothly between two reports instead of jumping.
            tween: Tween(end: progress.fraction ?? 0),
            duration: const Duration(milliseconds: 250),
            builder: (_, v, __) => CircularProgressIndicator(
              value: progress.fraction == null ? null : v,
              strokeWidth: size * 0.09,
              strokeCap: StrokeCap.round,
              backgroundColor: c.withValues(alpha: 0.18),
              valueColor: AlwaysStoppedAnimation<Color>(c),
            ),
          ),
        ),
        if (showStop)
          Container(
            width: size * 0.28,
            height: size * 0.28,
            decoration: BoxDecoration(
              color: c,
              borderRadius: BorderRadius.circular(size * 0.06),
            ),
          ),
      ]),
    );
  }
}
