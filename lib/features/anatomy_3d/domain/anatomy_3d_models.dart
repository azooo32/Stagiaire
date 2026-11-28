import 'dart:ui';

/// One 3D model in the library (table `anatomy_models`).
class AnatomyModel {
  const AnatomyModel({
    required this.id,
    required this.slug,
    required this.title,
    required this.version,
    required this.glbPath,
    required this.meta,
    required this.attribution,
    this.sizeBytes,
    this.triangles,
    this.updatedAt,
  });

  final String id;
  final String slug;
  final Map<String, String> title;
  final int version;

  /// Object path inside the `anatomy-models` bucket.
  final String glbPath;
  final Map<String, dynamic> meta;
  final String attribution;
  final int? sizeBytes;
  final int? triangles;
  final String? updatedAt;

  /// Stable key of the model bytes: a new version always means a new key.
  String get cacheKey => '$slug@$version';

  String titleFor(String lang) => title[lang] ?? title['en'] ?? title['ar'] ?? slug;

  factory AnatomyModel.fromJson(Map<String, dynamic> j) => AnatomyModel(
        id: '${j['id']}',
        slug: '${j['slug']}',
        title: _stringMap(j['title']),
        version: (j['version'] as num?)?.toInt() ?? 1,
        glbPath: '${j['glb_path'] ?? ''}',
        meta: Map<String, dynamic>.from((j['meta'] as Map?) ?? const {}),
        attribution: '${j['attribution'] ?? ''}',
        sizeBytes: (j['size_bytes'] as num?)?.toInt(),
        triangles: (j['triangles'] as num?)?.toInt(),
        updatedAt: j['updated_at'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'slug': slug,
        'title': title,
        'version': version,
        'glb_path': glbPath,
        'meta': meta,
        'attribution': attribution,
        'size_bytes': sizeBytes,
        'triangles': triangles,
        'updated_at': updatedAt,
      };
}

/// A box placed by the teacher on a PDF page (table `pdf_3d_widgets`).
///
/// [rect] is in PDF points with the origin at the top-left of the page — the
/// same space as the page canvas (`_pageCanvasKeys`) in PdfWorkspaceScreen.
class Pdf3DWidget {
  const Pdf3DWidget({
    required this.id,
    required this.pdfId,
    required this.stationId,
    required this.pageNumber,
    required this.rect,
    required this.modelId,
    required this.config,
    required this.title,
    this.model,
    this.imageUrl,
    this.defaultMode = '2d',
    this.sortOrder = 0,
    this.updatedAt,
  });

  final String id;
  final String pdfId;
  final String stationId;
  final int pageNumber;
  final Rect rect;
  final String modelId;
  final AnatomyModel? model;
  final String? imageUrl;
  final String defaultMode;
  final Map<String, String> title;
  final Map<String, dynamic> config;
  final int sortOrder;
  final String? updatedAt;

  String titleFor(String lang) {
    final t = title[lang] ?? title['ar'] ?? title['en'];
    if (t != null && t.isNotEmpty) return t;
    return model?.titleFor(lang) ?? '3D';
  }

  factory Pdf3DWidget.fromJson(Map<String, dynamic> j) {
    final m = j['anatomy_models'] ?? j['model'];
    return Pdf3DWidget(
      id: '${j['id']}',
      pdfId: '${j['pdf_id']}',
      stationId: '${j['station_id'] ?? ''}',
      pageNumber: (j['page_number'] as num?)?.toInt() ?? 1,
      rect: Rect.fromLTWH(
        (j['x'] as num?)?.toDouble() ?? 0,
        (j['y'] as num?)?.toDouble() ?? 0,
        (j['w'] as num?)?.toDouble() ?? 100,
        (j['h'] as num?)?.toDouble() ?? 100,
      ),
      modelId: '${j['model_id']}',
      model: m is Map ? AnatomyModel.fromJson(Map<String, dynamic>.from(m)) : null,
      imageUrl: j['image_url'] as String?,
      defaultMode: '${j['default_mode'] ?? '2d'}',
      title: _stringMap(j['title']),
      config: Map<String, dynamic>.from((j['config'] as Map?) ?? const {}),
      sortOrder: (j['sort_order'] as num?)?.toInt() ?? 0,
      updatedAt: j['updated_at'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'pdf_id': pdfId,
        'station_id': stationId,
        'page_number': pageNumber,
        'x': rect.left,
        'y': rect.top,
        'w': rect.width,
        'h': rect.height,
        'model_id': modelId,
        'model': model?.toJson(),
        'image_url': imageUrl,
        'default_mode': defaultMode,
        'title': title,
        'config': config,
        'sort_order': sortOrder,
        'updated_at': updatedAt,
      };
}

Map<String, String> _stringMap(dynamic v) {
  if (v is Map) {
    return {
      for (final e in v.entries)
        if (e.value != null) '${e.key}': '${e.value}',
    };
  }
  return const {};
}
