package org.sunsetware.phocid

import android.app.ActivityManager
import android.app.Application
import android.app.ApplicationExitInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.widget.Toast
import androidx.glance.appwidget.updateAll
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.disk.DiskCache
import coil3.memory.MemoryCache
import coil3.request.crossfade
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.system.exitProcess
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.launch
import okio.Path.Companion.toOkioPath
import org.sunsetware.phocid.data.AnalysisIndex
import org.sunsetware.phocid.data.AnalysisManager
import org.sunsetware.phocid.data.LibraryIndex
import org.sunsetware.phocid.data.ListeningHistory
import org.sunsetware.phocid.data.PlayerState
import org.sunsetware.phocid.data.PlaylistManager
import org.sunsetware.phocid.data.Preferences
import org.sunsetware.phocid.data.SaveManager
import org.sunsetware.phocid.data.TrackFetcher
import org.sunsetware.phocid.data.TrackKeyer
import org.sunsetware.phocid.data.UnfilteredTrackIndex
import org.sunsetware.phocid.data.loadAnalysisJournal
import org.sunsetware.phocid.data.loadCbor
import org.sunsetware.phocid.data.loadScanCheckpoint
import org.sunsetware.phocid.globals.GlobalData
import org.sunsetware.phocid.globals.StringSource
import org.sunsetware.phocid.globals.Strings
import org.sunsetware.phocid.utils.combine
import org.sunsetware.phocid.utils.icuFormat
import org.sunsetware.phocid.utils.map

/**
 * The subset of preferences that affects [LibraryIndex]. Equality is based on the raw values,
 * because the derived collator and compiled regexes compare by identity and would otherwise make
 * every preference change rebuild the whole index.
 */
private class LibraryFilterOptions(val preferences: Preferences) {
    val collator = preferences.sortCollator
    val blacklist = preferences.blacklistRegexes
    val whitelist = preferences.whitelistRegexes

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is LibraryFilterOptions) return false
        return preferences.sortingLocaleLanguageTag ==
            other.preferences.sortingLocaleLanguageTag &&
            preferences.blacklist == other.preferences.blacklist &&
            preferences.whitelist == other.preferences.whitelist
    }

    override fun hashCode(): Int {
        var result = preferences.sortingLocaleLanguageTag?.hashCode() ?: 0
        result = 31 * result + preferences.blacklist.hashCode()
        result = 31 * result + preferences.whitelist.hashCode()
        return result
    }
}

class MainApplication : Application(), SingletonImageLoader.Factory {
    private val mainScope = MainScope()
    private val defaultScope = CoroutineScope(mainScope.coroutineContext + Dispatchers.Default)
    private val ioScope = CoroutineScope(mainScope.coroutineContext + Dispatchers.IO)
    private val saveManagers = mutableListOf<SaveManager<*>>()

    private val isBridgeProcess: Boolean
        get() = Application.getProcessName()?.endsWith(":bridge") == true

