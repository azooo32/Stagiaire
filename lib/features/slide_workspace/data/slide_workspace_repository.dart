import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../../core/services/cache_service.dart';
import '../../../core/services/supabase_service.dart';
import '../domain/entities/slide_workspace_models.dart';
import '../domain/utils/stroke_compressor.dart';
import '../../courses/data/course_storage.dart';

abstract class SlideWorkspaceRepository {
  Future<List<WorkspaceSlide>> getSlides(String? stationId);
  List<WorkspaceSlide> getCachedSlidesSync(String? stationId);
  Future<List<WorkspaceSlide>> getCachedSlides(String? stationId);
  Future<List<WorkspaceSlide>> refreshSlides(String? stationId);
  Future<WorkspaceSlide> createSlide({
    required String stationId,
    required String title,
    required String subtitle,
    required List<WorkspaceQuestion> questions,
    int? insertAfterSlideIndex,
    String? imagePath,
    Uint8List? imageBytes,
    String? imageFileName,
    String? imageContentType,
    String? audioPath,
  });
  Future<WorkspaceSlide> updateSlide({
    required String slideId,
    required String title,
    required String subtitle,
    required List<WorkspaceQuestion> questions,
    String? imagePath,
    Uint8List? imageBytes,
    String? imageFileName,
    String? imageContentType,
    String? audioPath,
    String? subtitleChanged,
    String? stationId,
  });
  Future<void> deleteAudioFromSlide(String slideId, String? audioUrl);
  Future<void> updateSlideSubtitleInfo({
    required String slideId,
    required int subtitleIndex,
    required int subtitleSlideIndex,
    String? subtitle,
  });
  Future<WorkspaceSlide> duplicateSlide(WorkspaceSlide slide);
  Future<WorkspaceSlide> createBlankSlide({
    required String stationId,
    int? insertAfterSlideIndex,
    String? subtitle,
  });
  Future<void> deleteSlide(String slideId);
  Future<void> updateSlideTitle(String slideId, String title);
  Future<WorkspaceSlide> setSlideHidden(String slideId, bool isHidden);
  Future<void> reorderSlides(String stationId, List<WorkspaceSlide> slides);
  Future<void> reorderSubtitles(String stationId, List<String> orderedSubtitles);
  Future<void> reorderStationItems(String stationId, List<Map<String, dynamic>> orderedItems);
  Future<void> saveSlideStrokes(String slideId, List<WorkspaceObject> strokes,
      {bool isExamMode = false});
  Future<void> saveLastOpenedSlide(String stationId, String slideId);
  Future<String?> uploadWorkspaceImage(Uint8List bytes, String fileName);
  Future<bool> deleteWorkspaceImage(String publicUrl);
  Future<Map<int, List<WorkspaceObject>>> getPdfAnnotations(String pdfId);
  Future<void> savePdfAnnotations(String pdfId, String stationId, int pageNumber, List<WorkspaceObject> strokes);
  Future<void> purgeLectureStrokesFromUserAnnotations(String pdfId, {Set<String>? strokeIds});
  Future<void> savePdfLastOpenedPage(String pdfId, String stationId, int pageNumber);
  Future<void> clearStationCache(String stationId);
  Future<List<PdfLectureRecording>> getPdfLectureRecordings(String pdfId);
  Future<PdfLectureRecording> savePdfLectureRecording({
    required String pdfId,
    required String stationId,
    required File audioFile,
    required int durationMs,
    required int pageNumber,
    required double positionX,
    required double positionY,
    required Map<int, List<SlideStroke>> strokesData,
    required List<PdfPointerEvent> pointerEvents,
  });
  Future<void> deletePdfLectureRecording(String recordingId, String audioUrl);
  Future<void> updatePdfLectureRecordingPosition(String recordingId, double positionX, double positionY);
}


class SupabaseSlideWorkspaceRepository implements SlideWorkspaceRepository {
  SupabaseSlideWorkspaceRepository({SupabaseService? supabase})
      : _supabase = supabase ?? SupabaseService();

  final SupabaseService _supabase;
  final CacheService _cache = CacheService();

  static final Map<String, List<WorkspaceSlide>> _memorySlidesCache = {};
  static final Map<String, Future<dynamic>> _stationQueues = {};

  static Future<T> _runStationExclusive<T>(
      String stationId, Future<T> Function() action) {
    final key = stationId.trim();
    if (key.isEmpty) return action();
    final prev = _stationQueues[key] ?? Future.value();
    final next = prev.then((_) => action(), onError: (e, st) => action());
    _stationQueues[key] = next.then((_) {}, onError: (_) {});
    return next;
  }

  // Serializes network writes that target the same row (one slide's notes, or
  // one PDF's annotations). Without it the background sync could land after a
  // newer save coming from an open file and leave the server on the old copy.
  static final Map<String, Future<void>> _rowWriteChains = {};

  static Future<T> _runRowExclusive<T>(
      String rowKey, Future<T> Function() action) {
    final prev = _rowWriteChains[rowKey] ?? Future<void>.value();
    final next = prev.then((_) => action());
    final tail = next.then<void>((_) {}, onError: (_) {});
    _rowWriteChains[rowKey] = tail;
    tail.whenComplete(() {
      if (identical(_rowWriteChains[rowKey], tail)) {
        _rowWriteChains.remove(rowKey);
      }
    });
    return next;
  }

  // A write waiting in a row chain must never wait forever on a dead
  // connection: after this delay it fails and goes to the pending queue.
  static const Duration _rowWriteTimeout = Duration(seconds: 30);
  static const Duration _pdfRowWriteTimeout = Duration(seconds: 60);

  // The server refused the row for good: an id that is not a uuid (22P02), or
  // the slide / PDF / station it points to was deleted (23503). Retrying such
  // a write can never succeed, so it must not stay in a pending queue.
  static bool _isPermanentWriteError(Object error) =>
      error is PostgrestException &&
      (error.code == '22P02' || error.code == '23503');

  @override
  Future<List<WorkspaceSlide>> getSlides(String? stationId) async {
    final cached = await getCachedSlides(stationId);
    if (cached.isNotEmpty) {
      try {
        return await refreshSlides(stationId).timeout(const Duration(seconds: 4));
      } catch (_) {
        return cached;
      }
    }

    try {
      return await refreshSlides(stationId).timeout(const Duration(seconds: 6));
    } catch (_) {
      return cached;
    }
  }

  @override
  List<WorkspaceSlide> getCachedSlidesSync(String? stationId) {
    if (stationId == null || stationId.trim().isEmpty) return const [];
    if (_memorySlidesCache.containsKey(stationId)) {
      return _memorySlidesCache[stationId]!;
    }
    dynamic cached;
    try {
      cached = _cache.getCacheAllowExpired(_slidesCacheKey(stationId));
    } catch (_) {
      // CacheService may still be initializing during a cold app start.
      return const [];
    }
    if (cached is! Map) return const [];
    final items = cached['slides'];
    if (items is! List) return const [];
    final slides = items
        .whereType<Map>()
        .map((item) => _slideFromCache(Map<String, dynamic>.from(item)))
        .toList()
      ..sort((a, b) {
          final cmpSubtitle = a.subtitleIndex.compareTo(b.subtitleIndex);
          if (cmpSubtitle != 0) return cmpSubtitle;
          final cmpSubtitleSlide =
              a.subtitleSlideIndex.compareTo(b.subtitleSlideIndex);
          if (cmpSubtitleSlide != 0) return cmpSubtitleSlide;
          return a.index.compareTo(b.index);
        });
    _memorySlidesCache[stationId] = slides;
    return slides;
  }

  @override
  Future<List<WorkspaceSlide>> getCachedSlides(String? stationId) async {
    return getCachedSlidesSync(stationId);
  }

  @override
  Future<List<WorkspaceSlide>> refreshSlides(String? stationId) async {
    if (stationId == null || stationId.trim().isEmpty) return const [];
    await syncPendingSlideStrokes(stationId);

    final slideRows = await _supabase.client
        .from('slides')
        .select('*')
        .eq('station_id', stationId)
        .eq('is_active', true)
        .order('subtitle_index', ascending: true)
        .order('subtitle_slide_index', ascending: true)
        .order('slide_index', ascending: true);
    final slideRowList = List<Map<String, dynamic>>.from(slideRows);
    final hasCorruptedIndex = slideRowList.any(
      (row) => ((row['subtitle_index'] as num?)?.toInt() ?? 0) >= 1000000,
    );
    if (hasCorruptedIndex) {
      unawaited(_normalizeStationOrder(stationId));
    }

    final role = (await _supabase.getUserRole())?.trim().toLowerCase();
    final canManageSlides =
        role == 'owner' || role == 'admin' || role == 'manager';

    final slides = List<Map<String, dynamic>>.from(slideRows)
        .where((row) => canManageSlides || row['is_hidden'] != true)
        .map(_slideFromRow)
        .toList();
    if (slides.isEmpty) {
      await _cacheSlides(stationId, const []);
      return const [];
    }

    final user = _supabase.currentUser;
    if (user == null) {
      await _cacheSlides(stationId, slides);
      return slides;
    }

    final workspaceRows = await _supabase.client
        .from('user_slide_workspaces')
        .select('slide_id, notes_layer, exam_layer')
        .eq('user_id', user.id)
        .eq('station_id', stationId);
    final drawingBySlide = <String, List<WorkspaceObject>>{};
    final examDrawingBySlide = <String, List<WorkspaceObject>>{};
    for (final row in List<Map<String, dynamic>>.from(workspaceRows)) {
      final slideId = row['slide_id'].toString();
      final rawNotes = row['notes_layer'];
      final rawExam = row['exam_layer'];

      drawingBySlide[slideId] = _objectsFromJson(rawNotes);
      examDrawingBySlide[slideId] = _objectsFromJson(rawExam);

      // Lazy Migration: إذا وجدنا strokes قديمة (v1) نضغطها في الخلفية
      if (StrokeCompressor.layerNeedsMigration(rawNotes)) {
        _migrateLayerInBackground(slideId, drawingBySlide[slideId]!, isExamMode: false);
      }
      if (StrokeCompressor.layerNeedsMigration(rawExam)) {
        _migrateLayerInBackground(slideId, examDrawingBySlide[slideId]!, isExamMode: true);
      }
    }

    final pending = _pendingObjects(stationId, isExamMode: false);
    final pendingExam = _pendingObjects(stationId, isExamMode: true);
    final merged = [
      for (final slide in slides)
        slide.copyWith(
          strokes:
              pending[slide.id] ?? drawingBySlide[slide.id] ?? slide.strokes,
          examStrokes: pendingExam[slide.id] ??
              examDrawingBySlide[slide.id] ??
              slide.examStrokes,
        ),
    ]..sort((a, b) {
        final cmpSubtitle = a.subtitleIndex.compareTo(b.subtitleIndex);
        if (cmpSubtitle != 0) return cmpSubtitle;
        final cmpSubtitleSlide =
            a.subtitleSlideIndex.compareTo(b.subtitleSlideIndex);
        if (cmpSubtitleSlide != 0) return cmpSubtitleSlide;
        return a.index.compareTo(b.index);
      });
    await _cacheSlides(stationId, merged);
    return merged;
  }

