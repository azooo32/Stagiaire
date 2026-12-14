import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/services/pdf_storage_service.dart';
import '../../slide_workspace/domain/entities/slide_workspace_models.dart';
import '../../slide_workspace/presentation/screens/pdf_workspace_screen.dart';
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

  static Future<void> open(
    BuildContext context, {
    required CourseItem item,
    bool canManageLectures = false,
    List<PdfPracticeLink> practiceLinks = const [],
    void Function(PdfPracticeLink link)? onPracticeLink,
  }) async {
    if (item.pdfPath.isEmpty || item.stationId.isEmpty) {
      _snack(context, 'ملف المحاضرة غير متوفر');
      return;
    }

    final dir = await PdfStorageService.getPdfCacheDirectory();
    final local = File('${dir.path}/${item.slideId}.pdf');
    final marker = File('${local.path}.path');

    final fresh = await local.exists() &&
        await marker.exists() &&
        (await marker.readAsString()).trim() == item.pdfPath &&
        await _looksLikePdf(local);

    if (!fresh) {
      await _clearStaleCopy(item.slideId, local, marker);
      if (!context.mounted) return;
      final ok = await _downloadWithDialog(context, item, local);
      if (!ok) {
        if (context.mounted) {
          _snack(context, 'تعذّر تنزيل الملف. تحقق من الاتصال وحاول مرة أخرى.');
        }
        return;
      }
      await marker.writeAsString(item.pdfPath);
    }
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
        practiceLinks: practiceLinks,
        onPracticeLink: onPracticeLink,
      ),
    ));
  }

  static Future<bool> _looksLikePdf(File f) async {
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
  static Future<void> _clearStaleCopy(
      String slideId, File local, File marker) async {
    for (final f in [local, marker, File('${local.path}.tmp')]) {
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

  static Future<bool> _downloadWithDialog(
      BuildContext context, CourseItem item, File target) async {
    final progress = ValueNotifier<double?>(null);
    final completer = Completer<bool>();

    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: ValueListenableBuilder<double?>(
            valueListenable: progress,
            builder: (_, value, __) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'جاري تنزيل المحاضرة',
                  style: TextStyle(
                      fontFamily: 'Cairo', fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 14),
                LinearProgressIndicator(value: value),
                const SizedBox(height: 8),
                Text(
                  value == null ? '' : '${(value * 100).round()}%',
                  style: const TextStyle(fontFamily: 'Cairo', fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      ),
    ));

    final tmp = File('${target.path}.tmp');
    final client = HttpClient();
    try {
      final url = await CourseStorage.resolveReadUrl(item.pdfPath);
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close();
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
      final total = res.contentLength;
      final sink = tmp.openWrite();
      var received = 0;
      await for (final chunk in res) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) progress.value = received / total;
      }
      await sink.close();
      if (!await _looksLikePdf(tmp)) throw const FormatException('not a PDF');
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      completer.complete(true);
    } catch (e) {
      debugPrint('[CoursePdfOpener] download failed: $e');
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      completer.complete(false);
    } finally {
      client.close(force: true);
      // `progress` is not disposed: the closing dialog may still listen to it.
      if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    }
    return completer.future;
  }

  static void _snack(BuildContext context, String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text, style: const TextStyle(fontFamily: 'Cairo')),
    ));
  }
}
