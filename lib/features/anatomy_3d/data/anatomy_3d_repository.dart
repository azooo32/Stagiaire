import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/anatomy_3d_models.dart';

/// Reads the 3D boxes of a PDF from Supabase, with a JSON copy next to the
/// PDF page cache so they also show offline.
class Anatomy3DRepository {
  Anatomy3DRepository({SupabaseClient? client}) : _client = client;

  final SupabaseClient? _client;
  SupabaseClient get _db => _client ?? Supabase.instance.client;

  static const _cacheFileName = 'anatomy_widgets_v1.json';

  /// Returns null when the request FAILED (offline, tables not created yet...),
  /// so callers keep the cached boxes instead of deleting them.
  Future<List<Pdf3DWidget>?> fetchWidgets(String pdfId) async {
    try {
      final rows = await _db
          .from('pdf_3d_widgets')
          .select('*, anatomy_models(*)')
          .eq('pdf_id', pdfId)
          .eq('is_active', true)
          .order('page_number', ascending: true)
          .order('sort_order', ascending: true)
          .timeout(const Duration(seconds: 15));
      return (rows as List)
          .map((r) => Pdf3DWidget.fromJson(Map<String, dynamic>.from(r as Map)))
          // Format 2 = multi-part models (several bones + tissue layers),
          // shown by viewer v4. Older app builds keep skipping them.
          .where((w) => w.model != null && ((w.model!.meta['format'] ?? 1) as num) <= 2)
          .toList();
    } catch (e) {
      debugPrint('Anatomy3D: fetch widgets failed: $e');
      return null;
    }
  }

