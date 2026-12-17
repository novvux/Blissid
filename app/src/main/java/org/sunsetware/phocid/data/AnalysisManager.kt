package org.sunsetware.phocid.data

import android.app.ActivityManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.PowerManager
import android.os.Process
import android.provider.MediaStore
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import org.sunsetware.phocid.ANALYSIS_PROGRESS_CHANNEL_ID
import org.sunsetware.phocid.ANALYSIS_PROGRESS_NOTIFICATION_ID
import org.sunsetware.phocid.NOTIFICATION_PERMISSION
import org.sunsetware.phocid.R
import org.sunsetware.phocid.globals.GlobalData
import org.sunsetware.phocid.utils.icuFormat

private const val ANALYSIS_BATCH_SIZE = 32
private const val ANALYSIS_PROGRESS_UPDATE_INTERVAL = 4
private const val ANALYSIS_CAP_SECONDS = 90
private const val MAX_PLATFORM_DECODE_FAILURES = 1
@Volatile private var platformDecodeDisabled = false

/** Picks worker count from CPU topology/RAM: 1 on low-end, 2 on mid-range, 4 on flagship. */
private fun detectAnalysisWorkerCount(context: Context): Int {
    val cores = Runtime.getRuntime().availableProcessors().coerceAtLeast(1)
    val activityManager = context.getSystemService(ActivityManager::class.java)
    if (activityManager?.isLowRamDevice == true) return 1
    val maxFreqKHz = detectMaxCpuFrequencyKHz()
    val desired =
        when {
            cores <= 2 -> 1
            maxFreqKHz >= 3_000_000 -> 4
            else -> 2
        }
    return desired.coerceIn(1, cores)
}

private fun detectMaxCpuFrequencyKHz(): Long {
    return try {
        val cpuDir = File("/sys/devices/system/cpu")
        cpuDir
            .listFiles()
            ?.asSequence()
            ?.filter { it.isDirectory && it.name.matches(Regex("cpu[0-9]+")) }
            ?.mapNotNull { dir ->
                val freqFile = File(dir, "cpufreq/cpuinfo_max_freq")
                if (freqFile.isFile) freqFile.readText().trim().toLongOrNull() else null
            }
            ?.maxOrNull() ?: 0L
    } catch (_: Exception) {
        0L
    }
}

