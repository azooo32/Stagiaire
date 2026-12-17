import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/slide_workspace_repository.dart';
import '../../domain/entities/slide_workspace_models.dart';
import '../../../../core/services/image_cache_service.dart';
import '../../../../core/services/audio_cache_service.dart';

abstract class WorkspaceCommand {
  String get slideId;

  FutureOr<void> execute();
  FutureOr<void> undo();
}

class MoveObjectCommand extends WorkspaceCommand {
  final SlideWorkspaceController controller;
  @override
  final String slideId;
  final String objectId;
  final bool isExam;
  final double oldX;
  final double oldY;
  final double newX;
  final double newY;

  MoveObjectCommand({
    required this.controller,
    required this.slideId,
    required this.objectId,
    required this.isExam,
    required this.oldX,
    required this.oldY,
    required this.newX,
    required this.newY,
  });

  @override
  void execute() {
    controller.mutateObject(slideId, objectId, isExam, (obj) {
      if (obj is ImageObject) {
        return obj.copyWith(
            x: newX, y: newY, updatedAt: DateTime.now().millisecondsSinceEpoch);
      }
      return obj;
    });
  }

  @override
  void undo() {
    controller.mutateObject(slideId, objectId, isExam, (obj) {
      if (obj is ImageObject) {
        return obj.copyWith(
            x: oldX, y: oldY, updatedAt: DateTime.now().millisecondsSinceEpoch);
      }
      return obj;
    });
  }
}

class ResizeObjectCommand extends WorkspaceCommand {
  final SlideWorkspaceController controller;
  @override
  final String slideId;
  final String objectId;
  final bool isExam;
  final double oldX;
  final double oldY;
  final double oldW;
  final double oldH;
  final double newX;
  final double newY;
  final double newW;
  final double newH;

  ResizeObjectCommand({
    required this.controller,
    required this.slideId,
    required this.objectId,
    required this.isExam,
    required this.oldX,
    required this.oldY,
    required this.oldW,
    required this.oldH,
    required this.newX,
    required this.newY,
    required this.newW,
    required this.newH,
  });

  @override
  void execute() {
    controller.mutateObject(slideId, objectId, isExam, (obj) {
      if (obj is ImageObject) {
        return obj.copyWith(
            x: newX,
            y: newY,
            width: newW,
            height: newH,
            updatedAt: DateTime.now().millisecondsSinceEpoch);
      }
      return obj;
    });
  }

  @override
  void undo() {
    controller.mutateObject(slideId, objectId, isExam, (obj) {
      if (obj is ImageObject) {
        return obj.copyWith(
            x: oldX,
            y: oldY,
            width: oldW,
            height: oldH,
            updatedAt: DateTime.now().millisecondsSinceEpoch);
      }
      return obj;
    });
  }
}

class DeleteObjectCommand extends WorkspaceCommand {
  final SlideWorkspaceController controller;
  @override
  final String slideId;
  final bool isExam;
  final WorkspaceObject object;
  final int index;

  DeleteObjectCommand({
    required this.controller,
    required this.slideId,
    required this.isExam,
    required this.object,
    required this.index,
  });

  @override
  void execute() {
    controller.removeObjectFromSlide(slideId, object.id, isExam);
  }

  @override
  void undo() {
    controller.insertObjectToSlide(slideId, object, index, isExam);
  }
}

class DeleteMultipleObjectsCommand extends WorkspaceCommand {
  final SlideWorkspaceController controller;
  @override
  final String slideId;
  final bool isExam;
  final List<MapEntry<int, WorkspaceObject>> objectsWithIndices;

  DeleteMultipleObjectsCommand({
    required this.controller,
    required this.slideId,
    required this.isExam,
    required this.objectsWithIndices,
  });

  @override
  void execute() {
    for (final entry in objectsWithIndices) {
      controller.removeObjectFromSlide(slideId, entry.value.id, isExam);
    }
  }

  @override
  void undo() {
    for (final entry in objectsWithIndices) {
      controller.insertObjectToSlide(slideId, entry.value, entry.key, isExam);
    }
  }
}

class InsertObjectCommand extends WorkspaceCommand {
  final SlideWorkspaceController controller;
  @override
  final String slideId;
  final bool isExam;
  final WorkspaceObject object;

  InsertObjectCommand({
    required this.controller,
    required this.slideId,
    required this.isExam,
    required this.object,
  });

  @override
  void execute() {
    controller.insertObjectToSlide(slideId, object, null, isExam);
  }

  @override
  void undo() {
    controller.removeObjectFromSlide(slideId, object.id, isExam);
  }
}

class DuplicateObjectCommand extends WorkspaceCommand {
  final SlideWorkspaceController controller;
  @override
  final String slideId;
  final bool isExam;
  final WorkspaceObject original;
  final double? customX;
  final double? customY;
  late final WorkspaceObject duplicate;

