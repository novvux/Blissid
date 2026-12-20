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
import android.os.BatteryManager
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
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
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
import org.sunsetware.phocid.ANALYSIS_PROGRESS_CHANNEL_ID
import org.sunsetware.phocid.ANALYSIS_PROGRESS_NOTIFICATION_ID
import org.sunsetware.phocid.BuildConfig
import org.sunsetware.phocid.NOTIFICATION_PERMISSION
import org.sunsetware.phocid.R
import org.sunsetware.phocid.globals.GlobalData
import org.sunsetware.phocid.utils.icuFormat

private const val ANALYSIS_BATCH_SIZE = 128
private const val ANALYSIS_PROGRESS_UPDATE_INTERVAL = 8
private const val MAX_PLATFORM_DECODE_FAILURES = 1
private const val ANALYSIS_CHUNK_TRACKS_PER_WORKER = 8
private const val ANALYSIS_MIN_CHUNK_SIZE = 8
private const val SCAN_ANALYSIS_POLL_INTERVAL_MS = 250L
@Volatile private var platformDecodeDisabled = false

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
    private val deviceProfile = detectAnalysisDeviceProfile(context)
    private val maxAnalysisWorkers = computeAnalysisMaxWorkers(deviceProfile)
    private val samplingPolicy = computeAnalysisSamplingPolicy(deviceProfile)
    private val analysisDispatcher =
        Executors.newFixedThreadPool(maxAnalysisWorkers) { runnable ->
                Thread(runnable, "bliss-analysis").apply {
                    Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
                }
            }
            .asCoroutineDispatcher()
    private var startupCompactionJob: Job? = null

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
    private val thermalListener = PowerManager.OnThermalStatusChangedListener {
        gateTriggers.update { it + 1 }
    }

    fun initialize() {
        if (BuildConfig.DEBUG) {
            Log.d(
                "Phocid",
                "Analysis pipeline ready: maxWorkers=$maxAnalysisWorkers " +
                    "cores=${deviceProfile.cpuCores} " +
                    "equivalentCores=${"%.2f".format(deviceProfile.equivalentCores)} " +
                    "peakFreqKHz=${deviceProfile.peakFreqKHz} " +
                    "ramMb=${deviceProfile.totalMemBytes / (1024L * 1024L)} " +
                    "lowRam=${deviceProfile.isLowRamDevice} " +
                    "moments=${samplingPolicy.momentCount}x${samplingPolicy.momentDurationMs}ms",
            )
        }
        // Merge/compact a journal left by an interrupted run in the background. The analysis
        // worker joins this job before opening the journal, so compaction and new appends cannot
        // race while startup does not have to wait for a full snapshot rewrite.
        startupCompactionJob =
            coroutineScope.launch(Dispatchers.IO) {
                try {
                    if (analysisJournalFile(context).exists()) {
                        compactAnalysisIndex(context, GlobalData.analysisIndex.value)
                    }
                } catch (ex: Exception) {
                    Log.e("Phocid", "Can't compact analysis journal at startup", ex)
                }
            }
        ContextCompat.registerReceiver(
            context,
            powerSaveReceiver,
            IntentFilter(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        powerManager.addThermalStatusListener(context.mainExecutor, thermalListener)
        collectorJob = coroutineScope.launch {
            combine(
                    GlobalData.unfilteredTrackIndex,
                    GlobalData.preferences,
                    GlobalData.playerTransientState,
                    gateTriggers,
                    GlobalData.scanTick,
                ) { _, _, _, _, _ ->
                    canAnalyzeNow()
                }
                .onEach { allowed -> if (allowed) requestAnalyze() else cancelAnalysis() }
                .collect()
        }
        notificationJob = coroutineScope.launch {
            _progress.collect { updateProgressNotification(it) }
        }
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

    private fun readRuntimeState(): AnalysisRuntimeState {
        val batteryIntent =
            try {
                context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            } catch (_: Exception) {
                null
            }
        val level = batteryIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = batteryIntent?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val batteryPercent =
            if (level >= 0 && scale > 0) {
                ((level.toLong() * 100L) / scale.toLong()).toInt().coerceIn(0, 100)
            } else {
                null
            }
        val batteryStatus = batteryIntent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val charging =
            when (batteryStatus) {
                BatteryManager.BATTERY_STATUS_CHARGING,
                BatteryManager.BATTERY_STATUS_FULL -> true
                BatteryManager.BATTERY_STATUS_DISCHARGING,
                BatteryManager.BATTERY_STATUS_NOT_CHARGING -> false
                // If the sticky battery broadcast is unavailable, do not penalize the device.
                else -> true
            }
        val tempTenths = batteryIntent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
        val batteryTempC =
            tempTenths?.takeIf { it != Int.MIN_VALUE && it > -1_000 }?.let { it / 10f }
        val memoryInfo =
            ActivityManager.MemoryInfo().also { info ->
                try {
                    context.getSystemService(ActivityManager::class.java)?.getMemoryInfo(info)
                } catch (_: Exception) {}
            }
        val headroom =
            try {
                powerManager.getThermalHeadroom(0).takeIf { it.isFinite() }
            } catch (_: Exception) {
                null
            }
        return AnalysisRuntimeState(
            powerSaveMode = powerManager.isPowerSaveMode,
            batteryPercent = batteryPercent,
            charging = charging,
            thermalStatus = powerManager.currentThermalStatus,
            thermalHeadroom = headroom,
            batteryTempC = batteryTempC,
            availableMemBytes = memoryInfo.availMem,
            lowMemory = memoryInfo.lowMemory,
            libraryScanActive = GlobalData.libraryScanActive.value,
        )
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
                        .icuFormat(progress.first, progress.second),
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
                // Let the startup snapshot compaction finish before opening/appending the journal.
                startupCompactionJob?.join()
                var platformDecoder: AudioSamplesDecoder? = null
                val decoderMutex = Mutex()
                var platformDecodeFailures = 0
                var activeWorkerCount = maxAnalysisWorkers
                var lastLoggedWorkerCount = -1
                try {
                    while (currentCoroutineContext().isActive) {
                        if (!canAnalyzeNow()) break

                        // While a metadata scan is running, use its incrementally published
                        // snapshot (it already contains the tracks reused from the previous
                        // index) so analysis can start before the scan finishes.
                        val scanActive = GlobalData.libraryScanActive.value
                        val candidateTracks =
                            if (scanActive) GlobalData.scanTracks.value
                            else GlobalData.unfilteredTrackIndex.value.tracks
                        val known = GlobalData.analysisIndex.value.entries
                        val pending =
                            candidateTracks.values.filter {
                                val entry = known[it.id]
                                entry == null ||
                                    entry.version != it.version ||
                                    (entry.features == null && !entry.failed)
                            }
                        if (pending.isEmpty()) {
                            if (scanActive) {
                                // Nothing to analyze right now; wait for the scan to publish more
                                // tracks or finish.
                                _progress.update { null }
                                delay(SCAN_ANALYSIS_POLL_INTERVAL_MS)
                                continue
                            }
                            break
                        }

                        val processed = AtomicInteger(0)
                        val alreadyDone = candidateTracks.size - pending.size
                        _progress.update { alreadyDone to candidateTracks.size }
                        val cacheDir = File(context.cacheDir, "analysis").apply { mkdirs() }
                        val pendingResults = HashMap<Long, AnalysisEntry>()
                        val resultsLock = Any()
                        val journalWriter = AnalysisJournalWriter.open(context)

                        fun flushResults() {
                            val entries =
                                synchronized(resultsLock) {
                                    if (pendingResults.isEmpty()) return
                                    val copy = HashMap(pendingResults)
                                    pendingResults.clear()
                                    copy
                                }
                            // Persist each completed batch to the crash-safe journal before
                            // publishing it in memory. Replaying the journal on the next launch
                            // loses at most the current in-flight batch.
                            journalWriter?.append(entries.values)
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

                        var passCompleted = false
                        try {
                            val chunkSize =
                                maxOf(
                                    ANALYSIS_MIN_CHUNK_SIZE,
                                    maxAnalysisWorkers * ANALYSIS_CHUNK_TRACKS_PER_WORKER,
                                )
                            var offset = 0
                            while (
                                offset < pending.size &&
                                    currentCoroutineContext().isActive &&
                                    canAnalyzeNow()
                            ) {
                                val end = minOf(offset + chunkSize, pending.size)
                                val chunk = pending.subList(offset, end)
                                offset = end
                                val runtimeState = readRuntimeState()
                                val workerCount =
                                    chooseAnalysisWorkers(
                                            maxWorkers = maxAnalysisWorkers,
                                            state = runtimeState,
                                            previousWorkers = activeWorkerCount,
                                        )
                                        .coerceIn(1, maxAnalysisWorkers)
                                activeWorkerCount = workerCount
                                if (BuildConfig.DEBUG && workerCount != lastLoggedWorkerCount) {
                                    lastLoggedWorkerCount = workerCount
                                    Log.d(
                                        "Phocid",
                                        "Analysis concurrency: $workerCount/$maxAnalysisWorkers workers " +
                                            "thermal=${runtimeState.thermalStatus} " +
                                            "headroom=${runtimeState.thermalHeadroom} " +
                                            "battery=${runtimeState.batteryPercent}% " +
                                            "charging=${runtimeState.charging} " +
                                            "batteryTempC=${runtimeState.batteryTempC} " +
                                            "memAvailMb=${runtimeState.availableMemBytes / (1024L * 1024L)}",
                                    )
                                }
                                val nextTrack = AtomicInteger(0)
                                coroutineScope {
                                    val workers =
                                        (0 until workerCount).map {
                                            launch {
                                                while (true) {
                                                    if (!isActive) break
                                                    if (!canAnalyzeNow()) break
                                                    val index = nextTrack.getAndIncrement()
                                                    if (index >= chunk.size) break
                                                    val track = chunk[index]
                                                    val windows =
                                                        planAnalysisWindows(
                                                            track.duration,
                                                            samplingPolicy,
                                                        )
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
                                                                    resolveFile(track, cacheDir)
                                                            } catch (ex: CancellationException) {
                                                                throw ex
                                                            } catch (ex: Exception) {
                                                                return@withTimeout (null to
                                                                    ex.message)
                                                            } finally {
                                                                resolveMs =
                                                                    (System.nanoTime() -
                                                                        resolveStart) / 1_000_000
                                                            }
                                                            if (resolved == null)
                                                                return@withTimeout (null to
                                                                    "no file")
                                                            try {
                                                                val isOpus =
                                                                    isOpusTrack(track, resolved)
                                                                var features: FloatArray? = null
                                                                // Platform MediaCodec decoding is
                                                                // faster on
                                                                // devices with hardware decoders,
                                                                // but is
                                                                // unreliable (especially under
                                                                // churn), so
                                                                // fall back to the native decoder
                                                                // after a
                                                                // few failures.
                                                                if (
                                                                    !isOpus &&
                                                                        !platformDecodeDisabled
                                                                ) {
                                                                    val samples =
                                                                        decoderMutex.withLock {
                                                                            if (
                                                                                platformDecodeDisabled
                                                                            ) {
                                                                                null
                                                                            } else {
                                                                                val decoder =
                                                                                    platformDecoder
                                                                                        ?:
                                                                                            runCatching {
                                                                                                AudioSamplesDecoder(
                                                                                                    context,
                                                                                                )
                                                                                            }
                                                                                            .getOrNull()
                                                                                            ?.also {
                                                                                                platformDecoder =
                                                                                                    it
                                                                                            }
                                                                                if (
                                                                                    decoder == null
                                                                                ) {
                                                                                    platformDecodeDisabled =
                                                                                        true
                                                                                    null
                                                                                } else {
                                                                                    val decoded =
                                                                                        runCatching {
                                                                                            decoder
                                                                                                .decodeFile(
                                                                                                    resolved
                                                                                                        .file
                                                                                                        .absolutePath,
                                                                                                    windows,
                                                                                                )
                                                                                        }
                                                                                        .getOrNull()
                                                                                    if (
                                                                                        decoded ==
                                                                                            null
                                                                                    ) {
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
                                                                                    samples,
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
                                                                    val analysisStart =
                                                                        System.nanoTime()
                                                                    features =
                                                                        BlissNative
                                                                            .analyzeAudioFileOrNull(
                                                                                resolved.file
                                                                                    .absolutePath,
                                                                                isOpus,
                                                                                windows,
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
                                                                if (resolved.owned)
                                                                    resolved.file.delete()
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
                                                        ),
                                                    )
                                                    val totalMs =
                                                        (System.nanoTime() - start) / 1_000_000
                                                    if (BuildConfig.DEBUG) {
                                                        Log.d(
                                                            "Phocid",
                                                            "track ${track.id} total=${totalMs} resolve=${resolveMs} analysis=${analysisMs} method=$method windows=${windows.size} result=${features?.size ?: "null"}${if (failed) " err=${error ?: "null"}" else ""}",
                                                        )
                                                    }
                                                    val count = processed.incrementAndGet()
                                                    if (
                                                        count % ANALYSIS_PROGRESS_UPDATE_INTERVAL ==
                                                            0 || count == pending.size
                                                    ) {
                                                        _progress.update {
                                                            (alreadyDone + count) to
                                                                candidateTracks.size
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    workers.forEach { it.join() }
                                }
                            }
                            passCompleted = processed.get() >= pending.size
                        } finally {
                            flushResults()
                            journalWriter?.close()
                        }
                        if (!passCompleted) break
                    }
                    if (currentCoroutineContext().isActive && !GlobalData.libraryScanActive.value) {
                        // All pending entries are now persisted; fold the journal into the
                        // snapshot and clear it so the next launch reads a compact file.
                        withContext(Dispatchers.IO) {
                            compactAnalysisIndex(context, GlobalData.analysisIndex.value)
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

    private data class Resolved(val file: File, val owned: Boolean)

    private fun resolveFile(track: Track, cacheDir: File): Resolved? {
        val dataPath = track.path
        if (dataPath.isNotBlank()) {
            val direct = File(dataPath)
            if (direct.isFile && direct.length() > 0) {
                return Resolved(direct, owned = false)
            }
        }
        val displayName = track.fileName.ifBlank { dataPath.substringAfterLast('/') }
        val nameExt =
            displayName.substringAfterLast('.', "").lowercase().take(6).filter {
                it.isLetterOrDigit()
            }
        val format = track.format.lowercase()
        val ext = nameExt.ifEmpty {
            when {
                format.contains("flac") -> "flac"
                format.contains("opus") || format.contains("ogg") || format.contains("vorbis") ->
                    "ogg"
                format.contains("aac") || format.contains("mp4") || format.contains("m4a") -> "m4a"
                format.contains("mpeg") || format.contains("mp3") -> "mp3"
                format.contains("wav") || format.contains("pcm") -> "wav"
                else -> "bin"
            }
        }
        val out = File(cacheDir, "${track.id}.$ext")
        try {
            val src =
                ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, track.id)
            context.contentResolver.openInputStream(src)?.use { inp ->
                out.outputStream().use { outp -> inp.copyTo(outp) }
            } ?: return null
            return Resolved(out, owned = true)
        } catch (ex: Exception) {
            out.delete()
            throw ex
        }
    }

    private fun isOpusTrack(track: Track, resolved: Resolved): Boolean {
        if (track.format.contains("opus", ignoreCase = true)) return true
        val name =
            track.fileName.ifBlank {
                track.path.ifBlank { resolved.file.name }
            }
        val extension = name.substringAfterLast('.', "").lowercase()
        if (extension == "opus") return true
        // Only Ogg containers (or files with no informative extension) need a small header probe;
        // other extensions and known formats avoid opening every file just to detect Opus.
        if (extension.isEmpty() || extension == "ogg" || extension == "oga") {
            return sniffOpus(resolved.file)
        }
        return false
    }

    private fun sniffOpus(file: File): Boolean {
        return try {
            file.inputStream().use { inp ->
                val buf = ByteArray(128)
                val n = inp.read(buf)
                String(buf, 0, n.coerceAtLeast(0), Charsets.ISO_8859_1).contains("OpusHead")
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
