import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// One audio file of a lecture recording. [keepMs]: keep only its first
/// [keepMs] (the lecturer went back to that point); null = keep all of it.
class LectureAudioPart {
  final String path;
  final int? keepMs;
  const LectureAudioPart(this.path, {this.keepMs});
}

/// Joins the audio files of one lecture recording into a single .m4a, in
/// native code: MainActivity.kt joinAudio on Android (no re-encoding),
/// AppDelegate.swift LectureAudioJoiner on iOS (written again, same settings).
class LectureAudioJoiner {
  LectureAudioJoiner._();

  static const MethodChannel _channel =
      MethodChannel('com.invetstecur.stagiaire/audio_edit');

  /// Only the phone apps have the native part.
  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// Writes [parts], in order, to [outPath]. Throws when it fails.
  static Future<void> join(List<LectureAudioPart> parts, String outPath) async {
    await _channel.invokeMethod<String>('joinAudio', {
      'parts': [
        for (final p in parts) {'path': p.path, 'keepMs': p.keepMs},
      ],
      'out': outPath,
    });
  }
}