  DuplicateObjectCommand({
    required this.controller,
    required this.slideId,
    required this.isExam,
    required this.original,
    this.customX,
    this.customY,
  }) {
    final id = 'picked_${DateTime.now().microsecondsSinceEpoch}';
    if (original is ImageObject) {
      final orig = original as ImageObject;
      final origPath = orig.localPath;
      String? dupPath;
      if (origPath != null) {
        if (!kIsWeb) {
          final file = File(origPath);
          final parent = file.parent.path;
          dupPath = '$parent/$id.png';
        } else {
          dupPath = id;
        }
      }
      final targetX = customX != null
          ? (customX! - orig.width / 2).clamp(0.0, 1100.0 - orig.width)
          : (orig.x + 20).clamp(0.0, 1100.0 - orig.width);
      final targetY = customY != null
          ? (customY! - orig.height / 2).clamp(0.0, 825.0 - orig.height)
          : (orig.y + 20).clamp(0.0, 825.0 - orig.height);

      duplicate = orig.copyWith(
        id: id,
        localPath: dupPath ?? origPath,
        imageUrl: orig.imageUrl,
        storagePath: null,
        state: dupPath != null
            ? ImageState.local
            : (orig.imageUrl != null ? ImageState.uploaded : ImageState.local),
        x: targetX,
        y: targetY,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
    } else {
      duplicate = original;
    }
  }

  @override
  Future<void> execute() async {
    if (original is ImageObject) {
      final origPath = (original as ImageObject).localPath;
      final dupPath = (duplicate as ImageObject).localPath;
      if (origPath != null && dupPath != null && origPath != dupPath) {
        if (!kIsWeb) {
          final file = File(origPath);
          if (await file.exists()) {
            final bytes = await file.readAsBytes();
            SlideWorkspaceController.localImageCache[dupPath] = bytes;
            await File(dupPath).writeAsBytes(bytes);
          } else {
            final bytes = SlideWorkspaceController.localImageCache[origPath];
            if (bytes != null) {
              SlideWorkspaceController.localImageCache[dupPath] = bytes;
              await File(dupPath).writeAsBytes(bytes);
            }
          }
        } else {
          final bytes = SlideWorkspaceController.localImageCache[origPath];
          if (bytes != null) {
            SlideWorkspaceController.localImageCache[dupPath] = bytes;
          }
        }
      }
    }
    controller.insertObjectToSlide(slideId, duplicate, null, isExam);
    if (duplicate is ImageObject &&
        (duplicate as ImageObject).state == ImageState.local) {
      controller.triggerUploadForObject(
          slideId, duplicate as ImageObject, isExam);
    }
  }

  @override
  Future<void> undo() async {
    controller.removeObjectFromSlide(slideId, duplicate.id, isExam);
    if (duplicate is ImageObject) {
      final dupPath = (duplicate as ImageObject).localPath;
      if (dupPath != null) {
        SlideWorkspaceController.localImageCache.remove(dupPath);
        if (!kIsWeb) {
          final file = File(dupPath);
          if (await file.exists()) {
            await file.delete();
          }
        }
      }
    }
  }
}

class CropImageCommand extends WorkspaceCommand {
  final SlideWorkspaceController controller;
  @override
  final String slideId;
  final bool isExam;
  final ImageObject oldImage;
  final ImageObject newImage;

  CropImageCommand({
    required this.controller,
    required this.slideId,
    required this.isExam,
    required this.oldImage,
    required this.newImage,
  });

  @override
  Future<void> execute() async {
    controller.mutateObject(slideId, newImage.id, isExam, (_) => newImage);
    controller.triggerUploadForObject(slideId, newImage, isExam);
    controller.scheduleSave(slideId);
  }

  @override
  Future<void> undo() async {
    controller.mutateObject(slideId, oldImage.id, isExam, (_) => oldImage);
    controller.triggerUploadForObject(slideId, oldImage, isExam);
    controller.scheduleSave(slideId);
  }
}

class ArrangeLayerCommand extends WorkspaceCommand {
  final SlideWorkspaceController controller;
  @override
  final String slideId;
  final String objectId;
  final bool isExam;
  final int oldZIndex;
  final int newZIndex;

  ArrangeLayerCommand({
    required this.controller,
    required this.slideId,
    required this.objectId,
    required this.isExam,
    required this.oldZIndex,
    required this.newZIndex,
  });

  @override
  void execute() {
    controller.mutateObject(slideId, objectId, isExam, (obj) {
      if (obj is ImageObject) {
        return obj.copyWith(zIndex: newZIndex);
      }
      return obj;
    });
  }

  @override
  void undo() {
    controller.mutateObject(slideId, objectId, isExam, (obj) {
      if (obj is ImageObject) {
        return obj.copyWith(zIndex: oldZIndex);
      }
      return obj;
    });
  }
}

class LockObjectCommand extends WorkspaceCommand {
  final SlideWorkspaceController controller;
  @override
  final String slideId;
  final String objectId;
  final bool isExam;
  final bool oldLocked;
  final bool newLocked;

  LockObjectCommand({
    required this.controller,
    required this.slideId,
    required this.objectId,
    required this.isExam,
    required this.oldLocked,
    required this.newLocked,
  });

  @override
  void execute() {
    controller.mutateObject(slideId, objectId, isExam, (obj) {
      if (obj is ImageObject) {
        return obj.copyWith(locked: newLocked);
      }
      return obj;
    });
  }

  @override
  void undo() {
    controller.mutateObject(slideId, objectId, isExam, (obj) {
      if (obj is ImageObject) {
        return obj.copyWith(locked: oldLocked);
      }
      return obj;
    });
  }
}
class SlideWorkspaceController extends ChangeNotifier {
  SlideWorkspaceController({
    required SlideWorkspaceRepository repository,
    required this.stationId,
    this.filterSubtitle,
  }) : _repository = repository {
    // Restore cached metadata synchronously so reopening Slides never shows
    // the first-load screen while the already-downloaded resources are being
    // checked again.
    try {
      final cachedSlides = _repository.getCachedSlidesSync(stationId);
      if (cachedSlides.isNotEmpty) {
        final filtered = filterSubtitle != null
            ? cachedSlides.where((s) => s.subtitle == filterSubtitle).toList()
            : cachedSlides;
        slides = filtered;
        currentIndex = min(currentIndex, slides.length - 1);
        isLoading = false;
      }
    } catch (_) {
      // A cold start can happen before the persistent cache is initialized.
    }
    unawaited(_loadSavedToolWidths());
    unawaited(_loadSavedLaserSize());
  }

  // ── Laser size ──────────────────────────────────────────────────────────────
  // One size for the laser dot and trail, picked with -/+ and kept on the
  // device. 1.0 is the original size; it is also stored in recorded laser
  // events so students see the size the lecturer used.
  static const List<double> laserSizeLevels = [
    0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.85, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0,
  ];
  static const String _laserSizeKey = 'workspace_laser_size';
  static double? _savedLaserSize;
  double laserSize = _savedLaserSize ?? 1.0;

  Future<void> _loadSavedLaserSize() async {
    if (_savedLaserSize != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble(_laserSizeKey);
      if (saved == null || _disposed) return;
      _savedLaserSize = saved;
      if (saved != laserSize) {
        laserSize = saved;
        notifyListeners();
      }
    } catch (_) {}
  }

  int get _laserLevelIndex {
    var best = 0;
    for (var i = 1; i < laserSizeLevels.length; i++) {
      if ((laserSizeLevels[i] - laserSize).abs() <
          (laserSizeLevels[best] - laserSize).abs()) {
        best = i;
      }
    }
    return best;
  }

  bool get canShrinkLaser => _laserLevelIndex > 0;
  bool get canGrowLaser => _laserLevelIndex < laserSizeLevels.length - 1;

  void shrinkLaser() => _setLaserLevel(_laserLevelIndex - 1);
  void growLaser() => _setLaserLevel(_laserLevelIndex + 1);