    override fun newImageLoader(context: PlatformContext): ImageLoader {
        val activityManager = getSystemService(ActivityManager::class.java)
        val isLowRam = activityManager?.isLowRamDevice == true
        val percent = if (isLowRam) 0.10 else 0.20

        return ImageLoader.Builder(context)
            .components {
                add(TrackFetcher.Factory())
                add(TrackKeyer())
            }
            .memoryCache { MemoryCache.Builder().maxSizePercent(context, percent).build() }
            .diskCache {
                DiskCache.Builder()
                    .directory(cacheDir.resolve("image_cache").toOkioPath())
                    .maxSizeBytes(100L * 1024L * 1024L)
                    .build()
            }
            .crossfade(150)
            .build()
    }

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (isBridgeProcess) return
        if (level >= TRIM_MEMORY_MODERATE) {
            SingletonImageLoader.get(this).memoryCache?.clear()
        } else if (level >= TRIM_MEMORY_UI_HIDDEN) {
            SingletonImageLoader.get(this).memoryCache?.let { cache ->
                cache.trimToSize(cache.size / 2)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()

        // The :bridge process only hosts PlayerDataProvider. Initializing the full player there
        // would create a second set of SaveManagers that could overwrite data written through
        // the bridge.
        if (isBridgeProcess) return

        val exitInfos =
            getSystemService(ActivityManager::class.java)
                ?.getHistoricalProcessExitReasons(packageName, 0, 1)
        exitInfos?.firstOrNull()?.let { info ->
            if (
                info.reason == ApplicationExitInfo.REASON_OTHER &&
                    info.description?.contains("MemoryLimiter:AnonSwap") == true
            ) {
                Log.w(
                    "Phocid",
                    "Previous exit triggered by Android 17 MemoryLimiter:AnonSwap: ${info.description}",
                )
            }
        }

        Strings =
            object : StringSource {
                override fun get(id: Int): String {
                    return getString(id)
                }
            }

        Thread.setDefaultUncaughtExceptionHandler(::onUncaughtException)

        with(GlobalData) {
            val context = this@MainApplication
            ioScope.launch {
                // These CBOR files are independent; decode them concurrently so a large library
                // index does not delay the rest of startup.
                val savedPreferences = async {
                    loadCbor<Preferences>(context, PREFERENCES_FILE_NAME, false)?.upgrade()
                        ?: Preferences()
                }
                val savedTrackIndex = async {
                    loadCbor<UnfilteredTrackIndex>(context, TRACK_INDEX_FILE_NAME, false)?.upgrade()
                        ?: UnfilteredTrackIndex(null, emptyMap())
                }
                val savedScanCheckpoint = async { loadScanCheckpoint(context) }
                val savedPlayerState = async {
                    loadCbor<PlayerState>(context, PLAYER_STATE_FILE_NAME, isCache = false)
                        ?: PlayerState()
                }
                val savedAnalysisIndex = async {
                    loadCbor<AnalysisIndex>(context, ANALYSIS_INDEX_FILE_NAME, false)
                        ?: AnalysisIndex()
                }
                val savedAnalysisJournal = async { loadAnalysisJournal(context) }
                val savedListeningHistory = async {
                    loadCbor<ListeningHistory>(context, LISTENING_HISTORY_FILE_NAME, false)
                        ?: ListeningHistory()
                }

                preferences = MutableStateFlow(savedPreferences.await())
                val trackIndex = savedTrackIndex.await()
                // Restore tracks from an interrupted scan so the library is usable immediately and
                // the resumed scan does not have to extract their metadata all over again.
                val scanCheckpoint = savedScanCheckpoint.await()
                pendingLibraryScan.set(scanCheckpoint != null)
                unfilteredTrackIndex =
                    MutableStateFlow(
                        if (scanCheckpoint == null) trackIndex
                        else trackIndex.copy(tracks = trackIndex.tracks + scanCheckpoint.tracks),
                    )
                playerState = MutableStateFlow(savedPlayerState.await())
                val analysisBase = savedAnalysisIndex.await()
                val analysisJournal = savedAnalysisJournal.await()
                val mergedAnalysisIndex =
                    if (analysisJournal.isEmpty()) analysisBase
                    else
                        analysisBase.copy(
                            entries = analysisBase.entries + analysisJournal,
                        )
                // Any journal left by an interrupted run is compacted in the background by
                // AnalysisManager.initialize(), after the merged index is ready for the UI.
                analysisIndex = MutableStateFlow(mergedAnalysisIndex)
                listeningHistory = MutableStateFlow(savedListeningHistory.await())

                // LibraryIndex() is expensive, so extracting only the relevant
                // preferences first would avoid unnecessary computation
                libraryIndex =
                    unfilteredTrackIndex.combine(
                        defaultScope,
                        preferences.map(defaultScope) { LibraryFilterOptions(it) },
                    ) { trackIndex, options ->
                        LibraryIndex(
                            trackIndex,
                            options.collator,
                            options.blacklist,
                            options.whitelist,
                        )
                    }

                analysisManager = AnalysisManager(context, defaultScope)
                playlistManager =
                    PlaylistManager(
                        context,
                        defaultScope,
                        preferences,
                        libraryIndex,
                        analysisIndex,
                        listeningHistory,
                        analysisManager.progress,
                    )
                playlistManager.initialize()
                analysisManager.initialize()

                saveManagers +=
                    SaveManager(context, ioScope, preferences, PREFERENCES_FILE_NAME, false)
                saveManagers +=
                    SaveManager(
                        context,
                        ioScope,
                        unfilteredTrackIndex,
                        TRACK_INDEX_FILE_NAME,
                        false,
                    )
                saveManagers +=
                    SaveManager(context, ioScope, playerState, PLAYER_STATE_FILE_NAME, false)
                saveManagers +=
                    SaveManager(
                        context,
                        ioScope,
                        listeningHistory,
                        LISTENING_HISTORY_FILE_NAME,
                        false,
                    )

                defaultScope.launch {
                    playerState
                        .combine(defaultScope, libraryIndex) { state, _ -> state }
                        .onEach { MainAppWidget().updateAll(context) }
                        .collect()
                }

                initialized.complete(Unit)
            }
        }
    }

    private fun onUncaughtException(@Suppress("unused") thread: Thread, ex: Throwable) {
        Log.e("Phocid", "Uncaught exception", ex)
        val file = File(getExternalFilesDir(null), "crash.txt")

        file.bufferedWriter().use { writer ->
            writer.write(BuildConfig.VERSION_NAME)
            writer.write("\n\n")
            writer.write("API level ${Build.VERSION.SDK_INT}")
            writer.write("\n\n")
            writer.write(ex.stackTraceToString())
            writer.write("\n\n")

            try {
                Runtime.getRuntime().exec("logcat -d").inputStream.bufferedReader().use { reader ->
                    while (true) {
                        val line = reader.readLine()
                        if (line == null) break
                        writer.write(line)
                        writer.write("\n")
                    }
                }
            } catch (ex: Exception) {
                writer.write("An exception occurred reading logcat:\n")
                writer.write(ex.stackTraceToString())
            }
        }

        val message = Strings[R.string.toast_crash_saved_to].icuFormat(file.path)
        if (Looper.myLooper() == Looper.getMainLooper()) {
            Toast.makeText(this, message, Toast.LENGTH_LONG).show()
        } else {
            // Toast.makeText() requires a Looper on the calling thread. Post to the main thread
            // and wait briefly so the toast is enqueued before the process exits.
            val latch = CountDownLatch(1)
            Handler(Looper.getMainLooper()).post {
                try {
                    Toast.makeText(this, message, Toast.LENGTH_LONG).show()
                } finally {
                    latch.countDown()
                }
            }
            try {
                latch.await(1, TimeUnit.SECONDS)
            } catch (_: InterruptedException) {}
        }

        exitProcess(1)
    }
}
