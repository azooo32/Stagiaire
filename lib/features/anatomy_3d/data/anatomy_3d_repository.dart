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
          .where((w) => w.model != null && (w.model!.meta['format'] ?? 1) == 1)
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
}

/// Model bytes: memory → bundled asset → disk cache → download (versioned,
/// immutable paths, so a cached file never needs revalidation).
class AnatomyModelCache {
  AnatomyModelCache._();
  static final AnatomyModelCache instance = AnatomyModelCache._();

  static const bucket = 'anatomy-models';
  final Map<String, Uint8List> _memory = {};
  final Map<String, Future<Uint8List>> _inFlight = {};

  Future<Uint8List> load(AnatomyModel m) {
    final key = m.cacheKey;
    final mem = _memory[key];
    if (mem != null) return Future.value(mem);
    return _inFlight[key] ??= _load(m).whenComplete(() => _inFlight.remove(key));
  }

  /// Download in the background so opening the box later is instant.
  void prefetch(AnatomyModel m) {
    if (_memory.containsKey(m.cacheKey)) return;
    unawaited(load(m).then((_) {}, onError: (_) {}));
  }

  Future<Uint8List> _load(AnatomyModel m) async {
    // 1. Shipped inside the app (first models; zero egress, works offline).
    try {
      final data = await rootBundle.load('assets/anatomy_models/${m.slug}/v${m.version}.glb');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      return _keep(m, bytes);
    } catch (_) {}

    // 2. Disk cache.
    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/anatomy_models/${m.slug}/v${m.version}.glb');
    if (await file.exists()) {
      final bytes = await file.readAsBytes();
      if (bytes.length > 12) return _keep(m, bytes);
    }

    // 3. Download from Supabase Storage (public bucket).
    final url = Supabase.instance.client.storage.from(bucket).getPublicUrl(m.glbPath);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.getUrl(Uri.parse(url));
      final res = await req.close().timeout(const Duration(seconds: 60));
      if (res.statusCode != 200) {
        throw HttpException('model download failed (${res.statusCode})', uri: Uri.parse(url));
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in res) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.part');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
      return _keep(m, bytes);
    } finally {
      client.close(force: true);
    }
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