  @override
  Future<WorkspaceSlide> createSlide({
    required String stationId,
    required String title,
    required String subtitle,
    required List<WorkspaceQuestion> questions,
    int? insertAfterSlideIndex,
    String? imagePath,
    Uint8List? imageBytes,
    String? imageFileName,
    String? imageContentType,
    String? audioPath,
  }) async {
    final hasSelectedImage =
        (imagePath != null && imagePath.trim().isNotEmpty) ||
            (imageBytes != null && imageBytes.isNotEmpty);
    final uploadedImageUrl = await _uploadSlideImage(
      imagePath: imagePath,
      imageBytes: imageBytes,
      imageFileName: imageFileName,
      imageContentType: imageContentType,
    );
    if (hasSelectedImage &&
        (uploadedImageUrl == null || uploadedImageUrl.isEmpty)) {
      throw Exception(_supabase.lastError ?? 'Image upload failed');
    }
    final uploadedAudioUrl = audioPath == null || audioPath.trim().isEmpty
        ? null
        : await _supabase.uploadFile(
            'question-audios',
            audioPath,
            folder: 'slides',
          );
    final qaItems = _qaItems(questions);

    return _runStationExclusive(stationId, () async {
      final existing = await _supabase.client
          .from('slides')
          .select(
              'id, slide_index, subtitle, subtitle_index, subtitle_slide_index')
          .eq('station_id', stationId)
          .eq('is_active', true)
          .order('subtitle_index', ascending: true)
          .order('subtitle_slide_index', ascending: true)
          .order('slide_index', ascending: true);
      final rows = List<Map<String, dynamic>>.from(existing);
      final usedIndexes = rows
          .map((row) => (row['slide_index'] as num?)?.toInt())
          .whereType<int>()
          .where((index) => index > 0)
          .toSet();
      var nextIndex = 1;
      var subtitleIndex = 1;
      var subtitleSlideIndex = 1;

      if (insertAfterSlideIndex != null) {
        final precedingRow = rows.firstWhere(
          (r) => (r['slide_index'] as num?)?.toInt() == insertAfterSlideIndex,
          orElse: () => <String, dynamic>{},
        );

        final insertionIndex =
            (insertAfterSlideIndex + 1).clamp(1, rows.length + 1);

        if (precedingRow.isNotEmpty) {
          final precSub = (precedingRow['subtitle'] ?? '').toString();
          final effectiveSubtitle =
              subtitle.trim().isNotEmpty ? subtitle : precSub;
          subtitle = effectiveSubtitle;
          final isSameSub = subtitle.trim().toLowerCase() == precSub.trim().toLowerCase();

          if (isSameSub) {
            subtitleIndex =
                (precedingRow['subtitle_index'] as num?)?.toInt() ?? 1;
            final precSubSlideIdx =
                (precedingRow['subtitle_slide_index'] as num?)?.toInt() ?? 1;
            subtitleSlideIndex = precSubSlideIdx + 1;

            // Shift subtitle_slide_index in descending order for following rows in the same subtitle
            final subRowsToShift = rows
                .where((r) {
                  final sIdx = (r['subtitle_index'] as num?)?.toInt();
                  final subSIdx = (r['subtitle_slide_index'] as num?)?.toInt();
                  return sIdx == subtitleIndex &&
                      subSIdx != null &&
                      subSIdx >= subtitleSlideIndex;
                })
                .toList()
              ..sort((a, b) => ((b['subtitle_slide_index'] as num?)?.toInt() ?? 0)
                  .compareTo((a['subtitle_slide_index'] as num?)?.toInt() ?? 0));

            for (final r in subRowsToShift) {
              final id = r['id']?.toString();
              final idx = (r['subtitle_slide_index'] as num?)?.toInt();
              if (id != null && idx != null) {
                await _supabase.client
                    .from('slides')
                    .update({'subtitle_slide_index': idx + 1}).eq('id', id);
              }
            }
          } else {
            final sameSubRows = rows.where((r) =>
                (r['subtitle'] ?? '').toString().trim().toLowerCase() ==
                subtitle.trim().toLowerCase());
            subtitleIndex = sameSubRows.isNotEmpty
                ? (sameSubRows.first['subtitle_index'] as num?)?.toInt() ?? 1
                : rows.map((r) => (r['subtitle_index'] as num?)?.toInt() ?? 0).fold<int>(0, (m, v) => v > m ? v : m) + 1;
            subtitleSlideIndex = sameSubRows
                .map((r) => (r['subtitle_slide_index'] as num?)?.toInt() ?? 0)
                .fold<int>(0, (m, v) => v > m ? v : m) + 1;
          }
        } else {
          final subtitleKey = subtitle.trim().toLowerCase();
          final sameSubtitle = rows.where((row) =>
              (row['subtitle'] ?? '').toString().trim().toLowerCase() == subtitleKey);
          subtitleIndex = sameSubtitle.isNotEmpty
              ? (sameSubtitle.first['subtitle_index'] as num?)?.toInt() ?? 1
              : rows.map((row) => (row['subtitle_index'] as num?)?.toInt() ?? 0).fold<int>(0, (m, v) => v > m ? v : m) + 1;
          subtitleSlideIndex = sameSubtitle
              .map((row) => (row['subtitle_slide_index'] as num?)?.toInt() ?? 0)
              .fold<int>(0, (m, v) => v > m ? v : m) + 1;
        }

        // Shift slide_index globally in descending order
        final rowsToShift = rows
            .where((row) {
              final index = (row['slide_index'] as num?)?.toInt();
              return index != null && index >= insertionIndex;
            })
            .toList()
          ..sort((a, b) => ((b['slide_index'] as num?)?.toInt() ?? 0)
              .compareTo((a['slide_index'] as num?)?.toInt() ?? 0));

        for (final row in rowsToShift) {
          final id = row['id']?.toString();
          final index = (row['slide_index'] as num?)?.toInt();
          if (id == null || index == null) continue;
          await _supabase.client
              .from('slides')
              .update({'slide_index': index + 1}).eq('id', id);
        }
        nextIndex = insertionIndex;
      } else {
        while (usedIndexes.contains(nextIndex)) {
          nextIndex++;
        }
        final subtitleKey = subtitle.trim().toLowerCase();
        final sameSubtitle = rows.where((row) =>
            (row['subtitle'] ?? '').toString().trim().toLowerCase() == subtitleKey);
        subtitleIndex = sameSubtitle.isNotEmpty
            ? (sameSubtitle.first['subtitle_index'] as num?)?.toInt() ?? 1
            : rows.map((row) => (row['subtitle_index'] as num?)?.toInt() ?? 0).fold<int>(0, (m, v) => v > m ? v : m) + 1;
        subtitleSlideIndex = sameSubtitle
            .map((row) => (row['subtitle_slide_index'] as num?)?.toInt() ?? 0)
            .fold<int>(0, (m, v) => v > m ? v : m) + 1;
      }

      final inserted = await _supabase.client
          .from('slides')
          .insert({
            'station_id': stationId,
            'slide_index': nextIndex,
            'subtitle_index': subtitleIndex,
            'subtitle_slide_index': subtitleSlideIndex,
            'title': title,
            'subtitle': subtitle,
            'image_url': uploadedImageUrl,
            'voice_url': uploadedAudioUrl,
            'questions': qaItems,
            'metadata': {
              if (uploadedAudioUrl != null) 'audio_url': uploadedAudioUrl,
              if (uploadedImageUrl != null) 'image_url': uploadedImageUrl,
            },
            'is_active': true,
            'is_hidden': false,
          })
          .select('*')
          .single();

      await _syncStationSlideCount(stationId);
      return _slideFromRow(Map<String, dynamic>.from(inserted));
    });
  }

