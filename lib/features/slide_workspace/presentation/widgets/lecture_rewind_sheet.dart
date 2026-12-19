import 'dart:async';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

/// One audio file of a recording in progress. [startMs]/[lengthMs]: where it
/// sits on the lecture clock; [cut]: keep only the first [lengthMs] of the
/// file (the lecturer went back into it).
class LectureRecordingPart {
  final String path;
  final int startMs;
  final int lengthMs;
  final bool cut;

  const LectureRecordingPart({
    required this.path,
    required this.startMs,
    required this.lengthMs,
    this.cut = false,
  });

  LectureRecordingPart cutTo(int ms) => LectureRecordingPart(
      path: path, startMs: startMs, lengthMs: ms, cut: true);
}

/// "رجوع" sheet: pick the point the lecture continues from (slider, ±1/±5
/// seconds) and listen to the seconds just before it. Pops the point in ms,
/// or null when closed.
class LectureRewindSheet extends StatefulWidget {
  final int totalMs;
  final List<LectureRecordingPart> segments;

  const LectureRewindSheet(
      {super.key, required this.totalMs, required this.segments});

  static String fmt(int ms) {
    final s = ms ~/ 1000;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:'
        '${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  State<LectureRewindSheet> createState() => LectureRewindSheetState();
}

class LectureRewindSheetState extends State<LectureRewindSheet> {
  static const Color _accent = Color(0xFF7C5CFC);
  static const Color _cutColor = Color(0xFFFF6B6B);
  static const int _previewMs = 5000;

  /// Made on the first "استمع" only.
  AudioPlayer? _player;
  StreamSubscription<void>? _completeSub;
  Timer? _stopTimer;
  bool _playing = false;

  /// Starts 10 seconds before the end.
  late int _point = (widget.totalMs - 10000).clamp(0, widget.totalMs);

  AudioPlayer _playerNow() {
    final existing = _player;
    if (existing != null) return existing;
    final p = AudioPlayer();
    _completeSub = p.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _playing = false);
    });
    return _player = p;
  }

  @override
  void dispose() {
    _stopTimer?.cancel();
    _completeSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _stopPreview() async {
    _stopTimer?.cancel();
    if (!_playing) return;
    try {
      await _player?.stop();
    } catch (_) {}
    if (mounted) setState(() => _playing = false);
  }

  void _setPoint(int ms) {
    _stopPreview();
    setState(() => _point = ms.clamp(0, widget.totalMs));
  }

  /// Plays the last seconds before the point: what the students hear just
  /// before the lecture continues.
  Future<void> _preview() async {
    if (_playing) {
      await _stopPreview();
      return;
    }
    final from = (_point - _previewMs).clamp(0, widget.totalMs);
    LectureRecordingPart? part;
    for (final s in widget.segments) {
      if (from >= s.startMs && from < s.startMs + s.lengthMs) {
        part = s;
        break;
      }
    }
    if (part == null) return;
    final until = math.min(_point, part.startMs + part.lengthMs);
    if (until <= from) return;
    try {
      await _playerNow().play(DeviceFileSource(part.path),
          position: Duration(milliseconds: from - part.startMs));
      if (!mounted) return;
      setState(() => _playing = true);
      _stopTimer = Timer(Duration(milliseconds: until - from), _stopPreview);
    } catch (e) {
      debugPrint('Rewind preview failed: $e');
    }
  }

  Widget _step(String label, int deltaMs) => OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white,
          side: const BorderSide(color: Colors.white24),
          minimumSize: const Size(52, 44),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        onPressed: () => _setPoint(_point + deltaMs),
        child: Text(label,
            style: const TextStyle(
                fontFamily: 'Cairo', fontSize: 13, fontWeight: FontWeight.w700)),
      );

  @override
  Widget build(BuildContext context) {
    final total = widget.totalMs;
    const fmt = LectureRewindSheet.fmt;
    const white = Colors.white;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        padding: EdgeInsets.fromLTRB(
            20, 10, 20, 16 + MediaQuery.paddingOf(context).bottom),
        decoration: const BoxDecoration(
          color: Color(0xFF1E1B2E),
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            const Row(children: [
              Icon(Icons.history_rounded, color: Colors.amber),
              SizedBox(width: 8),
              Text('الرجوع في التسجيل',
                  style: TextStyle(
                      fontFamily: 'Cairo',
                      color: white,
                      fontSize: 16,
                      fontWeight: FontWeight.bold)),
            ]),
            const SizedBox(height: 4),
            const Text(
              'اختر النقطة التي تكمل منها. كل ما بعدها يُحذف: الصوت والكتابة والليزر والحركة.',
              style: TextStyle(
                  fontFamily: 'Cairo',
                  color: Colors.white70,
                  fontSize: 12.5,
                  height: 1.6),
            ),
            const SizedBox(height: 16),
            // Time runs left to right, like every audio player.
            Directionality(
              textDirection: TextDirection.ltr,
              child: Column(children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(fmt(_point),
                        style: const TextStyle(
                            fontFamily: 'Cairo',
                            color: white,
                            fontSize: 30,
                            fontWeight: FontWeight.bold)),
                    Text('  /  ${fmt(total)}',
                        style: const TextStyle(
                            fontFamily: 'Cairo',
                            color: Colors.white54,
                            fontSize: 14)),
                  ],
                ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 6,
                    activeTrackColor: _accent,
                    inactiveTrackColor: _cutColor.withValues(alpha: 0.55),
                    thumbColor: white,
                    overlayColor: _accent.withValues(alpha: 0.2),
                  ),
                  child: Slider(
                    min: 0,
                    max: total.toDouble(),
                    value: _point.toDouble(),
                    onChanged: (v) => _setPoint(v.round()),
                  ),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _step('-5 ث', -5000),
                    const SizedBox(width: 6),
                    _step('-1 ث', -1000),
                    const SizedBox(width: 10),
                    SizedBox(
                      height: 44,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: _accent,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: _point > 0 ? _preview : null,
                        icon: Icon(
                            _playing
                                ? Icons.stop_rounded
                                : Icons.play_arrow_rounded,
                            size: 20),
                        label: Text(_playing ? 'إيقاف' : 'استمع',
                            style: const TextStyle(
                                fontFamily: 'Cairo',
                                fontWeight: FontWeight.w700)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    _step('+1 ث', 1000),
                    const SizedBox(width: 6),
                    _step('+5 ث', 5000),
                  ],
                ),
              ]),
            ),
            const SizedBox(height: 10),
            Text(
              _point < total
                  ? 'سيُحذف آخر ${fmt(total - _point)} من التسجيل'
                  : 'حرّك النقطة إلى الخلف لتختار ما يُحذف',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontFamily: 'Cairo',
                  fontSize: 12,
                  color: _point < total ? _cutColor : Colors.white54),
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: 48,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _cutColor,
                  foregroundColor: white,
                  disabledBackgroundColor: Colors.white12,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: _point < total
                    ? () {
                        _stopPreview();
                        Navigator.pop(context, _point);
                      }
                    : null,
                child: Text('احذف ما بعد ${fmt(_point)} وأكمل',
                    style: const TextStyle(
                        fontFamily: 'Cairo',
                        fontWeight: FontWeight.bold,
                        fontSize: 14)),
              ),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء',
                  style:
                      TextStyle(fontFamily: 'Cairo', color: Colors.white70)),
            ),
          ],
        ),
      ),
    );
  }
}
