import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {

  // نگه‌داری فیلدهای secure برای هر UIWindow جداگانه
  private var secureFields: [UIWindow: UITextField] = [:]
  private var isSecureEnabled: Bool = false
  private var allowScreenshotsMode: Bool = false
  private var pollTimer: Timer?
  private var securityChannel: FlutterMethodChannel?
  private var audioEditChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // --- الإشعار الرسمي من iOS ---
    if #available(iOS 11.0, *) {
      NotificationCenter.default.addObserver(
        forName: UIScreen.capturedDidChangeNotification,
        object: nil,
        queue: OperationQueue.main
      ) { [weak self] _ in
        self?.handleCaptureChange()
      }
    }

    // --- استمع لإنشاء UIWindows جديدة (مثلاً عند Split View) ---
    if #available(iOS 13.0, *) {
      NotificationCenter.default.addObserver(
        forName: UIWindow.didBecomeVisibleNotification,
        object: nil,
        queue: OperationQueue.main
      ) { [weak self] notification in
        guard let self = self, self.isSecureEnabled, !self.allowScreenshotsMode else { return }
        if let newWindow = notification.object as? UIWindow {
          self.addSecureField(to: newWindow)
        }
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // UIScene lifecycle (required with the iOS 27 SDK): the Flutter engine is
  // created implicitly, so plugins and the security channel are set up here.
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "com.invetstecur.stagiaire/security",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    self.securityChannel = channel

    channel.setMethodCallHandler({ [weak self] (call, result) in
      guard let self = self else { return }
      switch call.method {
      case "enableSecure":
        let args = call.arguments as? [String: Any]
        let allowScreenshots = (args?["allowScreenshots"] as? Bool) ?? false
        DispatchQueue.main.async {
          self.enableSecureOnAllWindows(allowScreenshots: allowScreenshots)
          result(true)
        }
      case "disableSecure":
        DispatchQueue.main.async {
          self.disableSecureOnAllWindows()
          result(true)
        }
      case "isCaptured":
        if #available(iOS 11.0, *) {
          result(UIScreen.main.isCaptured)
        } else {
          result(false)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    })

    // Lecture recording: join the audio parts (after the lecturer went back
    // in the recording) into one file.
    let audioChannel = FlutterMethodChannel(
      name: "com.invetstecur.stagiaire/audio_edit",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    self.audioEditChannel = audioChannel
    audioChannel.setMethodCallHandler({ (call, result) in
      guard call.method == "joinAudio" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
            let parts = args["parts"] as? [[String: Any]],
            let out = args["out"] as? String else {
        result(FlutterError(code: "args", message: "parts / out missing", details: nil))
        return
      }
      LectureAudioJoiner.join(parts: parts, outPath: out) { error in
        DispatchQueue.main.async {
          if let error = error {
            result(FlutterError(code: "join", message: error.localizedDescription, details: "\(error)"))
          } else {
            result(out)
          }
        }
      }
    })
  }

  // MARK: - تفعيل الحماية على جميع الـ UIWindows

  private func enableSecureOnAllWindows(allowScreenshots: Bool = false) {
    isSecureEnabled = true

    // Screenshots allowed (video screen): no secure field, so a still image
    // can be taken; recording is still caught by isCaptured polling + the
    // Flutter-side overlay.
    if !allowScreenshots {
      for window in getAllWindows() {
        addSecureField(to: window)
      }
    }
    allowScreenshotsMode = allowScreenshots

    // ابدأ Polling كل ثانية كخط دفاع ثانٍ (يغطي Split View / Slide Over)
    startPolling()
  }

  private func disableSecureOnAllWindows() {
    isSecureEnabled = false
    stopPolling()

    // أزل جميع secureFields من جميع الـ windows
    for (window, field) in secureFields {
      _ = window  // suppress unused warning
      field.removeFromSuperview()
    }
    secureFields.removeAll()
  }

  // MARK: - إضافة/إزالة secureField من UIWindow معيّن

  private func addSecureField(to window: UIWindow) {
    // تجنّب التكرار
    guard secureFields[window] == nil else { return }

    let field = UITextField()
    field.isSecureTextEntry = true
    field.isUserInteractionEnabled = false
    field.frame = CGRect.zero
    window.addSubview(field)
    field.translatesAutoresizingMaskIntoConstraints = false
    field.centerXAnchor.constraint(equalTo: window.centerXAnchor).isActive = true
    field.centerYAnchor.constraint(equalTo: window.centerYAnchor).isActive = true

    secureFields[window] = field
  }

  // MARK: - جلب جميع UIWindows (iOS 13+ يستخدم UIWindowScene)

  private func getAllWindows() -> [UIWindow] {
    if #available(iOS 13.0, *) {
      return UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap { $0.windows }
    } else {
      return UIApplication.shared.windows
    }
  }

  // MARK: - Polling كخط دفاع ثانٍ

  private func startPolling() {
    stopPolling()
    let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
      self?.handleCaptureChange()
    }
    RunLoop.main.add(timer, forMode: .common)
    pollTimer = timer
  }

  private func stopPolling() {
    pollTimer?.invalidate()
    pollTimer = nil
  }

  private func handleCaptureChange() {
    guard #available(iOS 11.0, *) else { return }
    let isCaptured = UIScreen.main.isCaptured
    DispatchQueue.main.async { [weak self] in
      self?.securityChannel?.invokeMethod("onScreenCaptureChanged", arguments: isCaptured)
    }
  }
}

