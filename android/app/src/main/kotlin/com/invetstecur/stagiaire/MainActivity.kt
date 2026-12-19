package com.invetstecur.stagiaire

import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.nio.ByteBuffer

class MainActivity: FlutterActivity() {
    private val CHANNEL = "com.invetstecur.stagiaire/security"
    private val AUDIO_CHANNEL = "com.invetstecur.stagiaire/audio_edit"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Lecture recording: join the audio parts (after the lecturer went
        // back in the recording) into one file. Runs off the UI thread.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AUDIO_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "joinAudio" -> {
                    val parts = call.argument<List<Map<String, Any?>>>("parts")
                    val out = call.argument<String>("out")
                    if (parts == null || out == null) {
                        result.error("args", "parts / out missing", null)
                    } else {
                        Thread {
                            try {
                                joinAudio(parts, out)
                                runOnUiThread { result.success(out) }
                            } catch (e: Throwable) {
                                runOnUiThread { result.error("join", e.message, null) }
                            }
                        }.start()
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "enableSecure" -> {
                    window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(true)
                }
                "disableSecure" -> {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    result.success(true)
                }
                "checkDeviceIntegrity" -> {
                    val isRooted = checkRoot()
                    val isEmulator = checkEmulator()
                    val integrity = mapOf(
                        "isRooted" to isRooted,
                        "isEmulator" to isEmulator,
                        "isCompromised" to (isRooted || isEmulator),
                        "isDeveloperMode" to isDeveloperModeEnabled()
                    )
                    result.success(integrity)
                }
                "isDeveloperModeEnabled" -> {
                    result.success(isDeveloperModeEnabled())
                }
                "openDeveloperSettings" -> {
                    result.success(openDeveloperSettings())
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Joins lecture audio parts (AAC in .m4a, all recorded with the same
     * settings) into one .m4a at [outPath], without re-encoding. A part with
     * "keepMs" keeps only its first keepMs milliseconds (cut to the AAC frame,
     * ~23 ms); without it the whole part is kept.
     */
    private fun joinAudio(parts: List<Map<String, Any?>>, outPath: String) {
        File(outPath).delete()
        val muxer = MediaMuxer(outPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var track = -1
        var written = 0
        var offsetUs = 0L
        val buffer = ByteBuffer.allocate(1 shl 20)
        val info = MediaCodec.BufferInfo()
        try {
            for (part in parts) {
                val path = part["path"] as? String ?: continue
                val keepUs = (part["keepMs"] as? Number)?.toLong()?.times(1000)
                val extractor = MediaExtractor()
                try {
                    extractor.setDataSource(path)
                    var source = -1
                    for (i in 0 until extractor.trackCount) {
                        val mime = extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: ""
                        if (mime.startsWith("audio/")) {
                            source = i
                            break
                        }
                    }
                    if (source < 0) continue
                    val format = extractor.getTrackFormat(source)
                    extractor.selectTrack(source)
                    if (track < 0) {
                        track = muxer.addTrack(format)
                        muxer.start()
                    }
                    val rate = if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE))
                        format.getInteger(MediaFormat.KEY_SAMPLE_RATE) else 44100
                    val frameUs = 1024L * 1_000_000L / rate
                    var firstUs = -1L
                    var lastUs = -1L
                    while (true) {
                        val size = extractor.readSampleData(buffer, 0)
                        if (size < 0) break
                        val time = extractor.sampleTime
                        if (firstUs < 0) firstUs = time
                        val rel = time - firstUs
                        if (keepUs != null && rel >= keepUs) break
                        val flags = if ((extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC) != 0)
                            MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                        info.set(0, size, offsetUs + rel, flags)
                        muxer.writeSampleData(track, buffer, info)
                        written++
                        lastUs = rel
                        extractor.advance()
                    }
                    // The next part starts right after this part's last frame.
                    if (lastUs >= 0) offsetUs += lastUs + frameUs
                } finally {
                    extractor.release()
                }
            }
        } finally {
            try {
                if (track >= 0 && written > 0) muxer.stop()
            } catch (_: Throwable) {
            }
            try {
                muxer.release()
            } catch (_: Throwable) {
            }
        }
        if (written == 0) throw IllegalStateException("no audio in the parts")
    }

    /** "Developer options" switch (Settings > System > Developer options). */
    private fun isDeveloperModeEnabled(): Boolean {
        return try {
            Settings.Global.getInt(
                contentResolver,
                Settings.Global.DEVELOPMENT_SETTINGS_ENABLED,
                0
            ) != 0
        } catch (_: Throwable) {
            false
        }
    }

    /** Opens Developer options so the student can turn the switch off;
     *  falls back to the main Settings screen on phones that block it. */
    private fun openDeveloperSettings(): Boolean {
        val intents = listOf(
            Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS),
            Intent(Settings.ACTION_SETTINGS)
        )
        for (intent in intents) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return true
            } catch (_: Throwable) {
                // try the next one
            }
        }
        return false
    }

    private fun checkRoot(): Boolean {
        return checkRootBinaries() || checkBuildTags() || checkRootPackages() || checkSuExecution()
    }

    private fun checkRootBinaries(): Boolean {
        val paths = arrayOf(
            "/system/app/Superuser.apk",
            "/sbin/su",
            "/system/bin/su",
            "/system/xbin/su",
            "/data/local/xbin/su",
            "/data/local/bin/su",
            "/system/sd/xbin/su",
            "/system/bin/failsafe/su",
            "/data/local/su",
            "/su/bin/su"
        )
        for (path in paths) {
            if (File(path).exists()) return true
        }
        return false
    }

    private fun checkBuildTags(): Boolean {
        val buildTags = Build.TAGS
        return buildTags != null && buildTags.contains("test-keys")
    }

    private fun checkRootPackages(): Boolean {
        val rootPackages = arrayOf(
            "com.noshufou.android.su",
            "com.thirdparty.superuser",
            "eu.chainfire.supersu",
            "com.koushikdutta.superuser",
            "com.zachspong.temprootremovejb",
            "com.ramdroid.appquarantine",
            "com.topjohnwu.magisk"
        )
        val pm = packageManager
        for (pkg in rootPackages) {
            try {
                pm.getPackageInfo(pkg, 0)
                return true
            } catch (_: PackageManager.NameNotFoundException) {
                // Not installed
            }
        }
        return false
    }

    private fun checkSuExecution(): Boolean {
        var process: Process? = null
        return try {
            process = Runtime.getRuntime().exec(arrayOf("/system/xbin/which", "su"))
            val reader = BufferedReader(InputStreamReader(process.inputStream))
            reader.readLine() != null
        } catch (_: Throwable) {
            false
        } finally {
            process?.destroy()
        }
    }

    private fun checkEmulator(): Boolean {
        return (Build.FINGERPRINT.startsWith("generic")
                || Build.FINGERPRINT.startsWith("unknown")
                || Build.MODEL.contains("google_sdk")
                || Build.MODEL.contains("Emulator")
                || Build.MODEL.contains("Android SDK built for x86")
                || Build.MANUFACTURER.contains("Genymotion")
                || Build.BRAND.startsWith("generic") && Build.DEVICE.startsWith("generic")
                || "google_sdk" == Build.PRODUCT)
    }
}
