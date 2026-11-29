import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// The single three.js WebView of a PDF screen (assets/anatomy_viewer).
///
/// Dart → JS: `viewer.cmd({...})` and `viewer.chunk(key, i, base64)`.
/// JS → Dart: JSON messages on the `AnatomyBridge` channel.
class AnatomyViewerController {
  AnatomyViewerController({required bool dark}) {
    web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      // Transparent: the page paints its own background, except in fullscreen
      // where it has none and the PDF shows through.
      ..setBackgroundColor(Colors.transparent)
      ..addJavaScriptChannel('AnatomyBridge', onMessageReceived: (m) => _onMessage(m.message))
      ..setNavigationDelegate(NavigationDelegate(
        // The viewer is a local file; never navigate anywhere else inside it.
        onNavigationRequest: (req) => req.url.startsWith('file:') || req.url.startsWith('about:')
            ? NavigationDecision.navigate
            : NavigationDecision.prevent,
        onWebResourceError: (e) {
          if (e.isForMainFrame ?? false) {
            _fail('load', e.description);
          }
        },
      ))
      ..loadFlutterAsset('assets/anatomy_viewer/index.html');
    _readyTimeout = Timer(const Duration(seconds: 20), () => _fail('timeout', 'viewer did not start'));
  }

  late final WebViewController web;
  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final _ready = Completer<bool>();
  final Set<String> _sentModels = {};
  Timer? _readyTimeout;
  bool _disposed = false;

  /// false when the device has no WebGL2 (old iOS / old system WebView).
  bool webgl2 = true;

  Stream<Map<String, dynamic>> get events => _events.stream;

  /// Completes with true when the viewer is ready, false when it cannot run.
  Future<bool> get ready => _ready.future;

  void _onMessage(String raw) {
    Map<String, dynamic> msg;
    try {
      msg = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return;
    }
    final type = msg['type'];
    if (type == 'ready') {
      _readyTimeout?.cancel();
      webgl2 = msg['webgl2'] != false;
      if (!_ready.isCompleted) _ready.complete(webgl2);
    } else if (type == 'error') {
      debugPrint('Anatomy3D viewer error: ${msg['code']} ${msg['msg']}');
    }
    if (!_events.isClosed) _events.add(msg);
  }

  void _fail(String code, String message) {
    debugPrint('Anatomy3D viewer failed: $code $message');
    if (!_ready.isCompleted) _ready.complete(false);
    if (!_events.isClosed) _events.add({'type': 'error', 'code': code, 'msg': message});
  }

  Future<void> cmd(Map<String, dynamic> m) async {
    if (_disposed) return;
    final ok = await ready;
    if (!ok || _disposed) return;
    await web.runJavaScript('window.viewer&&viewer.cmd(${jsonEncode(m)})');
  }

  /// Sends the GLB once per WebView (the JS side keeps parsed models).
  Future<void> loadModel({
    required String key,
    required Uint8List bytes,
    required Map<String, dynamic> meta,
    required Map<String, dynamic> config,
    required String widgetId,
    bool wiggle = true,
  }) async {
    final ok = await ready;
    if (!ok || _disposed) return;
    var chunks = 0;
    if (_sentModels.contains(key) && !await _jsHasModel(key)) {
      _sentModels.remove(key); // evicted from the JS cache
    }
    if (!_sentModels.contains(key)) {
      final b64 = base64Encode(bytes);
      const size = 256 * 1024; // base64 chars per JS call
      for (var i = 0; i < b64.length; i += size) {
        final part = b64.substring(i, i + size > b64.length ? b64.length : i + size);
        await web.runJavaScript("viewer.chunk(${jsonEncode(key)},$chunks,'$part')");
        chunks++;
        if (_disposed) return;
      }
      _sentModels.add(key);
    }
    await cmd({
      'cmd': 'load',
      'key': key,
      'chunks': chunks,
      'meta': meta,
      'config': config,
      'widget': widgetId,
      'wiggle': wiggle,
    });
  }

  Future<bool> _jsHasModel(String key) async {
    try {
      final r = await web.runJavaScriptReturningResult(
          'window.viewer&&viewer.hasModel(${jsonEncode(key)})?1:0');
      return r == 1 || r == true || '$r' == '1' || '$r' == 'true';
    } catch (_) {
      return false;
    }
  }

  void dispose() {
    _disposed = true;
    _readyTimeout?.cancel();
    if (!_ready.isCompleted) _ready.complete(false);
    _events.close();
    // Free the WebGL context right away instead of waiting for GC.
    web.loadRequest(Uri.parse('about:blank')).catchError((_) {});
  }
}