  @override
  Future<WorkspaceSlide> updateSlide({
    required String slideId,
    required String title,
    required String subtitle,
    required List<WorkspaceQuestion> questions,
    String? imagePath,
    Uint8List? imageBytes,
    String? imageFileName,
    String? imageContentType,
    String? audioPath,
    String? subtitleChanged,
    String? stationId,
  }) async {
    final existing = await _supabase.client
        .from('slides')
        .select('station_id, subtitle, image_url, voice_url')
        .eq('id', slideId)
        .single();
    final stationId = (existing['station_id'] ?? '').toString();
    final previousSubtitle = (existing['subtitle'] ?? '').toString();
    final previousImageUrl = (existing['image_url'] as String?)?.trim() ?? '';
    final previousAudioUrl = (existing['voice_url'] as String?)?.trim() ?? '';
    final subtitleChanged =
        previousSubtitle.trim().toLowerCase() != subtitle.trim().toLowerCase();

    final hasSelectedImage =
        (imagePath != null && imagePath.trim().isNotEmpty) ||
            (imageBytes != null && imageBytes.isNotEmpty);
    final uploadedImageUrl = await _uploadSlideImage(
      imagePath: imagePath,
      imageBytes: imageBytes,
      imageFileName: imageFileName,
      imageContentType: imageContentType,
    );
    if (hasSelectedImage &&
        (uploadedImageUrl == null || uploadedImageUrl.isEmpty)) {
      throw Exception(_supabase.lastError ?? 'Image upload failed');
    }
    final uploadedAudioUrl = audioPath == null || audioPath.trim().isEmpty
        ? null
        : (audioPath == 'clear_audio'
            ? 'clear_audio'
            : await _supabase.uploadFile(
                'question-audios',
                audioPath,
                folder: 'slides',
              ));
    final qaItems = _qaItems(questions);

    // Fetch existing metadata to preserve other properties if any
    final existingSlide = await _supabase.client
        .from('slides')
        .select('metadata')
        .eq('id', slideId)
        .single();
    final previousMetadata =
        Map<String, dynamic>.from(existingSlide['metadata'] ?? {});

    if (uploadedImageUrl != null) {
      previousMetadata['image_url'] = uploadedImageUrl;
    }
    if (uploadedAudioUrl != null) {
      if (uploadedAudioUrl == 'clear_audio') {
        previousMetadata.remove('audio_url');
      } else {
        previousMetadata['audio_url'] = uploadedAudioUrl;
      }
    }

    final payload = <String, dynamic>{
      'title': title,
      'subtitle': subtitle,
      'questions': qaItems,
      if (uploadedImageUrl != null) 'image_url': uploadedImageUrl,
      if (uploadedAudioUrl != null)
        'voice_url':
            uploadedAudioUrl == 'clear_audio' ? null : uploadedAudioUrl,
      'metadata': previousMetadata,
    };

    if (subtitleChanged && stationId.isNotEmpty) {
      final rows = List<Map<String, dynamic>>.from(await _supabase.client
          .from('slides')
          .select('subtitle, subtitle_index, subtitle_slide_index')
          .eq('station_id', stationId)
          .eq('is_active', true)
          .neq('id', slideId)
          .order('subtitle_index', ascending: true)
          .order('subtitle_slide_index', ascending: true));
      final subtitleKey = subtitle.trim().toLowerCase();
      final matches = rows.where((row) =>
          (row['subtitle'] ?? '').toString().trim().toLowerCase() ==
          subtitleKey);
      payload['subtitle_index'] = matches.isNotEmpty
          ? (matches.first['subtitle_index'] as num?)?.toInt() ?? 1
          : rows.fold<int>(
                0,
                (maximum, row) =>
                    ((row['subtitle_index'] as num?)?.toInt() ?? 0) > maximum
                        ? ((row['subtitle_index'] as num?)?.toInt() ?? 0)
                        : maximum,
              ) +
              1;
      payload['subtitle_slide_index'] = matches.fold<int>(
            0,
            (maximum, row) =>
                ((row['subtitle_slide_index'] as num?)?.toInt() ?? 0) > maximum
                    ? ((row['subtitle_slide_index'] as num?)?.toInt() ?? 0)
                    : maximum,
          ) +
          1;
    }

    await _supabase.client.from('slides').update(payload).eq('id', slideId);

    // Clean up old image from storage if replaced
    if (uploadedImageUrl != null &&
        previousImageUrl.isNotEmpty &&
        previousImageUrl != uploadedImageUrl) {
      try {
        await _supabase.deleteStorageFile('question-images', previousImageUrl);
      } catch (e) {
        // Log the error but don't fail the update return
        print('Failed to delete old image file from storage: $e');
      }
    }
    // Clean up old audio from storage if replaced
    if (uploadedAudioUrl != null &&
        previousAudioUrl.isNotEmpty &&
        previousAudioUrl != uploadedAudioUrl) {
      try {
        await _supabase.deleteStorageFile('question-audios', previousAudioUrl);
      } catch (e) {
        print('Failed to delete old audio file from storage: $e');
      }
    }

    if (stationId.isNotEmpty) await _normalizeStationOrder(stationId);
    final updated = await _supabase.client
        .from('slides')
        .select('*')
        .eq('id', slideId)
        .single();
    return _slideFromRow(Map<String, dynamic>.from(updated));
  }

  @override
  Future<void> deleteAudioFromSlide(String slideId, String? audioUrl) async {
    await _supabase.client
        .from('slides')
        .update({'voice_url': null})
        .eq('id', slideId);

    if (audioUrl != null && audioUrl.isNotEmpty) {
      try {
        await _supabase.deleteStorageFile('question-audios', audioUrl);
      } catch (e) {
        print('Failed to delete audio from storage: $e');
      }
    }
  }

  @override
  Future<void> updateSlideSubtitleInfo({
    required String slideId,
    required int subtitleIndex,
    required int subtitleSlideIndex,
    String? subtitle,
  }) async {
    final payload = <String, dynamic>{
      'subtitle_index': subtitleIndex,
      'subtitle_slide_index': subtitleSlideIndex,
      if (subtitle != null) 'subtitle': subtitle,
    };
    await _supabase.client.from('slides').update(payload).eq('id', slideId);
  }