  Future<List<Pdf3DWidget>> readCache(String cacheDir) async {
    try {
      final f = File('$cacheDir/$_cacheFileName');
      if (!await f.exists()) return const [];
      final list = jsonDecode(await f.readAsString()) as List;
      return list
          .map((e) => Pdf3DWidget.fromJson(Map<String, dynamic>.from(e as Map)))
          .where((w) => w.model != null)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> writeCache(String cacheDir, List<Pdf3DWidget> widgets) async {
    try {
      await File('$cacheDir/$_cacheFileName')
          .writeAsString(jsonEncode(widgets.map((w) => w.toJson()).toList()));
    } catch (_) {}
  }

  // ── 3D pen strokes (per device) ──────────────────────────────────────────
  static const _paintFileName = 'anatomy_paint_v1.json';

  /// widget id -> strokes drawn on its model with the 3D pen.
  Future<Map<String, List<Map<String, dynamic>>>> readPaint(String cacheDir) async {
    try {
      final f = File('$cacheDir/$_paintFileName');
      if (!await f.exists()) return {};
      final m = jsonDecode(await f.readAsString()) as Map;
      return m.map((k, v) => MapEntry(
            k.toString(),
            (v as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList(),
          ));
    } catch (_) {
      return {};
    }
  }

  Future<void> writePaint(String cacheDir, Map<String, List<Map<String, dynamic>>> paint) async {
    try {
      await File('$cacheDir/$_paintFileName').writeAsString(jsonEncode(paint));
    } catch (_) {}
  }

  // ── Lecture 3D track ─────────────────────────────────────────────────────
  // The 3D part of a recorded lecture (camera, steps, layers, selection,
  // pen strokes) lives in its own table, so old app builds never see these
  // events in pdf_lecture_recordings.pointer_events.

  Future<bool> saveLectureTrack({
    required String recordingId,
    required String pdfId,
    required List<Map<String, dynamic>> events,
  }) async {
    try {
      await _db.from('pdf_3d_lecture_tracks').insert({
        'recording_id': recordingId,
        'pdf_id': pdfId,
        'events': events,
      }).timeout(const Duration(seconds: 30));
      return true;
    } catch (e) {
      debugPrint('Anatomy3D: save lecture track failed: $e');
      return false;
    }
  }

  /// Null when the lecture has no 3D track (or the request failed).
  Future<List<Map<String, dynamic>>?> fetchLectureTrack(String recordingId) async {
    try {
      final row = await _db
          .from('pdf_3d_lecture_tracks')
          .select('events')
          .eq('recording_id', recordingId)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));
      final ev = row?['events'];
      if (ev is! List) return null;
      return ev.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (e) {
      debugPrint('Anatomy3D: fetch lecture track failed: $e');
      return null;
    }
  }
}

/// The model is not on this device yet: the user has to download it first.
class AnatomyModelNotDownloaded implements Exception {
  const AnatomyModelNotDownloaded(this.model);
  final AnatomyModel model;
  @override
  String toString() => 'AnatomyModelNotDownloaded(${model.cacheKey})';
}

/// Model bytes: memory → bundled asset → saved file. Nothing is downloaded
/// without the user asking ([download]); a downloaded model is kept for good
/// in Application Support (not a cache folder, so the OS never purges it),
/// shared by every PDF that uses it. Paths are versioned and immutable.
class AnatomyModelCache {
  AnatomyModelCache._();
  static final AnatomyModelCache instance = AnatomyModelCache._();

  static const bucket = 'anatomy-models';
  final Map<String, Uint8List> _memory = {};
  final Map<String, Future<Uint8List>> _inFlight = {};
  final Map<String, Future<void>> _downloads = {};

  Future<Uint8List> load(AnatomyModel m) {
    final key = m.cacheKey;
    final mem = _memory[key];
    if (mem != null) return Future.value(mem);
    return _inFlight[key] ??= _load(m).whenComplete(() => _inFlight.remove(key));
  }

  /// Read a model that is already on the device into memory so opening the
  /// box is instant. Never downloads.
  void prefetch(AnatomyModel m) {
    if (_memory.containsKey(m.cacheKey)) return;
    unawaited(isLocal(m).then((local) {
      if (local) return load(m).then((_) {});
      return null;
    }).catchError((_) {}));
  }

  /// True when the model can be shown without the network.
  Future<bool> isLocal(AnatomyModel m) async {
    if (_memory.containsKey(m.cacheKey)) return true;
    if (await _bundled(m) != null) return true;
    final f = await _file(m);
    return f.exists();
  }

  Future<ByteData?> _bundled(AnatomyModel m) async {
    try {
      return await rootBundle.load('assets/anatomy_models/${m.slug}/v${m.version}.glb');
    } catch (_) {
      return null;
    }
  }

  static Future<Directory> _slugDir(AnatomyModel m) async {
    final dir = await getApplicationSupportDirectory();
    return Directory('${dir.path}/anatomy_models/${m.slug}');
  }

  static Future<File> _file(AnatomyModel m) async =>
      File('${(await _slugDir(m)).path}/v${m.version}.glb');

  Future<Uint8List> _load(AnatomyModel m) async {
    // 1. Shipped inside the app (first models; zero egress, works offline).
    final data = await _bundled(m);
    if (data != null) {
      return _keep(m, data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    }
    // 2. Downloaded earlier.
    final file = await _file(m);
    if (await file.exists()) {
      final bytes = await file.readAsBytes();
      if (bytes.length > 12) return _keep(m, bytes);
    }
    throw AnatomyModelNotDownloaded(m);
  }

  /// Download the model from Supabase Storage (public bucket) and save it.
  /// [onProgress] gets 0..1 (null when the size is unknown).
  Future<void> download(AnatomyModel m, {void Function(double? progress)? onProgress}) {
    final key = m.cacheKey;
    return _downloads[key] ??=
        _download(m, onProgress).whenComplete(() => _downloads.remove(key));
  }

  Future<void> _download(AnatomyModel m, void Function(double?)? onProgress) async {
    final file = await _file(m);
    final url = Supabase.instance.client.storage.from(bucket).getPublicUrl(m.glbPath);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close().timeout(const Duration(seconds: 60));
      if (res.statusCode != 200) {
        throw HttpException('model download failed (${res.statusCode})', uri: Uri.parse(url));
      }
      final total = res.contentLength > 0 ? res.contentLength : (m.sizeBytes ?? 0);
      final builder = BytesBuilder(copy: false);
      var got = 0;
      await for (final chunk in res.timeout(const Duration(seconds: 60))) {
        builder.add(chunk);
        got += chunk.length;
        onProgress?.call(total > 0 ? (got / total).clamp(0.0, 1.0) : null);
      }
      final bytes = builder.takeBytes();
      if (bytes.length < 12 || String.fromCharCodes(bytes.sublist(0, 4)) != 'glTF') {
        throw const FormatException('downloaded file is not a GLB model');
      }
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.part');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
      _keep(m, bytes);
      await _removeOlderVersions(m);
    } finally {
      client.close(force: true);
    }
  }

  /// A new version replaces the old file of the same model (saves space).
  Future<void> _removeOlderVersions(AnatomyModel m) async {
    try {
      final dir = await _slugDir(m);
      await for (final e in dir.list()) {
        final name = e.uri.pathSegments.isEmpty ? '' : e.uri.pathSegments.last;
        final match = RegExp(r'^v(\d+)\.glb$').firstMatch(name);
        if (e is File && match != null && int.parse(match.group(1)!) < m.version) {
          await e.delete();
        }
      }
    } catch (_) {}
  }

  Uint8List _keep(AnatomyModel m, Uint8List bytes) {
    _memory[m.cacheKey] = bytes;
    // Keep RAM small: only the last 4 models.
    while (_memory.length > 4) {
      _memory.remove(_memory.keys.first);
    }
    return bytes;
  }
}