// MARK: - Lecture audio parts → one file

/// Joins lecture audio parts (.m4a) into one .m4a. A part with "keepMs" keeps
/// only its first keepMs milliseconds; without it the whole part is kept.
///
/// The parts are decoded and written again with the recording settings. A
/// passthrough export (no re-encoding) is refused by iOS for these parts:
/// "Operation Stopped".
enum LectureAudioJoiner {
  /// Same as _kLectureRecordConfig in pdf_workspace_screen.dart.
  private static let bitRate = 64000

  static func join(parts: [[String: Any]], outPath: String, done: @escaping (Error?) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      let outURL = URL(fileURLWithPath: outPath)
      do {
        // The pool closes the written file before it is checked.
        let seconds = try autoreleasepool { try encode(parts: parts, to: outURL) }
        try check(outURL, seconds: seconds)
        done(nil)
      } catch {
        NSLog("Lecture audio join failed, trying the export: \(error)")
        export(parts: parts, to: outURL, done: done)
      }
    }
  }

  private static func fail(_ code: Int, _ message: String) -> NSError {
    return NSError(domain: "audio_edit", code: code,
                   userInfo: [NSLocalizedDescriptionKey: message])
  }

  /// Writes the parts one after the other to [outURL]; returns the length
  /// written, in seconds.
  private static func encode(parts: [[String: Any]], to outURL: URL) throws -> Double {
    try? FileManager.default.removeItem(at: outURL)
    var output: AVAudioFile?
    var written: AVAudioFramePosition = 0
    for part in parts {
      guard let path = part["path"] as? String else { continue }
      let input = try AVAudioFile(forReading: URL(fileURLWithPath: path))
      let format = input.processingFormat
      var end = input.length
      if let keepMs = part["keepMs"] as? NSNumber {
        end = min(end, AVAudioFramePosition(keepMs.doubleValue * format.sampleRate / 1000))
      }
      if end <= 0 { continue }

      let file: AVAudioFile
      if let opened = output {
        file = opened
      } else {
        file = try AVAudioFile(forWriting: outURL, settings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC,
          AVSampleRateKey: format.sampleRate,
          AVNumberOfChannelsKey: format.channelCount,
          AVEncoderBitRateKey: bitRate,
        ])
        output = file
      }
      guard file.processingFormat == format else {
        throw fail(5, "the parts have different formats")
      }
      guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else {
        throw fail(6, "no audio buffer")
      }
      while input.framePosition < end {
        let left = end - input.framePosition
        let count = AVAudioFrameCount(min(left, AVAudioFramePosition(buffer.frameCapacity)))
        try input.read(into: buffer, frameCount: count)
        if buffer.frameLength == 0 { break }
        try file.write(from: buffer)
        written += AVAudioFramePosition(buffer.frameLength)
      }
    }
    guard let file = output, written > 0 else {
      throw fail(2, "no audio in the parts")
    }
    return Double(written) / file.processingFormat.sampleRate
  }

  /// The parts are deleted after the lecture is saved, so the new file must
  /// open and hold all of the audio.
  private static func check(_ url: URL, seconds: Double) throws {
    let file = try AVAudioFile(forReading: url)
    let length = Double(file.length) / file.processingFormat.sampleRate
    if length < seconds - 0.5 {
      throw fail(7, "joined file is too short: \(length)s of \(seconds)s")
    }
  }

  /// Second way, when [encode] fails: the system export (bigger file).
  private static func export(parts: [[String: Any]], to outURL: URL, done: @escaping (Error?) -> Void) {
    let composition = AVMutableComposition()
    guard let track = composition.addMutableTrack(
      withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
      done(fail(1, "no audio track"))
      return
    }
    var cursor = CMTime.zero
    do {
      for part in parts {
        guard let path = part["path"] as? String else { continue }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        guard let source = asset.tracks(withMediaType: .audio).first else { continue }
        var duration = source.timeRange.duration
        if let keepMs = part["keepMs"] as? NSNumber {
          duration = CMTimeMinimum(duration, CMTime(value: keepMs.int64Value, timescale: 1000))
        }
        if CMTimeCompare(duration, .zero) <= 0 { continue }
        try track.insertTimeRange(
          CMTimeRange(start: source.timeRange.start, duration: duration),
          of: source, at: cursor)
        cursor = CMTimeAdd(cursor, duration)
      }
    } catch {
      done(error)
      return
    }
    if CMTimeCompare(cursor, .zero) <= 0 {
      done(fail(2, "no audio in the parts"))
      return
    }
    try? FileManager.default.removeItem(at: outURL)
    guard let session = AVAssetExportSession(
      asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
      done(fail(3, "export not available"))
      return
    }
    session.outputURL = outURL
    session.outputFileType = .m4a
    session.exportAsynchronously {
      if session.status == .completed {
        done(nil)
      } else {
        done(session.error ?? fail(4, "export failed"))
      }
    }
  }
}
