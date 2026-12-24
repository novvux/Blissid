package se.cstate.ytdlp_flutter

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.yausername.ffmpeg.FFmpeg
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLException
import com.yausername.youtubedl_android.YoutubeDLRequest
import com.yausername.youtubedl_common.SharedPrefsHelper
import com.yausername.youtubedl_common.utils.ZipUtils
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import org.apache.commons.io.FileUtils
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Android backend for optional yt-dlp/FFmpeg tooling. The big Python and
 * FFmpeg payloads are not bundled in the APK; the app downloads and installs
 * them on demand into the directories youtubedl-android expects. Nothing here
 * runs unless the user installed the tools.
 */
class YtdlpFlutterPlugin : FlutterPlugin, MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var progressChannel: EventChannel
    private lateinit var context: Context

    private val executor: ExecutorService = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var progressSink: EventChannel.EventSink? = null

    @Volatile
    private var initialized = false

    @Volatile
    private var lastUpdateStatus: String = "not-attempted"

    private val nativeDir: File
        get() = File(context.applicationInfo.nativeLibraryDir)
    private val engineBase: File
        get() = File(context.noBackupFilesDir, "youtubedl-android")
    private val packagesDir: File
        get() = File(engineBase, "packages")
    private val pythonDir: File
        get() = File(packagesDir, "python")
    private val ffmpegDir: File
        get() = File(packagesDir, "ffmpeg")
    private val ytdlpDir: File
        get() = File(engineBase, "yt-dlp")
    private val pythonMarker: File
        get() = File(engineBase, ".blissid-python-installed")
    private val ffmpegMarker: File
        get() = File(engineBase, ".blissid-ffmpeg-installed")

    private val pythonInstalled: Boolean
        get() = pythonMarker.exists() && pythonDir.isDirectory
    private val ffmpegInstalled: Boolean
        get() = ffmpegMarker.exists() && ffmpegDir.isDirectory

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "ytdlp_flutter")
        channel.setMethodCallHandler(this)
        progressChannel = EventChannel(binding.binaryMessenger, "ytdlp_flutter/progress")
        progressChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                progressSink = events
            }

            override fun onCancel(arguments: Any?) {
                progressSink = null
            }
        })
        // An update from the old bundled build leaves ~120 MB of unpacked
        // engine files behind. Reclaim it unless the optional tools are
        // actually installed.
        executor.execute { runCatching { cleanupLegacy() } }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        progressChannel.setStreamHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "init" -> runAsync(result) {
                ensureReady()
                null
            }
            "engineInfo" -> runAsync(result) {
                cleanupLegacy()
                mapOf(
                    "ytdlp" to if (pythonInstalled) {
                        SharedPrefsHelper[context, "dlpVersionName"] ?: "installed"
                    } else {
                        "not installed"
                    },
                    "ffmpeg" to if (ffmpegInstalled) "installed" else "not installed",
                )
            }
            "toolsStatus" -> runAsync(result) { toolsStatus() }
            "installToolPayload" -> {
                val kind = call.argument<String>("kind")
                val path = call.argument<String>("path")
                if (kind == null || path == null) {
                    result.error("BAD_ARGS", "kind and path are required", null)
                    return
                }
                runAsync(result) { installToolPayload(kind, path) }
            }
            "removeToolPayload" -> {
                val kind = call.argument<String>("kind")
                if (kind == null) {
                    result.error("BAD_ARGS", "kind is required", null)
                    return
                }
                runAsync(result) { removeToolPayload(kind) }
            }
            "transcodeAudio" -> {
                val input = call.argument<String>("input")
                val output = call.argument<String>("output")
                val format = call.argument<String>("format")
                if (input == null || output == null || format == null) {
                    result.error("BAD_ARGS", "input, output and format are required", null)
                    return
                }
                val bitrate = call.argument<Int>("bitrateKbps")
                runAsync(result) { transcodeAudio(input, output, format, bitrate) }
            }
            "resolvePlaylist" -> {
                val url = call.argument<String>("url")
                    ?: return result.error("BAD_ARGS", "url is required", null)
                val playlistEnd = call.argument<Int>("playlistEnd")
                val cookiesFile = call.argument<String>("cookiesFile")
                val proxy = call.argument<String>("proxy")
                val taskId = call.argument<String>("taskId") ?: "resolve"
                runAsync(result) {
                    ensureReady()
                    val request = YoutubeDLRequest(url).apply {
                        addOption("--flat-playlist")
                        addOption("-J")
                        addOption("--ignore-errors")
                        addOption("--no-warnings")
                        if (playlistEnd != null && playlistEnd > 0) {
                            addOption("--playlist-end", playlistEnd.toString())
                        }
                        if (!cookiesFile.isNullOrEmpty()) addOption("--cookies", cookiesFile)
                        if (!proxy.isNullOrEmpty()) addOption("--proxy", proxy)
                    }
                    YoutubeDL.getInstance().execute(request, taskId).out.trim()
                }
            }
            "getVideoInfo" -> {
                val url = call.argument<String>("url")
                    ?: return result.error("BAD_ARGS", "url is required", null)
                runAsync(result) {
                    ensureReady()
                    val request = YoutubeDLRequest(url).apply {
                        addOption("--dump-single-json")
                        addOption("--no-playlist")
                    }
                    YoutubeDL.getInstance().execute(request).out.trim()
                }
            }
            "downloadAudio" -> {
                val url = call.argument<String>("url")
                    ?: return result.error("BAD_ARGS", "url is required", null)
                val outputDir = call.argument<String>("outputDir")
                    ?: return result.error("BAD_ARGS", "outputDir is required", null)
                val taskId = call.argument<String>("taskId")
                    ?: return result.error("BAD_ARGS", "taskId is required", null)
                val format = call.argument<String>("format") ?: "bestaudio/best"
                val audioFormat = call.argument<String>("audioFormat")
                val cookiesFile = call.argument<String>("cookiesFile")
                val proxy = call.argument<String>("proxy")
                runAsync(result) {
                    ensureReady()
                    downloadAudio(
                        url,
                        outputDir,
                        taskId,
                        format,
                        audioFormat,
                        cookiesFile,
                        proxy,
                    )
                }
            }
            "cancel" -> {
                val taskId = call.argument<String>("taskId")
                    ?: return result.error("BAD_ARGS", "taskId is required", null)
                result.success(YoutubeDL.getInstance().destroyProcessById(taskId))
            }
            "update" -> runAsync(result) {
                ensureReady()
                val status = YoutubeDL.getInstance()
                    .updateYoutubeDL(context, YoutubeDL.UpdateChannel.STABLE)
                status?.name ?: "unknown"
            }
            else -> result.notImplemented()
        }
    }

    private fun cleanupLegacy() {
        if (!pythonInstalled && pythonMarker.exists()) {
            pythonMarker.delete()
        }
        if (!ffmpegInstalled && ffmpegMarker.exists()) {
            ffmpegMarker.delete()
        }
        // Old builds bundled libpython.zip.so/libffmpeg.zip.so and unpacked
        // them with a nonzero SharedPrefs version. Those files are gone from
        // the APK now, so drop the stale extracted engine to reclaim space.
        val bundledPython = File(nativeDir, "libpython.zip.so").length() > 0
        if (!bundledPython && !pythonInstalled) {
            val version = SharedPrefsHelper[context, "pythonLibVersion"]
            if (version != null && version != "0") {
                FileUtils.deleteQuietly(pythonDir)
                FileUtils.deleteQuietly(ytdlpDir)
                SharedPrefsHelper.update(context, "pythonLibVersion", null)
            }
        }
        val bundledFfmpeg = File(nativeDir, "libffmpeg.zip.so").length() > 0
        if (!bundledFfmpeg && !ffmpegInstalled) {
            val version = SharedPrefsHelper[context, "ffmpegLibVersion"]
            if (version != null && version != "0") {
                FileUtils.deleteQuietly(ffmpegDir)
                SharedPrefsHelper.update(context, "ffmpegLibVersion", null)
            }
        }
    }

    @Synchronized
    private fun ensureInit() {
        if (initialized) return
        cleanupLegacy()
        if (!pythonInstalled) {
            throw YoutubeDLException(
                "The optional yt-dlp engine is not installed. Download it in Settings.",
            )
        }
        YoutubeDL.getInstance().init(context)
        if (ffmpegInstalled) {
            FFmpeg.getInstance().init(context)
        }
        // The library's bundled yt-dlp is frozen at its build date, and a
        // stale extractor is the #1 failure mode (YouTube 403s it within
        // months). Update in place — a no-op when already current, and
        // never fatal: offline devices proceed with the installed version.
        try {
            val status = YoutubeDL.getInstance()
                .updateYoutubeDL(context, YoutubeDL.UpdateChannel.STABLE)
            lastUpdateStatus = status?.name ?: "unknown"
            Log.i("ytdlp_flutter", "yt-dlp update: $lastUpdateStatus")
        } catch (e: Exception) {
            lastUpdateStatus = "failed: ${e.message}"
            Log.w("ytdlp_flutter", "yt-dlp update failed (continuing): ${e.message}")
        }
        initialized = true
    }

    private fun ensureReady() {
        cleanupLegacy()
        if (!pythonInstalled) {
            throw YoutubeDLException(
                "The optional yt-dlp engine is not installed. Download it in Settings.",
            )
        }
        ensureInit()
    }

    private fun ensureFfmpeg() {
        cleanupLegacy()
        if (!ffmpegInstalled) {
            throw YoutubeDLException(
                "The optional FFmpeg is not installed. Download it in Settings.",
            )
        }
        FFmpeg.getInstance().init(context)
    }

    @Synchronized
    private fun toolsStatus(): Map<String, Any?> {
        cleanupLegacy()
        val python = pythonInstalled
        val ffmpeg = ffmpegInstalled
        return mapOf(
            "pythonInstalled" to python,
            "pythonBytes" to if (python) dirSize(pythonDir) else 0L,
            "ffmpegInstalled" to ffmpeg,
            "ffmpegBytes" to if (ffmpeg) dirSize(ffmpegDir) else 0L,
            "ytdlpVersion" to SharedPrefsHelper[context, "dlpVersionName"],
        )
    }

    @Synchronized
    private fun installToolPayload(kind: String, path: String): Map<String, Any?> {
        val source = File(path)
        if (!source.isFile) {
            throw IllegalArgumentException("Downloaded payload was not found")
        }
        cleanupLegacy()
        when (kind) {
            "python" -> {
                FileUtils.deleteQuietly(pythonDir)
                pythonDir.mkdirs()
                ZipUtils.unzip(source, pythonDir)
                SharedPrefsHelper.update(context, "pythonLibVersion", "0")
                pythonMarker.writeText("1")
                initialized = false
            }
            "ffmpeg" -> {
                FileUtils.deleteQuietly(ffmpegDir)
                ffmpegDir.mkdirs()
                ZipUtils.unzip(source, ffmpegDir)
                val libDir = File(ffmpegDir, "usr/lib")
                libDir.mkdirs()
                for (name in FFMPEG_RUNTIME_LIBS) {
                    try {
                        context.assets.open("ffmpeg_runtime/$name").use { input ->
                            File(libDir, name).outputStream().use { out ->
                                input.copyTo(out)
                            }
                        }
                    } catch (e: Exception) {
                        Log.w("ytdlp_flutter", "FFmpeg runtime lib $name missing: ${e.message}")
                    }
                }
                SharedPrefsHelper.update(context, "ffmpegLibVersion", "0")
                ffmpegMarker.writeText("1")
            }
            else -> throw IllegalArgumentException("Unknown tool: $kind")
        }
        return toolsStatus()
    }

    @Synchronized
    private fun removeToolPayload(kind: String): Map<String, Any?> {
        when (kind) {
            "python" -> {
                FileUtils.deleteQuietly(pythonDir)
                FileUtils.deleteQuietly(ytdlpDir)
                pythonMarker.delete()
                SharedPrefsHelper.update(context, "pythonLibVersion", null)
                initialized = false
            }
            "ffmpeg" -> {
                FileUtils.deleteQuietly(ffmpegDir)
                ffmpegMarker.delete()
                SharedPrefsHelper.update(context, "ffmpegLibVersion", null)
            }
            else -> throw IllegalArgumentException("Unknown tool: $kind")
        }
        return toolsStatus()
    }

    private fun transcodeAudio(
        input: String,
        output: String,
        format: String,
        bitrateKbps: Int?,
    ): String {
        ensureFfmpeg()
        val inputFile = File(input)
        if (!inputFile.isFile) {
            throw IllegalArgumentException("Input audio file is missing")
        }
        val outFile = File(output)
        outFile.parentFile?.mkdirs()
        if (outFile.exists()) outFile.delete()

        val bitrate = bitrateKbps?.takeIf { it > 0 } ?: DEFAULT_BITRATE_KBPS
        val args = mutableListOf("-hide_banner", "-nostdin", "-y", "-i", input, "-vn")
        when (format.lowercase()) {
            "opus" -> args += listOf("-c:a", "libopus", "-b:a", "${bitrate}k", "-f", "ogg")
            "mp3" -> args += listOf("-c:a", "libmp3lame", "-b:a", "${bitrate}k", "-f", "mp3")
            "flac" -> args += listOf("-c:a", "flac", "-f", "flac")
            "ogg", "vorbis" -> args += listOf("-c:a", "libvorbis", "-b:a", "${bitrate}k", "-f", "ogg")
            "m4a", "aac" -> args += listOf("-c:a", "aac", "-b:a", "${bitrate}k", "-f", "mp4")
            "wav" -> args += listOf("-c:a", "pcm_s16le", "-f", "wav")
            else -> throw IllegalArgumentException("Unsupported audio format: $format")
        }
        args += output

        val nativeLibraryDir = nativeDir
        val ffmpegBin = File(nativeLibraryDir, "libffmpeg.so")
        val ldPath = listOf(
            File(ffmpegDir, "usr/lib").absolutePath,
            File(pythonDir, "usr/lib").absolutePath,
            nativeLibraryDir.absolutePath,
        ).joinToString(":")
        val builder = ProcessBuilder(listOf(ffmpegBin.absolutePath) + args)
        builder.redirectErrorStream(true)
        builder.environment().apply {
            this["LD_LIBRARY_PATH"] = ldPath
            this["PATH"] = (System.getenv("PATH") ?: "") + ":" + nativeLibraryDir.absolutePath
            this["HOME"] = File(pythonDir, "usr").absolutePath
            this["TMPDIR"] = context.cacheDir.absolutePath
        }
        val process = builder.start()
        val log = process.inputStream.bufferedReader().use { it.readText() }
        val code = process.waitFor()
        if (code != 0) {
            val tail = log.takeLast(600).trim()
            throw RuntimeException(
                "FFmpeg failed ($code)" + if (tail.isEmpty()) "" else ": $tail",
            )
        }
        if (!outFile.isFile || outFile.length() == 0L) {
            throw RuntimeException("FFmpeg produced no output file")
        }
        return outFile.absolutePath
    }

    private fun downloadAudio(
        url: String,
        outputDir: String,
        taskId: String,
        format: String,
        audioFormat: String?,
        cookiesFile: String?,
        proxy: String?,
    ): String {
        File(outputDir).mkdirs()
        val convert = !audioFormat.isNullOrEmpty()
        if (convert) ensureFfmpeg()
        val request = YoutubeDLRequest(url).apply {
            addOption("--no-playlist")
            addOption("-f", format)
            if (convert) {
                addOption("-x")
                addOption("--audio-format", audioFormat)
            }
            addOption("-o", "$outputDir/%(id)s.%(ext)s")
            addOption("--no-simulate")
            addOption("--retries", "5")
            addOption("--fragment-retries", "10")
            addOption("--socket-timeout", "30")
            addOption("--sleep-requests", "1")
            addOption("--write-info-json")
            addOption("--write-thumbnail")
            if (!cookiesFile.isNullOrEmpty()) addOption("--cookies", cookiesFile)
            if (!proxy.isNullOrEmpty()) addOption("--proxy", proxy)
            addOption("--print", "after_move:filepath")
        }
        val response = YoutubeDL.getInstance().execute(request, taskId) { progress, eta, _ ->
            mainHandler.post {
                progressSink?.success(
                    mapOf(
                        "taskId" to taskId,
                        "progress" to progress,
                        "etaSeconds" to eta,
                    ),
                )
            }
        }
        val path = response.out.lines()
            .map { it.trim() }
            .lastOrNull { it.startsWith("/") && File(it).exists() }
            ?: throw RuntimeException("yt-dlp finished but printed no file path")
        return path
    }

    private fun runAsync(result: Result, block: () -> Any?) {
        executor.execute {
            try {
                val value = block()
                mainHandler.post { result.success(value) }
            } catch (e: YoutubeDL.CanceledException) {
                mainHandler.post { result.error("CANCELLED", "cancelled", null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "YTDLP_ERROR",
                        e.message ?: e.javaClass.simpleName,
                        engineInfoSafe(),
                    )
                }
            }
        }
    }

    private fun engineInfoSafe(): String {
        return "pythonInstalled=$pythonInstalled, ffmpegInstalled=$ffmpegInstalled, " +
            "update=$lastUpdateStatus"
    }

    private fun dirSize(dir: File): Long {
        if (!dir.exists()) return 0L
        var total = 0L
        val seen = HashSet<String>()
        val stack = ArrayDeque<File>()
        stack.add(dir)
        while (stack.isNotEmpty()) {
            val current = stack.removeLast()
            val children = current.listFiles() ?: continue
            for (child in children) {
                // Payloads contain symlinks to the versioned .so files; count
                // each real file once instead of following every symlink.
                val canonical = try {
                    child.canonicalPath
                } catch (_: Exception) {
                    child.absolutePath
                }
                if (!seen.add(canonical)) continue
                if (child.isDirectory) stack.add(child)
                else if (child.isFile) total += child.length()
            }
        }
        return total
    }

    companion object {
        private const val DEFAULT_BITRATE_KBPS = 192
        private val FFMPEG_RUNTIME_LIBS = listOf(
            "libandroid-posix-semaphore.so",
            "libandroid-support.so",
            "libc++_shared.so",
            "libcrypto.so.3",
            "libexpat.so.1",
        )
    }
}