  @override
  Future<void> updateSlideTitle(String slideId, String title) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) return;
    await _supabase.client
        .from('slides')
        .update({'title': cleanTitle})
        .eq('id', slideId);

    for (final entry in _memorySlidesCache.entries) {
      final list = entry.value;
      final idx = list.indexWhere((s) => s.id == slideId);
      if (idx != -1) {
        list[idx] = list[idx].copyWith(title: cleanTitle);
      }
    }
  }

  @override
  Future<WorkspaceSlide> duplicateSlide(WorkspaceSlide slide) async {
    final stationId = (slide.metadata['station_id'] ?? '').toString();
    if (stationId.isEmpty) throw Exception('Missing station id for duplicate');

    return _runStationExclusive(stationId, () async {
      final existing = await _supabase.client
          .from('slides')
          .select('id, slide_index, subtitle_index, subtitle_slide_index, subtitle')
          .eq('station_id', stationId)
          .eq('is_active', true)
          .order('slide_index', ascending: true);
      final rows = List<Map<String, dynamic>>.from(existing);

      final originalRow = rows.firstWhere(
        (r) => r['id'].toString() == slide.id,
        orElse: () => <String, dynamic>{},
      );
      final originalSlideIndex =
          (originalRow['slide_index'] as num?)?.toInt() ?? slide.index;
      final originalSubtitleIndex =
          (originalRow['subtitle_index'] as num?)?.toInt() ?? slide.subtitleIndex;
      final originalSubtitleSlideIndex =
          (originalRow['subtitle_slide_index'] as num?)?.toInt() ?? slide.subtitleSlideIndex;

      final insertionSlideIndex = originalSlideIndex + 1;
      final insertionSubSlideIndex = originalSubtitleSlideIndex + 1;

      // 1. Shift subtitle_slide_index in descending order for following slides in the same subtitle
      final subRowsToShift = rows
          .where((row) {
            final sIdx = (row['subtitle_index'] as num?)?.toInt();
            final subSIdx = (row['subtitle_slide_index'] as num?)?.toInt();
            return sIdx == originalSubtitleIndex &&
                subSIdx != null &&
                subSIdx >= insertionSubSlideIndex;
          })
          .toList()
        ..sort((a, b) => ((b['subtitle_slide_index'] as num?)?.toInt() ?? 0)
            .compareTo((a['subtitle_slide_index'] as num?)?.toInt() ?? 0));

      for (final row in subRowsToShift) {
        final id = row['id']?.toString();
        final subSIdx = (row['subtitle_slide_index'] as num?)?.toInt();
        if (id == null || subSIdx == null) continue;
        await _supabase.client
            .from('slides')
            .update({'subtitle_slide_index': subSIdx + 1}).eq('id', id);
      }

      // 2. Shift slide_index in descending order for following slides globally
      final rowsToShift = rows
          .where((row) {
            final idx = (row['slide_index'] as num?)?.toInt();
            return idx != null && idx >= insertionSlideIndex;
          })
          .toList()
        ..sort((a, b) => ((b['slide_index'] as num?)?.toInt() ?? 0)
            .compareTo((a['slide_index'] as num?)?.toInt() ?? 0));

      for (final row in rowsToShift) {
        final id = row['id']?.toString();
        final idx = (row['slide_index'] as num?)?.toInt();
        if (id == null || idx == null) continue;
        await _supabase.client
            .from('slides')
            .update({'slide_index': idx + 1}).eq('id', id);
      }

      // 3. Insert the duplicated slide
      final qaItems = _qaItems(slide.questions);
      final inserted = await _supabase.client
          .from('slides')
          .insert({
            'station_id': stationId,
            'slide_index': insertionSlideIndex,
            'subtitle_index': originalSubtitleIndex,
            'subtitle_slide_index': insertionSubSlideIndex,
            'title': slide.title,
            'subtitle': slide.subtitle,
            'image_url': slide.imageAsset.isEmpty ? null : slide.imageAsset,
            'voice_url': slide.audioUrl.isEmpty ? null : slide.audioUrl,
            'questions': qaItems,
            'metadata': {
              ...slide.metadata,
              'station_id': stationId,
              if (slide.imageAsset.isNotEmpty) 'image_url': slide.imageAsset,
              if (slide.audioUrl.isNotEmpty) 'audio_url': slide.audioUrl,
            },
            'is_active': true,
            'is_hidden': slide.isHidden,
          })
          .select('*')
          .single();

      await _syncStationSlideCount(stationId);
      return _slideFromRow(Map<String, dynamic>.from(inserted));
    });
  }

  @override
  Future<WorkspaceSlide> createBlankSlide({
    required String stationId,
    int? insertAfterSlideIndex,
    String? subtitle,
  }) {
    return createSlide(
      stationId: stationId,
      title: 'Untitled Slide',
      subtitle: subtitle ?? '',
      questions: const [],
      insertAfterSlideIndex: insertAfterSlideIndex,
    );
  }

  Future<WorkspaceSlide> createPdfSlide({
    required String stationId,
    required String title,
    required String pdfPath,
    void Function(double progress)? onProgress,
  }) async {
    final pdfUrl = await _supabase.uploadFile(
      'pdf-documents',
      pdfPath,
      folder: 'stations',
      onProgress: onProgress,
    );
    if (pdfUrl == null || pdfUrl.isEmpty) {
      throw Exception('PDF upload failed');
    }

    final existingSlides = await _supabase.client
        .from('slides')
        .select('id, subtitle_index, slide_index')
        .eq('station_id', stationId);
    final rows = List<Map<String, dynamic>>.from(existingSlides as List);
    final maxSlideIndex = rows
        .map((r) => (r['slide_index'] as num?)?.toInt() ?? 0)
        .fold<int>(0, (m, v) => v > m ? v : m);
    final maxSubtitleIndex = rows
        .map((r) => (r['subtitle_index'] as num?)?.toInt() ?? 0)
        .fold<int>(0, (m, v) => v > m ? v : m);
    final nextSlideIndex = maxSlideIndex + 1;
    final nextSubtitleIndex = maxSubtitleIndex + 1;

    final inserted = await _supabase.client
        .from('slides')
        .insert({
          'station_id': stationId,
          'title': title,
          'subtitle': '',
          'pdf_url': pdfUrl,
          'slide_index': nextSlideIndex,
          'subtitle_index': nextSubtitleIndex,
          'subtitle_slide_index': 1,
          'questions': [],
        })
        .select()
        .single();

    return _slideFromRow(inserted);
  }

  @override
  Future<void> deleteSlide(String slideId) async {
    // 1. Fetch the row to get station_id, image_url, voice_url and pdf_url before deleting
    final row = await _supabase.client
        .from('slides')
        .select('station_id, image_url, voice_url, pdf_url, metadata')
        .eq('id', slideId)
        .maybeSingle();

    if (row == null) return;

    final stationId = row['station_id'].toString();

    // 2. Extract image URL, audio URL, and PDF URL for background deletion
    final imageUrl = (row['image_url'] as String?)?.trim().isNotEmpty == true
        ? row['image_url'] as String
        : ((row['metadata'] as Map<String, dynamic>?)?['image_url'] as String?)
                    ?.trim()
                    .isNotEmpty ==
                true
            ? (row['metadata'] as Map<String, dynamic>)['image_url'] as String
            : null;

    final audioUrl = (row['voice_url'] as String?)?.trim().isNotEmpty == true
        ? row['voice_url'] as String
        : ((row['metadata'] as Map<String, dynamic>?)?['audio_url'] as String?)
                    ?.trim()
                    .isNotEmpty ==
                true
            ? (row['metadata'] as Map<String, dynamic>)['audio_url'] as String
            : null;

    final pdfUrl = (row['pdf_url'] as String?)?.trim().isNotEmpty == true
        ? row['pdf_url'] as String
        : null;

    // 3. Atomically delete from database, update slide count and reorder inside station queue
    await _runStationExclusive(stationId, () async {
      await _supabase.client.from('slides').delete().eq('id', slideId);
      await _syncStationSlideCount(stationId);
      await _reorderStationSlides(stationId);
    });

    // 4. Delete files from Supabase Storage asynchronously in background without blocking DB
    if (imageUrl != null && imageUrl.isNotEmpty) {
      unawaited(_supabase.deleteStorageFile('question-images', imageUrl).catchError((e) {
        print('Failed to delete slide image during deletion: $e');
        return false;
      }));
    }
    if (audioUrl != null && audioUrl.isNotEmpty) {
      unawaited(_supabase.deleteStorageFile('question-audios', audioUrl).catchError((e) {
        print('Failed to delete slide audio during deletion: $e');
        return false;
      }));
    }
    if (pdfUrl != null && pdfUrl.isNotEmpty) {
      unawaited(_supabase.deleteStorageFile('pdf-documents', pdfUrl).catchError((e) {
        print('Failed to delete slide PDF from storage during deletion: $e');
        return false;
      }));
    }
  }


  @override
  Future<WorkspaceSlide> setSlideHidden(String slideId, bool isHidden) async {
    final updated = await _supabase.client
        .from('slides')
        .update({'is_hidden': isHidden})
        .eq('id', slideId)
        .select('*')
        .single();
    return _slideFromRow(Map<String, dynamic>.from(updated));
  }

  @override
  Future<void> reorderSlides(
      String stationId, List<WorkspaceSlide> slides) async {
    if (slides.isEmpty) return;

    await _runStationExclusive(stationId, () async {
      // 1. Fetch all active slides for the station ordered by slide_index ASC
      final existing = await _supabase.client
          .from('slides')
          .select('id, slide_index, subtitle_index, subtitle_slide_index, subtitle')
          .eq('station_id', stationId)
          .eq('is_active', true)
          .order('slide_index', ascending: true);
      final allRows = List<Map<String, dynamic>>.from(existing);
      if (allRows.isEmpty) return;

      final passedSlideMap = {for (final s in slides) s.id: s};
      final passedIds = passedSlideMap.keys.toSet();

      // 2. Build finalOrderedRows preserving full station sequence
      final List<Map<String, dynamic>> finalOrderedRows = [];
      if (allRows.length <= slides.length || passedIds.length >= allRows.length) {
        // Full station reorder
        for (final s in slides) {
          final original = allRows.firstWhere(
            (r) => r['id'].toString() == s.id,
            orElse: () => <String, dynamic>{},
          );
          finalOrderedRows.add({
            'id': s.id,
            'subtitle': s.subtitle.isNotEmpty
                ? s.subtitle
                : (original['subtitle'] ?? ''),
          });
        }
      } else {
        // Partial reorder (e.g. within a single subtitle):
        // Only replace the slots corresponding to passedIds with the new order in slides!
        var subsetIdx = 0;
        for (final row in allRows) {
          final id = row['id'].toString();
          if (passedIds.contains(id)) {
            if (subsetIdx < slides.length) {
              final newSlide = slides[subsetIdx];
              finalOrderedRows.add({
                'id': newSlide.id,
                'subtitle': newSlide.subtitle.isNotEmpty
                    ? newSlide.subtitle
                    : (row['subtitle'] ?? ''),
              });
              subsetIdx++;
            } else {
              finalOrderedRows.add(row);
            }
          } else {
            // Unchanged slide from other subtitles: stays in exact same slot
            finalOrderedRows.add(row);
          }
        }
      }

      // 3. Compute clean sequential indexes for all rows:
      // - slide_index: 1 .. N
      // - subtitle_index: 1 .. M (based on order of appearance)
      // - subtitle_slide_index: 1 .. K (within each subtitle group)
      final Map<String, int> subtitleAssignedIndex = {};
      final Map<String, int> subtitleCounters = {};
      var nextSubtitleIndex = 1;

      for (var i = 0; i < finalOrderedRows.length; i++) {
        final subKey =
            (finalOrderedRows[i]['subtitle'] ?? '').toString().trim().toLowerCase();
        if (!subtitleAssignedIndex.containsKey(subKey)) {
          subtitleAssignedIndex[subKey] = nextSubtitleIndex++;
        }
      }

      final List<Map<String, dynamic>> finalUpdates = [];
      for (var i = 0; i < finalOrderedRows.length; i++) {
        final row = finalOrderedRows[i];
        final id = row['id'].toString();
        final rawSub = (row['subtitle'] ?? '').toString();
        final subKey = rawSub.trim().toLowerCase();
        final subIdx = subtitleAssignedIndex[subKey] ?? 1;
        final subSlideIdx = (subtitleCounters[subKey] ?? 0) + 1;
        subtitleCounters[subKey] = subSlideIdx;

        finalUpdates.add({
          'id': id,
          'slide_index': i + 1,
          'subtitle_index': subIdx,
          'subtitle_slide_index': subSlideIdx,
          'subtitle': rawSub,
        });
      }

      // 4. Phase 1: Assign unique negative slide_index to avoid unique constraint collision
      for (var i = 0; i < finalUpdates.length; i++) {
        final id = finalUpdates[i]['id'];
        await _supabase.client
            .from('slides')
            .update({'slide_index': -(i + 1)})
            .eq('id', id);
      }

      // 5. Phase 2: Assign final positive slide_index, subtitle_index, subtitle_slide_index, and subtitle
      for (final u in finalUpdates) {
        await _supabase.client
            .from('slides')
            .update({
              'slide_index': u['slide_index'],
              'subtitle_index': u['subtitle_index'],
              'subtitle_slide_index': u['subtitle_slide_index'],
              'subtitle': u['subtitle'],
            })
            .eq('id', u['id']);
      }
    });
  }

  @override
  Future<void> reorderSubtitles(
      String stationId, List<String> orderedSubtitles) async {
    if (orderedSubtitles.isEmpty) return;

    await _runStationExclusive(stationId, () async {
      // 1. Assign unique negative subtitle_index first to avoid conflicts
      for (var i = 0; i < orderedSubtitles.length; i++) {
        final sub = orderedSubtitles[i];
        final targetSub = sub == 'General' ? '' : sub;
        if (targetSub.isEmpty) {
          await _supabase.client
              .from('slides')
              .update({'subtitle_index': -(i + 1)})
              .eq('station_id', stationId)
              .or('subtitle.eq.,subtitle.is.null');
        } else {
          await _supabase.client
              .from('slides')
              .update({'subtitle_index': -(i + 1)})
              .eq('station_id', stationId)
              .eq('subtitle', targetSub);
        }
      }

      // 2. Assign final positive subtitle_index
      for (var i = 0; i < orderedSubtitles.length; i++) {
        final sub = orderedSubtitles[i];
        final targetSub = sub == 'General' ? '' : sub;
        if (targetSub.isEmpty) {
          await _supabase.client
              .from('slides')
              .update({'subtitle_index': i + 1})
              .eq('station_id', stationId)
              .or('subtitle.eq.,subtitle.is.null');
        } else {
          await _supabase.client
              .from('slides')
              .update({'subtitle_index': i + 1})
              .eq('station_id', stationId)
              .eq('subtitle', targetSub);
        }
      }

      // 3. Call the RPC to re-align slide_index values sequentially
      await _reorderStationSlides(stationId);
    });
  }

  @override
  Future<void> reorderStationItems(
    String stationId,
    List<Map<String, dynamic>> orderedItems,
  ) async {
    if (orderedItems.isEmpty) return;

    await _runStationExclusive(stationId, () async {
      // 1. Fetch all active slides for this station
      final allSlides = await _supabase.client
          .from('slides')
          .select('id, subtitle, pdf_url, subtitle_index, subtitle_slide_index, slide_index')
          .eq('station_id', stationId)
          .eq('is_active', true)
          .order('subtitle_slide_index', ascending: true)
          .order('slide_index', ascending: true);

      final rows = List<Map<String, dynamic>>.from(allSlides);
      if (rows.isEmpty) return;

      final List<Map<String, dynamic>> plannedUpdates = [];

      for (var i = 0; i < orderedItems.length; i++) {
        final item = orderedItems[i];
        final type = (item['type'] ?? '').toString();
        final targetSubtitleIndex = i + 1;

        if (type == 'pdf') {
          final pdfId = (item['id'] ?? '').toString();
          final matchingRow = rows.firstWhere(
            (r) => r['id'].toString() == pdfId,
            orElse: () => <String, dynamic>{},
          );
          if (matchingRow.isNotEmpty) {
            plannedUpdates.add({
              'id': matchingRow['id'],
              'target_subtitle_index': targetSubtitleIndex,
              'target_subtitle_slide_index': 1,
            });
          }
        } else {
          final sub = (item['subtitle'] ?? '').toString();
          final targetSub = sub == 'General' ? '' : sub;
          final groupRows = rows.where((r) {
            final pdfUrl = (r['pdf_url'] as String?)?.trim() ?? '';
            if (pdfUrl.isNotEmpty) return false;
            final rawSub = (r['subtitle'] ?? '').toString();
            final normalized = rawSub.trim().isEmpty ? '' : rawSub.trim();
            return normalized.toLowerCase() == targetSub.trim().toLowerCase();
          }).toList();

          for (var j = 0; j < groupRows.length; j++) {
            plannedUpdates.add({
              'id': groupRows[j]['id'],
              'target_subtitle_index': targetSubtitleIndex,
              'target_subtitle_slide_index': j + 1,
            });
          }
        }
      }

      // Add any remaining active slides that were not in orderedItems
      final plannedIds = plannedUpdates.map((u) => u['id'].toString()).toSet();
      var fallbackSubIndex = orderedItems.length + 1;
      for (final r in rows) {
        if (!plannedIds.contains(r['id'].toString())) {
          plannedUpdates.add({
            'id': r['id'],
            'target_subtitle_index': fallbackSubIndex++,
            'target_subtitle_slide_index': 1,
          });
        }
      }

      // Sort planned updates by target_subtitle_index ASC, target_subtitle_slide_index ASC
      plannedUpdates.sort((a, b) {
        final c1 = (a['target_subtitle_index'] as int)
            .compareTo(b['target_subtitle_index'] as int);
        if (c1 != 0) return c1;
        return (a['target_subtitle_slide_index'] as int)
            .compareTo(b['target_subtitle_slide_index'] as int);
      });

      // 2. Phase 1: assign temporary unique negative subtitle_index and slide_index
      for (var k = 0; k < plannedUpdates.length; k++) {
        final update = plannedUpdates[k];
        await _supabase.client.from('slides').update({
          'subtitle_index': -(k + 1),
          'slide_index': -(k + 1),
        }).eq('id', update['id']);
      }

      // 3. Phase 2: assign clean positive target values
      for (var k = 0; k < plannedUpdates.length; k++) {
        final update = plannedUpdates[k];
        await _supabase.client.from('slides').update({
          'subtitle_index': update['target_subtitle_index'],
          'subtitle_slide_index': update['target_subtitle_slide_index'],
          'slide_index': k + 1,
        }).eq('id', update['id']);
      }
    });
  }

  /// Calls the Supabase RPC function that atomically reorders all active slides
  /// for a station with clean sequential indexes (1, 2, 3...) using
  /// a two-phase SQL UPDATE to avoid unique constraint conflicts.
  Future<void> _reorderStationSlides(String stationId) async {
    await _supabase.client.rpc(
      'reorder_station_slides',
      params: {'p_station_id': stationId},
    );
  }

  /// @deprecated Use _reorderStationSlides instead.
  Future<void> _normalizeStationOrder(String stationId) =>
      _reorderStationSlides(stationId);

  Future<String?> _uploadSlideImage({
    String? imagePath,
    Uint8List? imageBytes,
    String? imageFileName,
    String? imageContentType,
  }) async {
    if (imagePath != null && imagePath.trim().isNotEmpty) {
      return _supabase.uploadFile(
        'question-images',
        imagePath,
        folder: 'slides',
      );
    }
    if (imageBytes != null && imageBytes.isNotEmpty) {
      return _supabase.uploadFileBytes(
        'question-images',
        imageBytes,
        imageFileName?.trim().isNotEmpty == true
            ? imageFileName!.trim()
            : 'slide_image.png',
        folder: 'slides',
        contentType: imageContentType,
      );
    }
    return null;
  }

  @override
  Future<void> saveLastOpenedSlide(String stationId, String slideId) async {
    final user = _supabase.currentUser;
    if (user == null) return;
    await _supabase.client.from('user_slide_workspaces').upsert({
      'user_id': user.id,
      'slide_id': slideId,
      'station_id': stationId,
      'last_opened_at': DateTime.now().toIso8601String(),
      'updated_at': DateTime.now().toIso8601String(),
    }, onConflict: 'user_id,slide_id');
  }

  @override
  Future<String?> uploadWorkspaceImage(Uint8List bytes, String fileName) async {
    final user = _supabase.currentUser;
    final folder =
        user != null ? 'student-workspace/${user.id}' : 'student-workspace';
    return _supabase.uploadFileBytes(
      'question-images',
      bytes,
      fileName,
      folder: folder,
    );
  }

  @override
  Future<bool> deleteWorkspaceImage(String publicUrl) async {
    return _supabase.deleteStorageFile('question-images', publicUrl);
  }

  @override
  Future<Map<int, List<WorkspaceObject>>> getPdfAnnotations(String pdfId) async {
    final user = _supabase.currentUser;
    if (user == null) return const {};

    try {
      final row = await _supabase.client
          .from('user_pdf_workspaces')
          .select('annotations')
          .eq('user_id', user.id)
          .eq('pdf_id', pdfId)
          .maybeSingle();

      if (row == null) return const {};
      final annotationsMap = Map<String, dynamic>.from(row['annotations'] as Map? ?? {});
      final results = <int, List<WorkspaceObject>>{};
      for (final entry in annotationsMap.entries) {
        final pageNum = int.tryParse(entry.key);
        if (pageNum != null) {
          results[pageNum] = _objectsFromJson(entry.value);
        }
      }
      return results;
    } catch (e) {
      print('Error fetching PDF annotations: $e');
      return const {};
    }
  }

  @override
  Future<void> savePdfAnnotations(
    String pdfId,
    String stationId,
    int pageNumber,
    List<WorkspaceObject> strokes,
  ) async {
    final user = _supabase.currentUser;
    if (user == null) return;

    await _runRowExclusive('pdf:$pdfId', () async {
      try {
        final existing = await _supabase.client
            .from('user_pdf_workspaces')
            .select('annotations')
            .eq('user_id', user.id)
            .eq('pdf_id', pdfId)
            .maybeSingle()
            .timeout(_rowWriteTimeout);

        final currentAnnotations = Map<String, dynamic>.from(
          (existing != null ? existing['annotations'] : null) as Map? ?? {},
        );

        currentAnnotations[pageNumber.toString()] = {
          'objects': strokes.map((obj) => obj.toJson()).toList(),
        };

        await _supabase.client.from('user_pdf_workspaces').upsert({
          'user_id': user.id,
          'pdf_id': pdfId,
          'station_id': stationId,
          'annotations': currentAnnotations,
          'updated_at': DateTime.now().toIso8601String(),
        }, onConflict: 'user_id,pdf_id').timeout(_pdfRowWriteTimeout);
        await _clearPendingPdfPages(pdfId, [pageNumber]);
      } catch (e) {
        print('Error saving PDF annotations: $e');
        // Offline or failed: remember the page so syncAllPendingPdfAnnotations
        // uploads it later without the student having to edit the page again.
        if (!_isPermanentWriteError(e)) {
          await _markPdfPagePending(pdfId, stationId, pageNumber, user.id);
        }
      }
    });
  }

  // ── Pending PDF pages ──
  // Only the page numbers are queued. The strokes themselves stay in the file
  // pdf_workspace_screen.dart already writes after every edit:
  //   <temp>/pdf_pages_cache/<pdfId>/saved_annotations.json
  static const String _pendingPdfPagesKey = 'pending_pdf_annotation_pages_v1';
  static bool _isSyncingPdfPages = false;

  Map<String, dynamic> _pendingPdfPages() {
    final raw = _cache.getCacheAllowExpired(_pendingPdfPagesKey);
    return raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
  }

  Set<int> _pendingPagesOf(dynamic entry) {
    if (entry is! Map || entry['pages'] is! List) return <int>{};
    return (entry['pages'] as List)
        .map((page) => int.tryParse(page.toString()))
        .whereType<int>()
        .toSet();
  }

  Future<void> _markPdfPagePending(
      String pdfId, String stationId, int pageNumber, String userId) {
    final pending = _pendingPdfPages();
    final pages = _pendingPagesOf(pending[pdfId])..add(pageNumber);
    pending[pdfId] = {
      'station_id': stationId,
      'user_id': userId,
      'pages': pages.toList(),
    };
    return _cache.setCache(
        _pendingPdfPagesKey, pending, const Duration(days: 36500));
  }

  /// Removes [pages] from the queue of [pdfId]; `null` removes the whole PDF.
  Future<void> _clearPendingPdfPages(String pdfId, Iterable<int>? pages) async {
    final pending = _pendingPdfPages();
    final entry = pending[pdfId];
    if (entry is! Map) return;
    final remaining = pages == null
        ? <int>{}
        : (_pendingPagesOf(entry)..removeAll(pages));
    if (remaining.isEmpty) {
      pending.remove(pdfId);
    } else {
      pending[pdfId] = {...entry, 'pages': remaining.toList()};
    }
    await _cache.setCache(
        _pendingPdfPagesKey, pending, const Duration(days: 36500));
  }

  /// Uploads every PDF page that was annotated while offline, for all PDFs,
  /// without opening them. Safe to call often: it returns at once when the
  /// queue is empty and stops after two failures in a row (still offline).
  Future<void> syncAllPendingPdfAnnotations() async {
    final user = _supabase.currentUser;
    if (user == null || _isSyncingPdfPages) return;
    final pdfIds = _pendingPdfPages().keys.toList();
    if (pdfIds.isEmpty) return;

    _isSyncingPdfPages = true;
    try {
      final tempDir = await getTemporaryDirectory();
      var failures = 0;
      for (final pdfId in pdfIds) {
        final ok = await _runRowExclusive('pdf:$pdfId',
            () => _uploadPendingPdfPages(pdfId, user.id, tempDir.path));
        if (ok) {
          failures = 0;
        } else if (++failures >= 2) {
          return;
        }
      }
    } catch (e) {
      print('Pending PDF annotations sync paused: $e');
    } finally {
      _isSyncingPdfPages = false;
    }
  }

  /// Returns false only when the upload itself failed (so the caller can stop
  /// while offline). The queue entry is read again here, inside the row chain,
  /// so a save that finished meanwhile is never sent twice or overwritten.
  Future<bool> _uploadPendingPdfPages(
      String pdfId, String userId, String tempPath) async {
    if (_supabase.currentUser?.id != userId) return false;
    final entry = _pendingPdfPages()[pdfId];
    if (entry is! Map) return true;

    // Queued by another account on this device: leave it for that account.
    final owner = entry['user_id']?.toString() ?? '';
    if (owner.isNotEmpty && owner != userId) return true;

    final pages = _pendingPagesOf(entry);
    final file =
        File('$tempPath/pdf_pages_cache/$pdfId/saved_annotations.json');
    if (pages.isEmpty || !await file.exists()) {
      // Nothing left on disk to send (the system cleared the temp folder).
      await _clearPendingPdfPages(pdfId, null);
      return true;
    }

    final Map<String, dynamic> local;
    try {
      local = Map<String, dynamic>.from(
          jsonDecode(await file.readAsString()) as Map);
    } catch (_) {
      // The file is being rewritten right now; try again on the next pass.
      return true;
    }

    final pagesToSend = <String, dynamic>{};
    for (final page in pages) {
      final objects = local['$page'];
      if (objects is List) pagesToSend['$page'] = {'objects': objects};
    }
    if (pagesToSend.isEmpty) {
      await _clearPendingPdfPages(pdfId, null);
      return true;
    }

    try {
      final existing = await _supabase.client
          .from('user_pdf_workspaces')
          .select('annotations')
          .eq('user_id', userId)
          .eq('pdf_id', pdfId)
          .maybeSingle()
          .timeout(_rowWriteTimeout);

      final currentAnnotations = Map<String, dynamic>.from(
        (existing != null ? existing['annotations'] : null) as Map? ?? {},
      )..addAll(pagesToSend);

      await _supabase.client.from('user_pdf_workspaces').upsert({
        'user_id': userId,
        'pdf_id': pdfId,
        'station_id': entry['station_id']?.toString() ?? '',
        'annotations': currentAnnotations,
        'updated_at': DateTime.now().toIso8601String(),
      }, onConflict: 'user_id,pdf_id').timeout(_pdfRowWriteTimeout);
      await _clearPendingPdfPages(pdfId, pages);
      return true;
    } catch (e) {
      print('Error syncing pending PDF annotations: $e');
      if (_isPermanentWriteError(e)) {
        await _clearPendingPdfPages(pdfId, null);
        return true;
      }
      return false;
    }
  }

  @override
  Future<void> purgeLectureStrokesFromUserAnnotations(
    String pdfId, {
    Set<String>? strokeIds,
  }) async {
    final user = _supabase.currentUser;
    if (user == null) return;
    try {
      final existing = await _supabase.client
          .from('user_pdf_workspaces')
          .select('annotations')
          .eq('user_id', user.id)
          .eq('pdf_id', pdfId)
          .maybeSingle();
      if (existing == null) return;

      final currentAnnotations = Map<String, dynamic>.from(
        (existing['annotations'] as Map?) ?? {},
      );

      bool changed = false;
      for (final key in currentAnnotations.keys) {
        final pageMap = currentAnnotations[key];
        if (pageMap is Map && pageMap['objects'] is List) {
          final objects = List<dynamic>.from(pageMap['objects'] as List);
          final beforeLen = objects.length;
          objects.removeWhere((item) {
            if (item is Map) {
              if (item['audioTimeMs'] != null) return true;
              if (strokeIds != null && strokeIds.contains(item['id'])) return true;
            }
            return false;
          });
          if (objects.length != beforeLen) {
            changed = true;
            currentAnnotations[key] = {'objects': objects};
          }
        }
      }

      if (changed) {
        await _supabase.client.from('user_pdf_workspaces').update({
          'annotations': currentAnnotations,
          'updated_at': DateTime.now().toIso8601String(),
        }).eq('user_id', user.id).eq('pdf_id', pdfId);
      }
    } catch (e) {
      print('Error purging lecture strokes from user annotations: $e');
    }
  }

  @override
  Future<void> savePdfLastOpenedPage(
    String pdfId,
    String stationId,
    int pageNumber,
  ) async {
    final user = _supabase.currentUser;
    if (user == null) return;

    try {
      await _supabase.client.from('user_pdf_workspaces').upsert({
        'user_id': user.id,
        'pdf_id': pdfId,
        'station_id': stationId,
        'last_opened_page': pageNumber,
        'last_opened_at': DateTime.now().toIso8601String(),
        'updated_at': DateTime.now().toIso8601String(),
      }, onConflict: 'user_id,pdf_id');
    } catch (e) {
      print('Error saving PDF last opened page: $e');
    }
  }

  @override
  Future<List<PdfLectureRecording>> getPdfLectureRecordings(String pdfId) async {
    return await tryGetPdfLectureRecordings(pdfId) ?? const [];
  }

  /// Like [getPdfLectureRecordings] but returns null when the request FAILED
  /// (offline, timeout...). An empty list then really means "no recordings on the server",
  /// so callers must not delete local copies because of a failed request.
  Future<List<PdfLectureRecording>?> tryGetPdfLectureRecordings(
      String pdfId) async {
    try {
      final rows = await _supabase.client
          .from('pdf_lecture_recordings')
          .select('*')
          .eq('pdf_id', pdfId)
          .order('created_at', ascending: true)
          .timeout(const Duration(seconds: 15));

      return (rows as List)
          .map((row) => PdfLectureRecording.fromJson(Map<String, dynamic>.from(row)))
          .toList();
    } catch (e) {
      print('Error fetching PDF lecture recordings: $e');
      return null;
    }
  }

  @override
  Future<PdfLectureRecording> savePdfLectureRecording({
    required String pdfId,
    required String stationId,
    required File audioFile,
    required int durationMs,
    required int pageNumber,
    required double positionX,
    required double positionY,
    required Map<int, List<SlideStroke>> strokesData,
    required List<PdfPointerEvent> pointerEvents,
  }) async {
    final user = _supabase.currentUser;

    // 1. Upload the audio. A course PDF keeps its recordings in the private
    //    course bucket (path stored, read through a signed URL); every other
    //    PDF keeps using the public 'question-audios' bucket as before.
    final courseId = await _courseIdForStation(stationId);
    final String? audioUrl;
    if (courseId != null) {
      audioUrl = await CourseStorage.uploadLectureAudio(
        courseId: courseId,
        slideId: pdfId,
        file: audioFile,
      );
    } else {
      audioUrl = await _supabase.uploadFile(
        'question-audios',
        audioFile.path,
        folder: 'pdf_lectures/$pdfId',
      );
    }

    if (audioUrl == null || audioUrl.isEmpty) {
      throw Exception('Failed to upload lecture audio file to storage');
    }

    // 2. Prepare payload
    final strokesMap = <String, dynamic>{};
    for (final entry in strokesData.entries) {
      strokesMap[entry.key.toString()] = entry.value.map((s) => s.toJson()).toList();
    }

    final row = await _supabase.client
        .from('pdf_lecture_recordings')
        .insert({
          'pdf_id': pdfId,
          'station_id': stationId,
          'audio_url': audioUrl,
          'duration_ms': durationMs,
          'page_number': pageNumber,
          'position_x': positionX,
          'position_y': positionY,
          'strokes_data': strokesMap,
          'pointer_events': pointerEvents.map((e) => e.toJson()).toList(),
          'created_by': user?.id,
        })
        .select('*')
        .single();

    // 3. Also update slides table voice_url as primary fallback
    try {
      await _supabase.client.from('slides').update({
        'voice_url': audioUrl,
      }).eq('id', pdfId);
    } catch (_) {}

    return PdfLectureRecording.fromJson(Map<String, dynamic>.from(row))
        .copyWith(localAudioPath: audioFile.path);
  }

  /// course_id of a course station, null for every clinical station.
  Future<String?> _courseIdForStation(String stationId) async {
    if (stationId.isEmpty) return null;
    final row = await _supabase.client
        .from('slide_stations')
        .select('course_id')
        .eq('id', stationId)
        .maybeSingle();
    return row?['course_id']?.toString();
  }

  @override
  Future<void> deletePdfLectureRecording(String recordingId, String audioUrl) async {
    try {
      await _supabase.client
          .from('pdf_lecture_recordings')
          .delete()
          .eq('id', recordingId);

      if (CourseStorage.isCoursePath(audioUrl)) {
        unawaited(CourseStorage.removePaths([audioUrl]));
      } else if (audioUrl.isNotEmpty) {
        unawaited(_supabase.deleteStorageFile('question-audios', audioUrl).catchError((_) => false));
      }
    } catch (e) {
      print('Error deleting PDF lecture recording: $e');
      rethrow;
    }
  }

  @override
  Future<void> updatePdfLectureRecordingPosition(String recordingId, double positionX, double positionY) async {
    try {
      await _supabase.client
          .from('pdf_lecture_recordings')
          .update({
            'position_x': positionX,
            'position_y': positionY,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', recordingId);
    } catch (e) {
      print('Error updating PDF lecture recording position: $e');
    }
  }

  @override
  Future<void> saveSlideStrokes(String slideId, List<WorkspaceObject> strokes,
      {bool isExamMode = false}) async {
    final stationId = await _stationIdForSlide(slideId);
    if (stationId != null) {
      await _updateCachedStrokes(stationId, slideId, strokes,
          isExamMode: isExamMode);
    }

    final user = _supabase.currentUser;
    if (user == null || stationId == null) return;

    final fieldName = isExamMode ? 'exam_layer' : 'notes_layer';
    await _runRowExclusive('slide:$slideId', () async {
      try {
        await _supabase.client.from('user_slide_workspaces').upsert({
          'user_id': user.id,
          'slide_id': slideId,
          'station_id': stationId,
          fieldName: {
            // v2: strokes مضغوطة، الصور تُحفظ بالتنسيق القديم كما هي
            'objects': _serializeObjectsV2(strokes),
          },
          'updated_at': DateTime.now().toIso8601String(),
        }, onConflict: 'user_id,slide_id').timeout(_rowWriteTimeout);
        await _removePendingStrokes(stationId, slideId,
            isExamMode: isExamMode);
      } catch (_) {
        await _setPendingStrokes(stationId, slideId, strokes,
            isExamMode: isExamMode);
        await _cache.setCache(_pendingStrokesOwnerKey, user.id,
            const Duration(days: 36500));
      }
    });
  }

  // Account that queued the pending slide notes. The background sync below
  // uploads them only for this account, never into another student's notes.
  // (The key must not start with 'pending_slide_strokes_': that prefix is
  // reserved for the per-station queues.)
  static const String _pendingStrokesOwnerKey =
      'slide_strokes_pending_owner_v1';
  static bool _isSyncingAllStrokes = false;

  /// Uploads every queued slide-notes save, for all stations, without opening
  /// them. Safe to call often: it does no network call when nothing is queued
  /// and stops after two failures in a row (still offline).
  Future<void> syncAllPendingSlideStrokes() async {
    final user = _supabase.currentUser;
    if (user == null || _isSyncingAllStrokes) return;
    final owner = _cache.getCacheAllowExpired(_pendingStrokesOwnerKey);
    if (owner is String && owner.isNotEmpty && owner != user.id) return;

    _isSyncingAllStrokes = true;
    try {
      const notesPrefix = 'pending_slide_strokes_';
      const examPrefix = 'pending_exam_slide_strokes_';
      var failures = 0;
      for (final key in _cache.keys.toList()) {
        final isExam = key.startsWith(examPrefix);
        if (!isExam && !key.startsWith(notesPrefix)) continue;
        final stationId =
            key.substring((isExam ? examPrefix : notesPrefix).length);
        final slideIds =
            _pendingObjects(stationId, isExamMode: isExam).keys.toList();
        for (final slideId in slideIds) {
          final ok = await _runRowExclusive(
              'slide:$slideId',
              () => _uploadPendingSlideStrokes(
                  stationId, slideId, user.id, isExam));
          if (ok) {
            failures = 0;
          } else if (++failures >= 2) {
            return;
          }
        }
        if (_pendingObjects(stationId, isExamMode: isExam).isEmpty) {
          await _cache.invalidateCache(key);
        }
      }
    } catch (e) {
      print('Pending slide notes sync paused: $e');
    } finally {
      _isSyncingAllStrokes = false;
    }
  }

  /// Returns false only when the upload itself failed. The queue entry is read
  /// again here, inside the row chain, so the newest queued copy is the one
  /// sent and a save that already succeeded is not overwritten.
  Future<bool> _uploadPendingSlideStrokes(
      String stationId, String slideId, String userId, bool isExam) async {
    if (_supabase.currentUser?.id != userId) return false;
    final strokes = _pendingObjects(stationId, isExamMode: isExam)[slideId];
    if (strokes == null) return true;

    try {
      await _supabase.client.from('user_slide_workspaces').upsert({
        'user_id': userId,
        'slide_id': slideId,
        'station_id': stationId,
        (isExam ? 'exam_layer' : 'notes_layer'): {
          'objects': _serializeObjectsV2(strokes),
        },
        'updated_at': DateTime.now().toIso8601String(),
      }, onConflict: 'user_id,slide_id').timeout(_rowWriteTimeout);
      await _removePendingStrokes(stationId, slideId, isExamMode: isExam);
      return true;
    } catch (e) {
      if (_isPermanentWriteError(e)) {
        await _removePendingStrokes(stationId, slideId, isExamMode: isExam);
        return true;
      }
      return false;
    }
  }

  Future<void> syncPendingSlideStrokes(String stationId) async {
    final user = _supabase.currentUser;
    if (user == null || stationId.trim().isEmpty) return;

    // Same per-slide upload as syncAllPendingSlideStrokes, so the two can run
    // at the same time without one re-queuing what the other already sent.
    for (final isExam in [false, true]) {
      final slideIds =
          _pendingObjects(stationId, isExamMode: isExam).keys.toList();
      for (final slideId in slideIds) {
        final ok = await _runRowExclusive(
            'slide:$slideId',
            () => _uploadPendingSlideStrokes(
                stationId, slideId, user.id, isExam));
        if (!ok) break;
      }
    }
  }

  String _slidesCacheKey(String stationId) => 'slide_workspace_$stationId';

  @override
  Future<void> clearStationCache(String stationId) async {
    _memorySlidesCache.remove(stationId);
    await _cache.invalidateCache(_slidesCacheKey(stationId));
  }


  String _pendingStrokesKey(String stationId, {bool isExamMode = false}) =>
      isExamMode
          ? 'pending_exam_slide_strokes_$stationId'
          : 'pending_slide_strokes_$stationId';

  Future<void> _cacheSlides(String stationId, List<WorkspaceSlide> slides) {
    _memorySlidesCache[stationId] = slides;
    return _cache.setCache(
      _slidesCacheKey(stationId),
      {
        'station_id': stationId,
        'cached_at': DateTime.now().toIso8601String(),
        'slides': slides.map(_slideToCache).toList(),
      },
      const Duration(days: 30),
    );
  }

  Map<String, dynamic> _slideToCache(WorkspaceSlide slide) => {
        'id': slide.id,
        'index': slide.index,
        'subtitle_index': slide.subtitleIndex,
        'subtitle_slide_index': slide.subtitleSlideIndex,
        'title': slide.title,
        'subtitle': slide.subtitle,
        'image_asset': slide.imageAsset,
        'audio_url': slide.audioUrl,
        'pdf_url': slide.pdfUrl,
        'is_hidden': slide.isHidden,
        'questions': slide.questions
            .map((question) => {
                  'prompt': question.prompt,
                  'answer': question.answer,
                  'answer_lines': question.answerLines,
                })
            .toList(),
        'metadata': slide.metadata,
        'strokes': {
          'objects': slide.strokes.map((obj) => obj.toJson()).toList(),
        },
        'exam_strokes': {
          'objects': slide.examStrokes.map((obj) => obj.toJson()).toList(),
        },
      };

  WorkspaceSlide _slideFromCache(Map<String, dynamic> row) => WorkspaceSlide(
        id: row['id'].toString(),
        index: ((row['index'] ?? 1) as num).toInt(),
        subtitleIndex: ((row['subtitle_index'] ?? 1) as num).toInt(),
        subtitleSlideIndex:
            ((row['subtitle_slide_index'] ?? row['index'] ?? 1) as num).toInt(),
        title: (row['title'] ?? 'Untitled Slide').toString(),
        subtitle: (row['subtitle'] ?? '').toString(),
        imageAsset: (row['image_asset'] ?? '').toString(),
        audioUrl: (row['audio_url'] ?? '').toString(),
        pdfUrl: (row['pdf_url'] ?? '').toString().isEmpty ? null : row['pdf_url'].toString(),
        isHidden: row['is_hidden'] == true,
        questions: _questionsFromCache(row['questions']),
        metadata: Map<String, dynamic>.from(row['metadata'] as Map? ?? {}),
        strokes: _objectsFromJson(row['strokes']),
        examStrokes:
            _objectsFromJson(row['exam_strokes'] ?? row['exam_drawing_data']),
      );

  List<WorkspaceQuestion> _questionsFromCache(dynamic raw) {
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((item) {
      final map = Map<String, dynamic>.from(item);
      return WorkspaceQuestion(
        prompt: (map['prompt'] ?? map['question'] ?? '').toString(),
        answer: (map['answer'] ?? '').toString(),
        answerLines:
            ((map['answer_lines'] ?? map['answerLines'] ?? 4) as num).toInt(),
      );
    }).toList();
  }

  Map<String, List<WorkspaceObject>> _pendingObjects(String stationId,
      {bool isExamMode = false}) {
    final raw = _cache.getCacheAllowExpired(
        _pendingStrokesKey(stationId, isExamMode: isExamMode));
    if (raw is! Map) return const {};
    return {
      for (final entry in raw.entries)
        entry.key.toString(): _objectsFromJson(entry.value),
    };
  }

  Future<void> _setPendingStrokes(
      String stationId, String slideId, List<WorkspaceObject> strokes,
      {bool isExamMode = false}) {
    final pending = _pendingObjects(stationId, isExamMode: isExamMode);
    return _cache.setCache(
      _pendingStrokesKey(stationId, isExamMode: isExamMode),
      {
        for (final entry in pending.entries)
          entry.key: {
            'objects': entry.value.map((obj) => obj.toJson()).toList(),
          },
        slideId: {
          'objects': strokes.map((obj) => obj.toJson()).toList(),
        },
      },
      const Duration(days: 36500),
    );
  }

  Future<void> _removePendingStrokes(String stationId, String slideId,
      {bool isExamMode = false}) {
    final pending = _pendingObjects(stationId, isExamMode: isExamMode)
      ..remove(slideId);
    return _cache.setCache(
      _pendingStrokesKey(stationId, isExamMode: isExamMode),
      {
        for (final entry in pending.entries)
          entry.key: {
            'objects': entry.value.map((obj) => obj.toJson()).toList(),
          },
      },
      const Duration(days: 36500),
    );
  }

  Future<void> _updateCachedStrokes(
      String stationId, String slideId, List<WorkspaceObject> strokes,
      {bool isExamMode = false}) async {
    final slides = await getCachedSlides(stationId);
    if (slides.isEmpty) return;
    await _cacheSlides(stationId, [
      for (final slide in slides)
        slide.id == slideId
            ? (isExamMode
                ? slide.copyWith(examStrokes: strokes)
                : slide.copyWith(strokes: strokes))
            : slide,
    ]);
  }

  Future<String?> _stationIdForSlide(String slideId) async {
    for (final key
        in _cache.keys.where((key) => key.startsWith('slide_workspace_'))) {
      final stationId = key.substring('slide_workspace_'.length);
      final slides = await getCachedSlides(stationId);
      if (slides.any((slide) => slide.id == slideId)) return stationId;
    }
    try {
      final slide = await _supabase.client
          .from('slides')
          .select('station_id')
          .eq('id', slideId)
          .maybeSingle();
      return slide?['station_id']?.toString();
    } catch (_) {
      return null;
    }
  }

  WorkspaceSlide _slideFromRow(Map<String, dynamic> row) {
    final questions = _questionsFromJson(row['questions']);
    return WorkspaceSlide(
      id: row['id'].toString(),
      index: ((row['slide_index'] ?? row['index'] ?? 1) as num).toInt(),
      subtitleIndex: ((row['subtitle_index'] ?? 1) as num).toInt(),
      subtitleSlideIndex:
          ((row['subtitle_slide_index'] ?? row['slide_index'] ?? 1) as num)
              .toInt(),
      title: (row['title'] ?? 'Untitled Slide').toString(),
      subtitle: (row['subtitle'] ?? row['description'] ?? '').toString(),
      imageAsset: _imageUrlFromRow(row),
      audioUrl: (row['voice_url'] ??
              Map<String, dynamic>.from(
                  row['metadata'] as Map? ?? {})['audio_url'] ??
              '')
          .toString(),
      pdfUrl: (row['pdf_url'] ?? '').toString().trim().isEmpty ? null : _pdfUrlFromRow(row),
      isHidden: row['is_hidden'] == true,
      questions: questions,
      metadata: {
        ...Map<String, dynamic>.from(row['metadata'] as Map? ?? {}),
        'station_id': (row['station_id'] ?? '').toString()
      },
      strokes: const [],
    );
  }

  String _pdfUrlFromRow(Map<String, dynamic> row) {
    final raw = (row['pdf_url'] ?? '').toString().trim();
    if (raw.isEmpty) return '';
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    return _supabase.client.storage.from('question-images').getPublicUrl(raw);
  }

  String _imageUrlFromRow(Map<String, dynamic> row) {
    final metadata = Map<String, dynamic>.from(row['metadata'] as Map? ?? {});
    final raw =
        (row['image_url'] ?? metadata['image_url'] ?? row['image_asset'] ?? '')
            .toString()
            .trim();
    if (raw.isEmpty) return '';
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    return _supabase.client.storage.from('question-images').getPublicUrl(raw);
  }

  List<Map<String, dynamic>> _qaItems(List<WorkspaceQuestion> questions) =>
      questions
          .where((item) =>
              item.prompt.trim().isNotEmpty || item.answer.trim().isNotEmpty)
          .map((item) => {
                'question': item.prompt.trim(),
                'prompt': item.prompt.trim(),
                'answer': item.answer.trim(),
                'answer_lines': item.answerLines,
              })
          .toList();

  List<WorkspaceQuestion> _questionsFromJson(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .map((item) {
          if (item is String) {
            return WorkspaceQuestion(
              prompt: item,
              answer: '',
            );
          }
          if (item is Map) {
            final map = Map<String, dynamic>.from(item);
            return WorkspaceQuestion(
              prompt: (map['prompt'] ?? map['question'] ?? '').toString(),
              answer: (map['answer'] ?? '').toString(),
              answerLines:
                  ((map['answer_lines'] ?? map['answerLines'] ?? 4) as num)
                      .toInt(),
            );
          }
          return null;
        })
        .whereType<WorkspaceQuestion>()
        .where((question) => question.prompt.trim().isNotEmpty)
        .toList();
  }

  // ─────────────────────────────────────────────────────────────
  // Serialize v2: strokes → تنسيق مضغوط، images → تنسيق قديم كما هو
  // ─────────────────────────────────────────────────────────────
  List<Map<String, dynamic>> _serializeObjectsV2(
      List<WorkspaceObject> objects) {
    return objects.map((obj) {
      if (obj is SlideStroke) {
        return StrokeCompressor.serializeStrokeV2(
          StrokeCompressor.compressStroke(obj),
        );
      }
      // الصور (ImageObject) وغيرها تُحفظ بالتنسيق القديم بدون تغيير
      return obj.toJson();
    }).toList();
  }

  // ─────────────────────────────────────────────────────────────
  // Lazy Migration: اضغط layer قديم في الخلفية دون إيقاف التطبيق
  // ─────────────────────────────────────────────────────────────
  void _migrateLayerInBackground(
    String slideId,
    List<WorkspaceObject> strokes, {
    required bool isExamMode,
  }) {
    // نشغلها بدون await — الطالب يرى الرسم فوراً والحفظ يحدث في الخلفية
    Future.microtask(() async {
      try {
        await saveSlideStrokes(slideId, strokes, isExamMode: isExamMode);
        // ✅ السلايد محفوظ الآن بالتنسيق v2 في السيرفر
      } catch (_) {
        // فشل الـ migration لا يؤثر على عمل التطبيق
      }
    });
  }

  List<WorkspaceObject> _objectsFromJson(dynamic raw) {
    if (raw is List) {
      return raw
          .whereType<Map>()
          .map((item) =>
              WorkspaceObject.fromJson(Map<String, dynamic>.from(item)))
          .toList();
    }
    if (raw is Map) {
      final objects = raw['objects'];
      if (objects is List) {
        return objects
            .whereType<Map>()
            .map((item) =>
                WorkspaceObject.fromJson(Map<String, dynamic>.from(item)))
            .toList();
      }
    }
    return const [];
  }

  Future<void> _syncStationSlideCount(String stationId) async {
    final rows = await _supabase.client
        .from('slides')
        .select('id')
        .eq('station_id', stationId)
        .eq('is_active', true);
    await _supabase.client.from('slide_stations').update({
      'slides_count': (rows as List).length,
    }).eq('id', stationId);
  }
}