  void _setLaserLevel(int index) {
    final value =
        laserSizeLevels[index.clamp(0, laserSizeLevels.length - 1)];
    if (value == laserSize) return;
    laserSize = value;
    _savedLaserSize = value;
    unawaited(SharedPreferences.getInstance()
        .then((prefs) => prefs.setDouble(_laserSizeKey, value))
        .catchError((_) => false));
    notifyListeners();
  }

  // ── Saved stroke widths ─────────────────────────────────────────────────────
  // The width the student picks with -/+ is kept per tool on the device, so
  // switching tools or opening another slide deck / PDF keeps it.
  static const String _toolWidthKeyPrefix = 'workspace_tool_width_';
  static const Set<WorkspaceTool> _toolsWithSavedWidth = {
    WorkspaceTool.pen,
    WorkspaceTool.highlighter,
    WorkspaceTool.eraser,
  };
  static final Map<WorkspaceTool, double> _savedToolWidths = {};
  static Future<void>? _toolWidthsLoad;
  bool _disposed = false;

  static double _defaultWidthFor(WorkspaceTool tool) => switch (tool) {
        WorkspaceTool.highlighter => 12,
        WorkspaceTool.eraser => 18,
        _ => 2,
      };

  static double _widthFor(WorkspaceTool tool) =>
      _savedToolWidths[tool] ?? _defaultWidthFor(tool);