class AnalysisManager(context: Context, private val coroutineScope: CoroutineScope) :
    AutoCloseable {
    private val context: Context = context.applicationContext
    private val notificationManager = context.getSystemService(NotificationManager::class.java)

    init {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel =
                NotificationChannel(
                        ANALYSIS_PROGRESS_CHANNEL_ID,
                        context.getString(R.string.analysis_progress_channel_name),
                        NotificationManager.IMPORTANCE_LOW,
                    )
                    .apply { setShowBadge(false) }
            notificationManager.createNotificationChannel(channel)
        }
    }

    private val powerManager = context.getSystemService(PowerManager::class.java)
    private val analysisWorkerCount = detectAnalysisWorkerCount(context)
    private val analysisDispatcher =
        Executors.newFixedThreadPool(analysisWorkerCount) { runnable ->
                Thread(runnable, "bliss-analysis").apply {
                    Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
                }
            }
            .asCoroutineDispatcher()

    private val mutex = Mutex()
    private var collectorJob: Job? = null
    private var notificationJob: Job? = null
    @Volatile private var analysisJob: Job? = null
    private val _progress = MutableStateFlow(null as Pair<Int, Int>?)
    val progress: StateFlow<Pair<Int, Int>?> = _progress.asStateFlow()

    private val gateTriggers = MutableStateFlow(0)
    private val powerSaveReceiver =
        object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                gateTriggers.update { it + 1 }
            }
        }
    private val thermalListener =
        PowerManager.OnThermalStatusChangedListener { gateTriggers.update { it + 1 } }

    fun initialize() {
        Log.d("Phocid", "Analysis pipeline starting with $analysisWorkerCount workers")
        ContextCompat.registerReceiver(
            context,
            powerSaveReceiver,
            IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        powerManager.addThermalStatusListener(context.mainExecutor, thermalListener)
        collectorJob =
            coroutineScope.launch {
                combine(
                        GlobalData.unfilteredTrackIndex,
                        GlobalData.preferences,
                        GlobalData.playerTransientState,
                        gateTriggers,
                    ) { _, _, _, _ -> canAnalyzeNow() }
                    .onEach { allowed -> if (allowed) requestAnalyze() else cancelAnalysis() }
                    .collect()
            }
        notificationJob =
            coroutineScope.launch { _progress.collect { updateProgressNotification(it) } }
    }

    /**
     * Analysis is background work: never compete with playback, and back off when the system asks
     * apps to save power or when the device is already thermally throttled.
     */
    private fun canAnalyzeNow(): Boolean {
        if (!GlobalData.preferences.value.blissAnalysisEnabled) return false
        if (GlobalData.playerTransientState.value.isPlaying) return false
        if (powerManager.isPowerSaveMode) return false
        if (powerManager.currentThermalStatus >= PowerManager.THERMAL_STATUS_MODERATE) return false
        return true
    }

    private fun notificationsEnabled(): Boolean =
        NOTIFICATION_PERMISSION == null ||
            ContextCompat.checkSelfPermission(context, NOTIFICATION_PERMISSION) ==
                PackageManager.PERMISSION_GRANTED

    private fun updateProgressNotification(progress: Pair<Int, Int>?) {
        if (!notificationsEnabled()) return
        if (progress == null) {
            notificationManager.cancel(ANALYSIS_PROGRESS_NOTIFICATION_ID)
            return
        }
        notificationManager.notify(
            ANALYSIS_PROGRESS_NOTIFICATION_ID,
            NotificationCompat.Builder(context, ANALYSIS_PROGRESS_CHANNEL_ID)
                .setSmallIcon(R.drawable.notification_icon)
                .setContentTitle(context.getString(R.string.analysis_progress_title))
                .setContentText(
                    context
                        .getString(R.string.analysis_progress_text)
                        .icuFormat(progress.first, progress.second)
                )
                .setProgress(progress.second, progress.first, false)
                .setOnlyAlertOnce(true)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .build(),
        )
    }

    /** Explicitly kick off an analysis pass, e.g. right after [scanLibrary] completes. */
    fun requestAnalyze() {
        if (!canAnalyzeNow()) {
            cancelAnalysis()
            return
        }
        if (analysisJob?.isActive == true) return
        coroutineScope.launch { analyze() }
    }

    /** Stop the current analysis pass, e.g. when the Daily mix feature is disabled. */
    fun cancelAnalysis() {
        analysisJob?.cancel()
        analysisJob = null
        _progress.update { null }
    }

    private suspend fun analyze() {
        if (!canAnalyzeNow()) return
        if (analysisJob?.isActive == true) return
        mutex.withLock {
            if (!canAnalyzeNow()) return
            if (analysisJob?.isActive == true) return
            analysisJob = coroutineScope.launch { analyzeWorker() }
        }
    }

    private suspend fun analyzeWorker() {
        try {
            withContext(analysisDispatcher) {
                var platformDecoder: AudioSamplesDecoder? = null
                val decoderMutex = Mutex()
                var platformDecodeFailures = 0
                try {
                    while (currentCoroutineContext().isActive) {
                        if (!canAnalyzeNow()) break

                        val trackIndex = GlobalData.unfilteredTrackIndex.value
                        val known = GlobalData.analysisIndex.value.entries
                        val pending =
                            trackIndex.tracks.values.filter {
                                val entry = known[it.id]
                                entry == null ||
                                    entry.version != it.version ||
                                    (entry.features == null && !entry.failed)
                            }
                        if (pending.isEmpty()) break

                        val processed = AtomicInteger(0)
                        _progress.update { 0 to pending.size }
                        val mimeByTrack = queryTrackInfo()
                        val cacheDir = File(context.cacheDir, "analysis").apply { mkdirs() }
                        val pendingResults = HashMap<Long, AnalysisEntry>()
                        val resultsLock = Any()

                        fun flushResults() {
                            val entries =
                                synchronized(resultsLock) {
                                    if (pendingResults.isEmpty()) return
                                    val copy = HashMap(pendingResults)
                                    pendingResults.clear()
                                    copy
                                }
                            GlobalData.analysisIndex.update { index ->
                                index.copy(entries = index.entries + entries)
                            }
                        }

                        fun recordResult(entry: AnalysisEntry) {
                            val shouldFlush =
                                synchronized(resultsLock) {
                                    pendingResults[entry.id] = entry
                                    pendingResults.size >= ANALYSIS_BATCH_SIZE
                                }
                            if (shouldFlush) flushResults()
                        }

                        try {
                            coroutineScope {
                                val channel = Channel<Track>(Channel.UNLIMITED)
                                val producer = launch {
                                    pending.forEach { channel.send(it) }
                                    channel.close()
                                }
                                val workers =
                                    (0 until analysisWorkerCount).map {
                                        launch {
                                            for (track in channel) {
                                                if (!isActive) break
                                                if (!canAnalyzeNow()) break
                                                yield()
                                                val trackInfo = mimeByTrack[track.id] ?: Triple("", "", "")
                                                val start = System.nanoTime()
                                                var resolveMs = 0L
                                                var analysisMs = 0L
                                                var method = "none"
                                                val (result, error) =
                                                    withTimeout(120_000L) {
                                                        var resolved: Resolved? = null
                                                        val resolveStart = System.nanoTime()
                                                        try {
                                                            resolved =
                                                                resolveFile(
                                                                    track.id,
                                                                    trackInfo.first,
                                                                    trackInfo.second,
                                                                    trackInfo.third,
                                                                    cacheDir,
                                                                )
                                                        } catch (ex: CancellationException) {
                                                            throw ex
                                                        } catch (ex: Exception) {
                                                            return@withTimeout (null to ex.message)
                                                        } finally {
                                                            resolveMs =
                                                                (System.nanoTime() - resolveStart) /
                                                                    1_000_000
                                                        }
                                                        if (resolved == null)
                                                            return@withTimeout (null to "no file")
                                                        try {
                                                            val isOpus = sniffOpus(resolved.file)
                                                            var features: FloatArray? = null
                                                            // Platform MediaCodec decoding is faster on
                                                            // devices with hardware decoders, but is
                                                            // unreliable (especially under churn), so
                                                            // fall back to the native decoder after a
                                                            // few failures.
                                                            if (!isOpus && !platformDecodeDisabled) {
                                                                val samples =
                                                                    decoderMutex.withLock {
                                                                        if (platformDecodeDisabled) {
                                                                            null
                                                                        } else {
                                                                            val decoder =
                                                                                platformDecoder
                                                                                    ?: runCatching {
                                                                                            AudioSamplesDecoder(
                                                                                                context
                                                                                            )
                                                                                        }
                                                                                        .getOrNull()
                                                                                        ?.also {
                                                                                            platformDecoder =
                                                                                                it
                                                                                        }
                                                                            if (decoder == null) {
                                                                                platformDecodeDisabled =
                                                                                    true
                                                                                null
                                                                            } else {
                                                                                val decoded =
                                                                                    runCatching {
                                                                                            decoder.decodeFile(
                                                                                                resolved.file
                                                                                                    .absolutePath,
                                                                                                ANALYSIS_CAP_SECONDS,
                                                                                            )
                                                                                        }
                                                                                        .getOrNull()
                                                                                if (decoded == null) {
                                                                                    platformDecodeFailures++
                                                                                    if (
                                                                                        platformDecodeFailures >=
                                                                                            MAX_PLATFORM_DECODE_FAILURES
                                                                                    ) {
                                                                                        platformDecodeDisabled =
                                                                                            true
                                                                                        Log.w(
                                                                                            "Phocid",
                                                                                            "Platform decoding failed; using native decoder",
                                                                                        )
                                                                                    }
                                                                                }
                                                                                decoded
                                                                            }
                                                                        }
                                                                    }
                                                                if (samples != null) {
                                                                    val analysisStart =
                                                                        System.nanoTime()
                                                                    features =
                                                                        BlissNative
                                                                            .analyzeSamplesOrNull(
                                                                                samples
                                                                            )
                                                                    analysisMs =
                                                                        (System.nanoTime() -
                                                                                analysisStart) /
                                                                            1_000_000
                                                                    if (features != null) {
                                                                        method = "platform"
                                                                    }
                                                                }
                                                            }
                                                            if (features == null) {
                                                                val analysisStart = System.nanoTime()
                                                                features =
                                                                    BlissNative
                                                                        .analyzeAudioFileOrNull(
                                                                            resolved.file.absolutePath,
                                                                            isOpus,
                                                                        )
                                                                analysisMs =
                                                                    (System.nanoTime() -
                                                                            analysisStart) /
                                                                        1_000_000
                                                                method =
                                                                    if (isOpus) "native-opus"
                                                                    else "native"
                                                            }
                                                            features?.toList() to null
                                                        } catch (ex: CancellationException) {
                                                            throw ex
                                                        } catch (ex: Exception) {
                                                            null to ex.message
                                                        } finally {
                                                            if (resolved.owned) resolved.file.delete()
                                                        }
                                                    }
                                                val features = result
                                                val failed = features == null
                                                recordResult(
                                                    AnalysisEntry(
                                                        track.id,
                                                        track.version,
                                                        features,
                                                        failed = failed,
                                                    )
                                                )
                                                val totalMs = (System.nanoTime() - start) / 1_000_000
                                                Log.d(
                                                    "Phocid",
                                                    "track ${track.id} total=${totalMs} resolve=${resolveMs} analysis=${analysisMs} method=$method result=${features?.size ?: "null"}${if (failed) " err=${error ?: "null"}" else ""}",
                                                )
                                                val count = processed.incrementAndGet()
                                                if (
                                                    count % ANALYSIS_PROGRESS_UPDATE_INTERVAL ==
                                                        0 || count == pending.size
                                                ) {
                                                    _progress.update {
                                                        count to (it?.second ?: pending.size)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                workers.forEach { it.join() }
                                producer.join()
                            }
                        } finally {
                            flushResults()
                        }
                    }
                } finally {
                    platformDecoder?.close()
                }
            }
        } finally {
            _progress.update { null }
        }
    }

    private fun queryTrackInfo(): Map<Long, Triple<String, String, String>> {
        val map = mutableMapOf<Long, Triple<String, String, String>>()
        try {
            context.contentResolver
                .query(
                    MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                    arrayOf(
                        MediaStore.Audio.Media._ID,
                        MediaStore.Audio.Media.MIME_TYPE,
                        MediaStore.Audio.Media.DISPLAY_NAME,
                        MediaStore.Audio.Media.DATA,
                    ),
                    null,
                    null,
                    null,
                )
                ?.use { c ->
                    val idCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
                    val mimeCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.MIME_TYPE)
                    val nameCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DISPLAY_NAME)
                    val dataCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATA)
                    while (c.moveToNext()) {
                        map[c.getLong(idCol)] =
                            Triple(
                                c.getString(mimeCol).orEmpty(),
                                c.getString(nameCol).orEmpty(),
                                c.getString(dataCol).orEmpty(),
                            )
                    }
                }
        } catch (ex: Exception) {
            Log.w("Phocid", "track info query failed", ex)
        }
        return map
    }

    private data class Resolved(val file: File, val owned: Boolean)

    private fun resolveFile(
        trackId: Long,
        mime: String,
        displayName: String,
        dataPath: String,
        cacheDir: File,
    ): Resolved? {
        if (dataPath.isNotBlank()) {
            val direct = File(dataPath)
            if (direct.isFile && direct.length() > 0) {
                return Resolved(direct, owned = false)
            }
        }
        val nameExt =
            displayName.substringAfterLast('.', "").lowercase().take(6).filter {
                it.isLetterOrDigit()
            }
        val ext =
            nameExt.ifEmpty {
                when {
                    mime.contains("flac") -> "flac"
                    mime.contains("aac") || mime.contains("mp4") || mime.contains("m4a") -> "m4a"
                    mime.contains("mpeg") -> "mp3"
                    mime.contains("ogg") || mime.contains("vorbis") -> "ogg"
                    mime.contains("wav") -> "wav"
                    else -> "bin"
                }
            }
        val out = File(cacheDir, "$trackId.$ext")
        try {
            val src =
                ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, trackId)
            context.contentResolver.openInputStream(src)?.use { inp ->
                out.outputStream().use { outp -> inp.copyTo(outp) }
            } ?: return null
            return Resolved(out, owned = true)
        } catch (ex: Exception) {
            out.delete()
            throw ex
        }
    }

    private fun sniffOpus(file: File): Boolean {
        return try {
            file.inputStream().use { inp ->
                val buf = ByteArray(128)
                val n = inp.read(buf)
                String(buf, 0, n.coerceAtLeast(0)).contains("OpusHead")
            }
        } catch (ex: Exception) {
            false
        }
    }

    override fun close() {
        analysisJob?.cancel()
        collectorJob?.cancel()
        notificationJob?.cancel()
        runCatching { context.unregisterReceiver(powerSaveReceiver) }
        powerManager.removeThermalStatusListener(thermalListener)
        analysisDispatcher.close()
        notificationManager.cancel(ANALYSIS_PROGRESS_NOTIFICATION_ID)
    }
}