  Future<void> _loadSavedToolWidths() async {
    _toolWidthsLoad ??= () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        for (final tool in _toolsWithSavedWidth) {
          final saved = prefs.getDouble('$_toolWidthKeyPrefix${tool.name}');
          if (saved != null) _savedToolWidths[tool] = saved;
        }
      } catch (_) {}
    }();
    await _toolWidthsLoad;
    // A tool may have been picked before the saved widths finished loading.
    if (_disposed || !_toolsWithSavedWidth.contains(selectedTool)) return;
    final width = _widthFor(selectedTool);
    if (width != strokeWidth) {
      strokeWidth = width;
      notifyListeners();
    }
  }

  final SlideWorkspaceRepository _repository;
  SlideWorkspaceRepository get repository => _repository;
  final String? stationId;
  final String? filterSubtitle;

  List<WorkspaceSlide> slides = const [];
  int currentIndex = 0;
  WorkspaceTool selectedTool = WorkspaceTool.pan;
  Color selectedColor = const Color(0xFF5B35F5);
  double strokeWidth = 2;
  // Start at the natural fit-to-width scale. Lower zoom levels are optional
  // and are centered by SlidePagesList instead of leaving a one-sided gap.
  double zoom = 1.0;
  bool isLoading = true;
  bool isRefreshing = false;
  // Session-only study view; intentionally never persisted.
  bool isStudyMode = true;

  String? selectedObjectId;

  /// Buffer for copied image to allow copy/paste across slides or on current slide.
  static ImageObject? clipboardImage;

  /// Tracks whether an object is actively being touched, moved, resized, or cropped
  final ValueNotifier<bool> isInteractingWithObject = ValueNotifier(false);

  void selectObject(String? id) {
    if (selectedObjectId != id) {
      selectedObjectId = id;
      notifyListeners();
    }
  }

  final List<WorkspaceCommand> _undoStack = [];
  final List<WorkspaceCommand> _redoStack = [];

  /// Live ink repaints independently from workspace UI.
  final ValueNotifier<SlideStroke?> activeStroke = ValueNotifier(null);

  bool get hasSlides => slides.isNotEmpty;
  WorkspaceSlide get currentSlide =>
      slides[currentIndex.clamp(0, slides.length - 1)];
  int get totalSlides => slides.length;
  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  Future<void> load() async {
    final synchronousCachedSlides = _repository.getCachedSlidesSync(stationId);
    if (synchronousCachedSlides.isNotEmpty) {
      final filtered = filterSubtitle != null
          ? synchronousCachedSlides.where((s) => s.subtitle == filterSubtitle).toList()
          : synchronousCachedSlides;
      slides = filtered;
      currentIndex = min(currentIndex, slides.length - 1);
      isLoading = false;
      notifyListeners();
      unawaited(_preloadSlideImages());
      unawaited(_refreshSlidesInBackground());
      _processPendingUploadTasks();
      return;
    }

    isLoading = true;
    notifyListeners();

    final cachedSlides = await _repository.getCachedSlides(stationId);
    if (cachedSlides.isNotEmpty) {
      final filtered = filterSubtitle != null
          ? cachedSlides.where((s) => s.subtitle == filterSubtitle).toList()
          : cachedSlides;
      slides = filtered;
      currentIndex = min(currentIndex, slides.length - 1);
      await _preloadSlideImages();
      isLoading = false;
      notifyListeners();
      unawaited(_refreshSlidesInBackground());
      _processPendingUploadTasks();
      return;
    }

    final rawSlides = await _repository.getSlides(stationId);
    final filtered = filterSubtitle != null
        ? rawSlides.where((s) => s.subtitle == filterSubtitle).toList()
        : rawSlides;
    slides = filtered;
    currentIndex = slides.isEmpty ? 0 : min(currentIndex, slides.length - 1);
    await _preloadSlideImages();
    isLoading = false;
    notifyListeners();
    _processPendingUploadTasks();
  }

  Future<void> _preloadSlideImages([List<WorkspaceSlide>? source]) async {
    if (kIsWeb) return;
    final urls = (source ?? slides)
        .map((s) => s.imageAsset.trim())
        .where((url) => url.startsWith('http'))
        .toList();
    if (urls.isNotEmpty) {
      await ImageCacheService().preloadUrls(urls);
    }
  }

  /// Clears the entire cache for the current station (images, audios, slides)
  /// then re-downloads everything fresh. Shows [isRefreshing] during the process.
  Future<void> forceRefreshCache() async {
    final id = stationId;
    if (id == null || id.trim().isEmpty) return;
    if (isRefreshing) return;

    isRefreshing = true;
    notifyListeners();

    try {
      // 1. Collect URLs to clear
      final imageUrls = slides
          .map((s) => s.imageAsset.trim())
          .where((u) => u.startsWith('http'))
          .toList();
      final audioUrls = slides
          .map((s) => s.audioUrl.trim())
          .where((u) => u.startsWith('http'))
          .toList();

      // 2. Clear caches
      await ImageCacheService().clearCacheForUrls(imageUrls);
      await AudioCacheService().clearCacheForUrls(audioUrls);
      await _repository.clearStationCache(id);

      // 3. Fetch fresh slides from server
      final freshSlides = await _repository.refreshSlides(id)
          .timeout(const Duration(seconds: 30));
      final filtered = filterSubtitle != null
          ? freshSlides.where((s) => s.subtitle == filterSubtitle).toList()
          : freshSlides;

      // 4. Re-download all images
      await _preloadSlideImages(filtered);

      final activeSlideId = hasSlides ? currentSlide.id : null;
      slides = filtered;
      if (activeSlideId != null) {
        final idx = slides.indexWhere((s) => s.id == activeSlideId);
        currentIndex = idx >= 0 ? idx : min(currentIndex, slides.length - 1);
      } else {
        currentIndex = min(currentIndex, slides.isEmpty ? 0 : slides.length - 1);
      }
    } catch (_) {
      // On error, keep existing slides
    } finally {
      isRefreshing = false;
      notifyListeners();
    }
  }

  Future<void> _refreshSlidesInBackground() async {
    try {
      final freshSlides = await _repository.refreshSlides(stationId).timeout(const Duration(seconds: 5));
      if (freshSlides.isEmpty) return;
      final activeSlideId = hasSlides ? currentSlide.id : null;

      final mergedSlides = freshSlides.map((fresh) {
        if (_dirtySlideIds.contains(fresh.id)) {
          final localIndex = slides.indexWhere((s) => s.id == fresh.id);
          if (localIndex != -1) {
            return fresh.copyWith(
              strokes: slides[localIndex].strokes,
              examStrokes: slides[localIndex].examStrokes,
            );
          }
        }
        return fresh;
      }).toList()
        ..sort((a, b) {
            final cmpSubtitle = a.subtitleIndex.compareTo(b.subtitleIndex);
            if (cmpSubtitle != 0) return cmpSubtitle;
            final cmpSubtitleSlide =
                a.subtitleSlideIndex.compareTo(b.subtitleSlideIndex);
            if (cmpSubtitleSlide != 0) return cmpSubtitleSlide;
            return a.index.compareTo(b.index);
          });

      final filtered = filterSubtitle != null
          ? mergedSlides.where((s) => s.subtitle == filterSubtitle).toList()
          : mergedSlides;
      await _preloadSlideImages(filtered);
      slides = filtered;
      if (activeSlideId != null) {
        final refreshedIndex =
            slides.indexWhere((slide) => slide.id == activeSlideId);
        currentIndex = refreshedIndex >= 0
            ? refreshedIndex
            : min(currentIndex, slides.length - 1);
      } else {
        currentIndex = min(currentIndex, slides.length - 1);
      }
      notifyListeners();
    } catch (_) {}
  }

  void selectTool(WorkspaceTool tool) {
    final nextTool = selectedTool == tool ? WorkspaceTool.pan : tool;
    selectedTool = nextTool;
    strokeWidth = _widthFor(nextTool);
    notifyListeners();
  }

  void setStrokeWidth(double value) {
    strokeWidth = value.clamp(1, 32).toDouble();
    if (_toolsWithSavedWidth.contains(selectedTool)) {
      final tool = selectedTool;
      final width = strokeWidth;
      _savedToolWidths[tool] = width;
      unawaited(SharedPreferences.getInstance()
          .then((prefs) =>
              prefs.setDouble('$_toolWidthKeyPrefix${tool.name}', width))
          .catchError((_) => false));
    }
    notifyListeners();
  }

  void selectColor(Color color) {
    selectedColor = color;
    notifyListeners();
  }

  void toggleStudyMode() {
    isStudyMode = !isStudyMode;
    notifyListeners();
  }

  void setZoom(double value) {
    zoom = value.clamp(0.1, 12.0);
    notifyListeners();
  }

  void previousSlide() {
    if (slides.isEmpty || currentIndex == 0) return;
    _flushPendingSaves();
    selectedObjectId = null;
    currentIndex--;
    _clearHistory();
    notifyListeners();
  }

  void nextSlide() {
    if (slides.isEmpty || currentIndex >= slides.length - 1) return;
    _flushPendingSaves();
    selectedObjectId = null;
    currentIndex++;
    _clearHistory();
    notifyListeners();
  }

  void goToSlide(int index, {bool clearHistory = true}) {
    if (index < 0 || index >= slides.length) return;
    _flushPendingSaves();
    selectedObjectId = null;
    currentIndex = index;
    if (clearHistory) {
      _clearHistory();
    }
    notifyListeners();
  }

  Future<void> addSlide({
    required String title,
    required String subtitle,
    required List<WorkspaceQuestion> questions,
    String? imagePath,
    Uint8List? imageBytes,
    String? imageFileName,
    String? imageContentType,
    String? audioPath,
  }) async {
    final id = stationId;
    if (id == null || id.trim().isEmpty) return;
    final slide = await _repository.createSlide(
      stationId: id,
      title: title,
      subtitle: subtitle,
      questions: questions,
      imagePath: imagePath,
      imageBytes: imageBytes,
      imageFileName: imageFileName,
      imageContentType: imageContentType,
      audioPath: audioPath,
    );
    slides = [...slides, slide];
    currentIndex = slides.length - 1;
    notifyListeners();
  }

  Future<void> addSlideAfter(
    int index, {
    required String title,
    required String subtitle,
    required List<WorkspaceQuestion> questions,
    String? imagePath,
    Uint8List? imageBytes,
    String? imageFileName,
    String? imageContentType,
    String? audioPath,
  }) async {
    final id = stationId;
    if (id == null || id.trim().isEmpty) return;
    if (index < 0 || index >= slides.length) return;

    final slide = await _repository.createSlide(
      stationId: id,
      title: title,
      subtitle: subtitle,
      questions: questions,
      insertAfterSlideIndex: slides[index].index,
      imagePath: imagePath,
      imageBytes: imageBytes,
      imageFileName: imageFileName,
      imageContentType: imageContentType,
      audioPath: audioPath,
    );
    final nextSlides = [...slides]..insert(index + 1, slide);
    slides = _renumber(nextSlides);
    currentIndex = index + 1;
    notifyListeners();
  }

  Future<void> reorderSlides(List<WorkspaceSlide> reorderedSlides) async {
    slides = List.unmodifiable(_renumber(reorderedSlides));
    notifyListeners();
    if (stationId != null && stationId!.isNotEmpty) {
      await _repository.reorderSlides(stationId!, slides);
      await load();
    }
  }

  Future<void> updateSlide({
    required String slideId,
    required String title,
    required String subtitle,
    required List<WorkspaceQuestion> questions,
    String? imagePath,
    Uint8List? imageBytes,
    String? imageFileName,
    String? imageContentType,
    String? audioPath,
  }) async {
    final index = slides.indexWhere((slide) => slide.id == slideId);
    if (index < 0) return;
    final previous = slides[index];
    final updated = await _repository.updateSlide(
      slideId: slideId,
      title: title,
      subtitle: subtitle,
      questions: questions,
      imagePath: imagePath,
      imageBytes: imageBytes,
      imageFileName: imageFileName,
      imageContentType: imageContentType,
      audioPath: audioPath,
    );
    final subtitleChanged =
        previous.subtitle.trim().toLowerCase() != subtitle.trim().toLowerCase();
    if (subtitleChanged) {
      final nextSlides = [...slides]..removeAt(index);
      final newKey = subtitle.trim().toLowerCase();
      final destination = nextSlides.lastIndexWhere(
        (slide) => slide.subtitle.trim().toLowerCase() == newKey,
      );
      nextSlides.insert(destination < 0 ? nextSlides.length : destination + 1,
          updated.copyWith(strokes: previous.strokes));
      slides = _renumber(nextSlides);
      currentIndex = slides.indexWhere((slide) => slide.id == slideId);
      await _persistOrder();
    } else {
      slides = [
        for (var i = 0; i < slides.length; i++)
          i == index ? updated.copyWith(strokes: slides[i].strokes) : slides[i],
      ];
    }
    notifyListeners();
  }

  Future<void> duplicateSlideAt(int index) async {
    if (index < 0 || index >= slides.length) return;
    final duplicated = await _repository.duplicateSlide(slides[index]);
    final nextSlides = [...slides]..insert(index + 1, duplicated);
    slides = _renumber(nextSlides);
    currentIndex = index + 1;
    notifyListeners();
  }

  Future<void> addBlankSlideAfter(int index) async {
    final id = stationId;
    if (id == null || id.trim().isEmpty) return;
    final preceding = index >= 0 && index < slides.length ? slides[index] : null;
    final blank = await _repository.createBlankSlide(
      stationId: id,
      insertAfterSlideIndex: preceding?.index,
      subtitle: preceding?.subtitle ?? (filterSubtitle ?? ''),
    );
    final insertAt = slides.isEmpty ? 0 : (index + 1).clamp(0, slides.length);
    final nextSlides = [...slides]..insert(insertAt, blank);
    slides = _renumber(nextSlides);
    currentIndex = insertAt;
    notifyListeners();
  }

  Future<void> deleteSlideAt(int index) async {
    if (index < 0 || index >= slides.length) return;
    final slideId = slides[index].id;
    await _repository.deleteSlide(slideId);
    final nextSlides = [...slides]..removeAt(index);
    slides = _renumber(nextSlides);
    currentIndex = slides.isEmpty ? 0 : min(index, slides.length - 1);
    _clearHistory();
    notifyListeners();
  }

  Future<void> toggleSlideHidden(int index) async {
    if (index < 0 || index >= slides.length) return;
    final slide = slides[index];
    final updated = await _repository.setSlideHidden(slide.id, !slide.isHidden);
    slides = [
      for (var i = 0; i < slides.length; i++)
        i == index ? updated.copyWith(strokes: slide.strokes) : slides[i],
    ];
    notifyListeners();
  }

  Future<void> moveSlideUp(int index) async {
    if (index <= 0 || index >= slides.length) return;
    final nextSlides = [...slides];
    final slide = nextSlides.removeAt(index);
    nextSlides.insert(index - 1, slide);
    slides = _renumber(nextSlides);
    currentIndex = index - 1;
    await _persistOrder();
    notifyListeners();
  }

  Future<void> moveSlideDown(int index) async {
    if (index < 0 || index >= slides.length - 1) return;
    final nextSlides = [...slides];
    final slide = nextSlides.removeAt(index);
    nextSlides.insert(index + 1, slide);
    slides = _renumber(nextSlides);
    currentIndex = index + 1;
    await _persistOrder();
    notifyListeners();
  }

  void startStroke(Offset point, PointerDeviceKind kind,
      {double pressure = 1, int? audioTimeMs}) {
    if (!_isDrawingTool) return;
    activeStroke.value = SlideStroke(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      points: [
        StrokePoint(
            x: point.dx, y: point.dy, pressure: pressure <= 0 ? 1 : pressure)
      ],
      colorValue: _effectiveColor.toARGB32(),
      width: strokeWidth,
      opacity: selectedTool == WorkspaceTool.highlighter ? .25 : 1,
      tool: selectedTool,
      createdAtMillis: DateTime.now().millisecondsSinceEpoch,
      audioTimeMs: audioTimeMs,
    );
  }

  void appendStrokePoint(Offset point, double pressure) {
    final stroke = activeStroke.value;
    if (stroke == null) return;
    final last = stroke.points.last;
    final dx = point.dx - last.x;
    final dy = point.dy - last.y;
    final minimumDistance = (stroke.width * .12).clamp(.45, 2.0);
    if (dx * dx + dy * dy < minimumDistance * minimumDistance) return;
    activeStroke.value = stroke.copyWith(
      points: [
        ...stroke.points,
        StrokePoint(
            x: point.dx, y: point.dy, pressure: pressure <= 0 ? 1 : pressure),
      ],
    );
  }

  /// Drops the stroke in progress without saving it.
  void cancelStroke() {
    activeStroke.value = null;
  }

  Future<void> endStroke() async {
    final stroke = activeStroke.value;
    if (stroke == null) return;

    if (stroke.points.isEmpty) {
      activeStroke.value = null;
      return;
    }

    final isExam = !isStudyMode;
    final currentStrokes =
        isExam ? currentSlide.examStrokes : currentSlide.strokes;

    if (stroke.tool == WorkspaceTool.eraser) {
      activeStroke.value = null;
      final List<MapEntry<int, WorkspaceObject>> toDelete = [];
      for (int i = 0; i < currentStrokes.length; i++) {
        final existing = currentStrokes[i];
        if (existing is SlideStroke && _strokeTouchesEraser(existing, stroke)) {
          toDelete.add(MapEntry(i, existing));
        }
      }
      if (toDelete.isNotEmpty) {
        final command = DeleteMultipleObjectsCommand(
          controller: this,
          slideId: currentSlide.id,
          isExam: isExam,
          objectsWithIndices: toDelete,
        );
        executeCommand(command);
      }
      return;
    }

    final command = InsertObjectCommand(
      controller: this,
      slideId: currentSlide.id,
      isExam: isExam,
      object: stroke,
    );
    executeCommand(command);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (activeStroke.value?.id == stroke.id) {
        activeStroke.value = null;
      }
    });
  }

  bool _strokeTouchesEraser(SlideStroke stroke, SlideStroke eraser) {
    final radius = eraser.width / 2 + stroke.width / 2 + 4;
    final radiusSquared = radius * radius;
    for (final eraserPoint in eraser.points) {
      for (final point in stroke.points) {
        final dx = eraserPoint.x - point.x;
        final dy = eraserPoint.y - point.y;
        if (dx * dx + dy * dy <= radiusSquared) return true;
      }
    }
    return false;
  }

  void executeCommand(WorkspaceCommand command) {
    final commandSlideId = command.slideId;
    final res = command.execute();
    if (res is Future) {
      res.then((_) {
        _undoStack.add(command);
        _redoStack.clear();
        notifyListeners();
        scheduleSave(commandSlideId);
      });
    } else {
      _undoStack.add(command);
      _redoStack.clear();
      notifyListeners();
      scheduleSave(commandSlideId);
    }
  }

  void undo() {
    if (_undoStack.isEmpty) return;
    final cmd = _undoStack.removeLast();
    cmd.undo();
    _redoStack.add(cmd);
    notifyListeners();
    scheduleSave(cmd.slideId);
  }

  void redo() {
    if (_redoStack.isEmpty) return;
    final cmd = _redoStack.removeLast();
    cmd.execute();
    _undoStack.add(cmd);
    notifyListeners();
    scheduleSave(cmd.slideId);
  }

  static const double _slideCanvasWidth = 1100.0;
  static const double _slideCanvasHeight = 825.0;

  static final Map<String, Uint8List> localImageCache = {};

  Timer? _saveDebounceTimer;
  final Set<String> _dirtySlideIds = {};

  Future<String> _saveBytesToLocalFile(String tempId, Uint8List bytes) async {
    if (kIsWeb) return tempId;
    final docDir = await getApplicationDocumentsDirectory();
    final uploadsDir = Directory('${docDir.path}/workspace_uploads');
    if (!await uploadsDir.exists()) {
      await uploadsDir.create(recursive: true);
    }
    final file = File('${uploadsDir.path}/$tempId.png');
    await file.writeAsBytes(bytes);
    return file.path;
  }

  Future<void> _addPendingUploadTask(String taskId, String slideId,
      String localPath, String fileName, bool isExam) async {
    if (kIsWeb) return;
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList('pending_workspace_uploads') ?? [];
    rawList.add(jsonEncode({
      'taskId': taskId,
      'slideId': slideId,
      'localPath': localPath,
      'fileName': fileName,
      'isExam': isExam,
    }));
    await prefs.setStringList('pending_workspace_uploads', rawList);
  }

  Future<void> _removePendingUploadTask(String taskId) async {
    if (kIsWeb) return;
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList('pending_workspace_uploads') ?? [];
    final updated = rawList.where((raw) {
      final task = jsonDecode(raw) as Map<String, dynamic>;
      return task['taskId'] != taskId;
    }).toList();
    await prefs.setStringList('pending_workspace_uploads', updated);
  }

  Future<void> _processPendingUploadTasks() async {
    if (kIsWeb) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawList = prefs.getStringList('pending_workspace_uploads') ?? [];
      for (final raw in rawList) {
        try {
          final task = jsonDecode(raw) as Map<String, dynamic>;
          final String taskId = task['taskId'] as String;
          final String slideId = task['slideId'] as String;
          final String localPath = task['localPath'] as String;
          final String fileName = task['fileName'] as String;
          final bool isExam = task['isExam'] as bool;

          final file = File(localPath);
          if (await file.exists()) {
            final bytes = await file.readAsBytes();
            localImageCache[localPath] = bytes;
            _uploadImageInBackground(
                slideId, taskId, localPath, bytes, fileName, isExam);
          } else {
            await _removePendingUploadTask(taskId);
          }
        } catch (e) {
          debugPrint('Error restoring pending upload task: $e');
        }
      }
    } catch (_) {}
  }

  Future<void> _uploadImageInBackground(String slideId, String objectId,
      String? localPath, Uint8List bytes, String fileName, bool isExam) async {
    try {
      final url = await _repository.uploadWorkspaceImage(bytes, fileName);
      if (url != null) {
        final cachedPath = await ImageCacheService().saveBytesForUrl(url, bytes);

        final slideIndex = slides.indexWhere((s) => s.id == slideId);
        if (slideIndex != -1) {
          final slide = slides[slideIndex];
          final objects = isExam ? slide.examStrokes : slide.strokes;
          final updatedObjects = objects.map((obj) {
            if (obj is ImageObject && obj.id == objectId) {
              return obj.copyWith(
                imageUrl: url,
                localPath: cachedPath ?? localPath ?? obj.localPath,
                storagePath: 'student-workspace/$objectId',
                state: ImageState.uploaded,
              );
            }
            return obj;
          }).toList();

          slides[slideIndex] = isExam
              ? slide.copyWith(examStrokes: updatedObjects)
              : slide.copyWith(strokes: updatedObjects);

          await _removePendingUploadTask(objectId);
          notifyListeners();

          await _repository.saveSlideStrokes(
            slideId,
            isExam
                ? slides[slideIndex].examStrokes
                : slides[slideIndex].strokes,
            isExamMode: isExam,
          );
        }
      } else {
        _markUploadFailed(slideId, objectId, isExam);
      }
    } catch (e) {
      debugPrint('Background upload error: $e');
      _markUploadFailed(slideId, objectId, isExam);
    }
  }

  void _markUploadFailed(String slideId, String tempId, bool isExam) {
    mutateObject(slideId, tempId, isExam, (obj) {
      if (obj is ImageObject) {
        return obj.copyWith(state: ImageState.uploadFailed);
      }
      return obj;
    });
  }

  void mutateObject(String slideId, String objectId, bool isExam,
      WorkspaceObject Function(WorkspaceObject) mutator) {
    final slideIndex = slides.indexWhere((s) => s.id == slideId);
    if (slideIndex != -1) {
      final slide = slides[slideIndex];
      final objects = isExam ? slide.examStrokes : slide.strokes;
      final updated = objects
          .map((obj) => obj.id == objectId ? mutator(obj) : obj)
          .toList();
      slides[slideIndex] = isExam
          ? slide.copyWith(examStrokes: updated)
          : slide.copyWith(strokes: updated);
      notifyListeners();
    }
  }

  void insertObjectToSlide(
      String slideId, WorkspaceObject object, int? index, bool isExam) {
    final slideIndex = slides.indexWhere((s) => s.id == slideId);
    if (slideIndex != -1) {
      final slide = slides[slideIndex];
      final objects = isExam ? slide.examStrokes : slide.strokes;
      final List<WorkspaceObject> updated;
      if (index != null && index >= 0 && index <= objects.length) {
        updated = List<WorkspaceObject>.from(objects)..insert(index, object);
      } else {
        updated = [...objects, object];
      }
      slides[slideIndex] = isExam
          ? slide.copyWith(examStrokes: updated)
          : slide.copyWith(strokes: updated);
      notifyListeners();
    }
  }

  void removeObjectFromSlide(String slideId, String objectId, bool isExam) {
    final slideIndex = slides.indexWhere((s) => s.id == slideId);
    if (slideIndex != -1) {
      final slide = slides[slideIndex];
      final objects = isExam ? slide.examStrokes : slide.strokes;
      final updated = objects.where((obj) => obj.id != objectId).toList();
      slides[slideIndex] = isExam
          ? slide.copyWith(examStrokes: updated)
          : slide.copyWith(strokes: updated);
      notifyListeners();
    }
  }

  void triggerUploadForObject(
      String slideId, ImageObject obj, bool isExam) async {
    final tempPath = obj.localPath;
    if (tempPath != null) {
      Uint8List? bytes = localImageCache[tempPath];
      if (bytes == null) {
        final file = File(tempPath);
        if (await file.exists()) {
          bytes = await file.readAsBytes();
          localImageCache[tempPath] = bytes;
        }
      }
      if (bytes != null) {
        await _addPendingUploadTask(
            obj.id,
            slideId,
            tempPath,
            'workspace_image_${DateTime.now().millisecondsSinceEpoch}.png',
            isExam);
        mutateObject(slideId, obj.id, isExam,
            (o) => (o as ImageObject).copyWith(state: ImageState.uploading));
        _uploadImageInBackground(
            slideId,
            obj.id,
            tempPath,
            bytes,
            'workspace_image_${DateTime.now().millisecondsSinceEpoch}.png',
            isExam);
      }
    }
  }

  void retryUpload(
      String slideId, String tempId, bool isExam, String fileName) async {
    final slideIndex = slides.indexWhere((s) => s.id == slideId);
    if (slideIndex == -1) return;
    final slide = slides[slideIndex];
    final objects = isExam ? slide.examStrokes : slide.strokes;
    final objIdx = objects.indexWhere((o) => o.id == tempId);
    if (objIdx == -1) return;
    final obj = objects[objIdx] as ImageObject;
    final tempPath = obj.localPath;
    if (tempPath == null) return;

    Uint8List? bytes = localImageCache[tempPath];
    if (bytes == null) {
      final file = File(tempPath);
      if (await file.exists()) {
        bytes = await file.readAsBytes();
        localImageCache[tempPath] = bytes;
      }
    }
    if (bytes == null) return;

    mutateObject(slideId, tempId, isExam,
        (o) => (o as ImageObject).copyWith(state: ImageState.uploading));
    _uploadImageInBackground(
        slideId, tempId, tempPath, bytes, fileName, isExam);
  }

  Future<String?> addImageObject(
    Uint8List bytes,
    String fileName, {
    required double originalWidth,
    required double originalHeight,
    double? customX,
    double? customY,
  }) async {
    if (bytes.lengthInBytes > 3 * 1024 * 1024) {
      return 'Please choose an image smaller than 3 MB.';
    }

    final isExam = !isStudyMode;
    final tempId = 'picked_${DateTime.now().microsecondsSinceEpoch}';
    final localPath = await _saveBytesToLocalFile(tempId, bytes);
    localImageCache[localPath] = bytes;

    const double maxW = _slideCanvasWidth * 0.35;
    const double maxH = _slideCanvasHeight * 0.35;
    double w = originalWidth > 0 ? originalWidth : 300.0;
    double h = originalHeight > 0 ? originalHeight : 300.0;
    final double aspectRatio = w / h;

    if (w > maxW) {
      w = maxW;
      h = w / aspectRatio;
    }
    if (h > maxH) {
      h = maxH;
      w = h * aspectRatio;
    }

    final double x = customX != null
        ? (customX - w / 2).clamp(0.0, _slideCanvasWidth - w)
        : (_slideCanvasWidth - w) / 2;
    final double y = customY != null
        ? (customY - h / 2).clamp(0.0, _slideCanvasHeight - h)
        : (_slideCanvasHeight - h) / 2;

    final imageObj = ImageObject(
      id: tempId,
      localPath: localPath,
      imageUrl: null,
      storagePath: null,
      state: ImageState.local,
      x: x,
      y: y,
      width: w,
      height: h,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );

    final command = InsertObjectCommand(
      controller: this,
      slideId: currentSlide.id,
      isExam: isExam,
      object: imageObj,
    );
    executeCommand(command);

    triggerUploadForObject(currentSlide.id, imageObj, isExam);
    selectObject(imageObj.id);

    return null;
  }

  void updateWorkspaceObject(WorkspaceObject obj) {
    mutateObject(currentSlide.id, obj.id, !isStudyMode, (_) => obj);
    scheduleSave(currentSlide.id);
  }

  void onInteractionFinished(WorkspaceObject updated) {
    final isExam = !isStudyMode;
    final currentStrokes =
        isExam ? currentSlide.examStrokes : currentSlide.strokes;
    final originalIdx = currentStrokes.indexWhere((o) => o.id == updated.id);
    if (originalIdx == -1) return;
    final original = currentStrokes[originalIdx];

    if (original is ImageObject && updated is ImageObject) {
      if (original.x != updated.x ||
          original.y != updated.y ||
          original.width != updated.width ||
          original.height != updated.height) {
        if (original.width != updated.width ||
            original.height != updated.height) {
          final command = ResizeObjectCommand(
            controller: this,
            slideId: currentSlide.id,
            objectId: updated.id,
            isExam: isExam,
            oldX: original.x,
            oldY: original.y,
            oldW: original.width,
            oldH: original.height,
            newX: updated.x,
            newY: updated.y,
            newW: updated.width,
            newH: updated.height,
          );
          executeCommand(command);
        } else {
          final command = MoveObjectCommand(
            controller: this,
            slideId: currentSlide.id,
            objectId: updated.id,
            isExam: isExam,
            oldX: original.x,
            oldY: original.y,
            newX: updated.x,
            newY: updated.y,
          );
          executeCommand(command);
        }
      }
    }
  }

  void bringToFront(String id) {
    final isExam = !isStudyMode;
    final currentStrokes =
        isExam ? currentSlide.examStrokes : currentSlide.strokes;
    final objIdx = currentStrokes.indexWhere((o) => o.id == id);
    if (objIdx == -1) return;
    final obj = currentStrokes[objIdx];
    if (obj is! ImageObject) return;

    var maxZ = 0;
    for (final o in currentStrokes) {
      if (o is ImageObject && o.zIndex > maxZ) {
        maxZ = o.zIndex;
      }
    }

    final command = ArrangeLayerCommand(
      controller: this,
      slideId: currentSlide.id,
      objectId: id,
      isExam: isExam,
      oldZIndex: obj.zIndex,
      newZIndex: maxZ + 1,
    );
    executeCommand(command);
  }

  void sendToBack(String id) {
    final isExam = !isStudyMode;
    final currentStrokes =
        isExam ? currentSlide.examStrokes : currentSlide.strokes;
    final objIdx = currentStrokes.indexWhere((o) => o.id == id);
    if (objIdx == -1) return;
    final obj = currentStrokes[objIdx];
    if (obj is! ImageObject) return;

    var minZ = 0;
    for (final o in currentStrokes) {
      if (o is ImageObject && o.zIndex < minZ) {
        minZ = o.zIndex;
      }
    }

    final command = ArrangeLayerCommand(
      controller: this,
      slideId: currentSlide.id,
      objectId: id,
      isExam: isExam,
      oldZIndex: obj.zIndex,
      newZIndex: minZ - 1,
    );
    executeCommand(command);
  }

  void lockWorkspaceObject(String id, bool locked) {
    final isExam = !isStudyMode;
    final currentStrokes =
        isExam ? currentSlide.examStrokes : currentSlide.strokes;
    final objIdx = currentStrokes.indexWhere((o) => o.id == id);
    if (objIdx == -1) return;
    final obj = currentStrokes[objIdx];
    if (obj is! ImageObject) return;

    final command = LockObjectCommand(
      controller: this,
      slideId: currentSlide.id,
      objectId: id,
      isExam: isExam,
      oldLocked: obj.locked,
      newLocked: locked,
    );
    executeCommand(command);
  }

  void duplicateWorkspaceObject(String id) {
    final isExam = !isStudyMode;
    final currentStrokes =
        isExam ? currentSlide.examStrokes : currentSlide.strokes;
    final objIdx = currentStrokes.indexWhere((o) => o.id == id);
    if (objIdx == -1) return;
    final obj = currentStrokes[objIdx];

    final command = DuplicateObjectCommand(
      controller: this,
      slideId: currentSlide.id,
      isExam: isExam,
      original: obj,
    );
    executeCommand(command);
  }

  void copyImage(ImageObject image) {
    clipboardImage = image;
    notifyListeners();
  }

  void pasteImage({double? targetX, double? targetY}) {
    if (clipboardImage == null) return;
    final isExam = !isStudyMode;
    final command = DuplicateObjectCommand(
      controller: this,
      slideId: currentSlide.id,
      isExam: isExam,
      original: clipboardImage!,
      customX: targetX,
      customY: targetY,
    );
    executeCommand(command);
    selectObject(command.duplicate.id);
  }

  void deleteWorkspaceObject(String id) async {
    final isExam = !isStudyMode;
    final currentStrokes =
        isExam ? currentSlide.examStrokes : currentSlide.strokes;
    final objIdx = currentStrokes.indexWhere((o) => o.id == id);
    if (objIdx == -1) return;
    final obj = currentStrokes[objIdx];

    final command = DeleteObjectCommand(
      controller: this,
      slideId: currentSlide.id,
      isExam: isExam,
      object: obj,
      index: objIdx,
    );
    executeCommand(command);

    if (obj is ImageObject) {
      final url = obj.imageUrl;
      if (url != null) {
        try {
          await _repository.deleteWorkspaceImage(url);
        } catch (e) {
          debugPrint('Error deleting workspace image from storage: $e');
        }
      }
      final tempId = obj.localPath;
      if (tempId != null) {
        localImageCache.remove(tempId);
      }
    }
  }

  void scheduleSave(String slideId) {
    _dirtySlideIds.add(slideId);
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = Timer(const Duration(seconds: 2), () {
      _flushPendingSaves();
    });
  }

  Future<void> flushPendingSaves() async {
    await _flushPendingSaves();
  }

  Future<void> _flushPendingSaves() async {
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = null;
    if (_dirtySlideIds.isEmpty) return;

    final idsToSave = Set<String>.from(_dirtySlideIds);
    _dirtySlideIds.clear();

    final isExam = !isStudyMode;
    for (final slideId in idsToSave) {
      final slideIdx = slides.indexWhere((s) => s.id == slideId);
      if (slideIdx != -1) {
        final slide = slides[slideIdx];
        await _repository.saveSlideStrokes(
          slide.id,
          isExam ? slide.examStrokes : slide.strokes,
          isExamMode: isExam,
        );
      }
    }
  }

  bool get _isDrawingTool =>
      selectedTool == WorkspaceTool.pen ||
      selectedTool == WorkspaceTool.highlighter ||
      selectedTool == WorkspaceTool.eraser;

  Color get _effectiveColor =>
      selectedTool == WorkspaceTool.eraser ? Colors.white : selectedColor;

  void _clearHistory() {
    _undoStack.clear();
    _redoStack.clear();
    activeStroke.value = null;
  }

  List<WorkspaceSlide> _renumber(List<WorkspaceSlide> value) => [
        for (var i = 0; i < value.length; i++) value[i].copyWith(index: i + 1),
      ];

  Future<void> _persistOrder() async {
    final id = stationId;
    if (id == null || id.trim().isEmpty || slides.isEmpty) return;
    await _repository.reorderSlides(id, slides);
  }

  @override
  void dispose() {
    _disposed = true;
    _flushPendingSaves();
    activeStroke.dispose();
    super.dispose();
  }
}
