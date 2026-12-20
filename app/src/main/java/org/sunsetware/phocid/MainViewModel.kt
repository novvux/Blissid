package org.sunsetware.phocid

import android.app.Application
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Environment
import android.util.Log
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.coroutines.resume
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.ExperimentalSerializationApi
import org.sunsetware.phocid.data.Lyrics
import org.sunsetware.phocid.data.PlayerManager
import org.sunsetware.phocid.data.Preferences
import org.sunsetware.phocid.data.ScanCheckpoint
import org.sunsetware.phocid.data.Track
import org.sunsetware.phocid.data.UnfilteredTrackIndex
import org.sunsetware.phocid.data.deleteScanCheckpoint
import org.sunsetware.phocid.data.loadScanCheckpoint
import org.sunsetware.phocid.data.saveCbor
import org.sunsetware.phocid.data.scanTracks
import org.sunsetware.phocid.globals.GlobalData
import org.sunsetware.phocid.ui.views.library.LibraryScreenTabInfo

internal data class ScanInputs(
    val forced: Boolean,
    val oldIndex: UnfilteredTrackIndex?,
)

internal fun resolveScanInputs(
    force: Boolean,
    checkpoint: ScanCheckpoint?,
    currentIndex: UnfilteredTrackIndex,
): ScanInputs {
    return when {
        force -> ScanInputs(forced = true, oldIndex = null)
        checkpoint == null -> ScanInputs(forced = false, oldIndex = currentIndex)
        checkpoint.forced ->
            // A forced scan must re-extract everything, so it cannot reuse the old index for
            // tracks that had not been scanned yet.
            ScanInputs(forced = true, oldIndex = UnfilteredTrackIndex(null, checkpoint.tracks))
        else ->
            ScanInputs(
                forced = false,
                oldIndex = currentIndex.copy(tracks = currentIndex.tracks + checkpoint.tracks),
            )
    }
}

class MainViewModel(private val application: Application) : AndroidViewModel(application) {
    private val _initialized = MutableStateFlow(false)
    val initialized = _initialized.asStateFlow()
    private val initializationStarted = AtomicBoolean(false)
    private val scanMutex = Mutex()

    lateinit var playerManager: PlayerManager
    lateinit var uiManager: UiManager

    val preferences
        get() = GlobalData.preferences.asStateFlow()

    val unfilteredTrackIndex
        get() = GlobalData.unfilteredTrackIndex.asStateFlow()

    val libraryIndex
        get() = GlobalData.libraryIndex

    val playlistManager
        get() = GlobalData.playlistManager

    val listeningHistory
        get() = GlobalData.listeningHistory

    val libraryScanActive
        get() = GlobalData.libraryScanActive.asStateFlow()

    val analysisIndex
        get() = GlobalData.analysisIndex

    val lyricsCache = AtomicReference(null as Pair<Long, Lyrics>?)
    val playlistIoDirectory = MutableStateFlow(null as Uri?)
    private val _libraryScanState = MutableStateFlow(null as Boolean?)
    /**
     * - null: not scanning
     * - true: forced (manual)
     * - false: not forced (auto)
     */
    val libraryScanState = _libraryScanState.asStateFlow()
    private val _libraryScanProgress = MutableStateFlow(null as Pair<Int, Int>?)
    val libraryScanProgress = _libraryScanProgress.asStateFlow()

    fun initialize() {
        if (!initializationStarted.getAndSet(true)) {
            viewModelScope.launch {
                GlobalData.initialized.await()
                playerManager =
                    PlayerManager(GlobalData.playerState, GlobalData.playerTransientState)
                uiManager =
                    UiManager(
                        application.applicationContext,
                        viewModelScope,
                        preferences,
                        libraryIndex,
                        GlobalData.analysisIndex,
                        playlistManager,
                    )
                playerManager.initialize(application.applicationContext)
                _initialized.update { true }
            }
        }
    }

    override fun onCleared() {
        playerManager.close()
        uiManager.close()
        super.onCleared()
    }

    /** Whether an interrupted scan is waiting to be resumed without user input. */
    fun shouldScanLibraryAutomatically(): Boolean {
        return GlobalData.pendingLibraryScan.get()
    }

    /** Whether the library has been indexed before, including installations without the flag. */
    fun hasLibraryBeenScanned(): Boolean {
        val trackIndex = unfilteredTrackIndex.value
        return preferences.value.libraryScanCompleted ||
            trackIndex.version != null ||
            trackIndex.tracks.isNotEmpty()
    }

    @OptIn(ExperimentalSerializationApi::class)
    fun scanLibrary(force: Boolean): Job {
        return viewModelScope.launch {
            withContext(Dispatchers.IO) {
                if (scanMutex.tryLock()) {
                    Log.d("Phocid", "Library scan started")
                    try {
                        _libraryScanProgress.update { null }
                        _libraryScanState.update { force }

                        val context = application.applicationContext
                        val checkpoint = if (force) null else loadScanCheckpoint(context)
                        val resumeTracks = if (checkpoint != null) checkpoint.tracks else emptyMap()
                        val scanInputs =
                            resolveScanInputs(
                                force = force,
                                checkpoint = checkpoint,
                                currentIndex = unfilteredTrackIndex.value,
                            )
                        val scanForce = scanInputs.forced
                        val oldIndex = scanInputs.oldIndex
                        GlobalData.pendingLibraryScan.set(true)
                        val currentTracksAtScanStart = unfilteredTrackIndex.value.tracks

                        if (scanForce || preferences.value.alwaysRescanMediaStore) {
                            // Try to obtain all external storage paths through hack.
                            // Result from getExternalStorageDirectory() is still kept in case the
                            // hack no longer works.
                            val storages =
                                context
                                    .getExternalFilesDirs(null)
                                    .mapNotNull {
                                        it?.parentFile?.parentFile?.parentFile?.parentFile?.path
                                    }
                                    .plus(Environment.getExternalStorageDirectory().path)
                                    .distinct()
                                    .toTypedArray()
                            withTimeoutOrNull(5.seconds) {
                                suspendCancellableCoroutine<Unit> { continuation ->
                                    MediaScannerConnection.scanFile(
                                        context,
                                        storages,
                                        arrayOf("audio/*"),
                                    ) { _, _ ->
                                        if (continuation.isActive) {
                                            continuation.resume(Unit)
                                        }
                                    }
                                }
                            }
                        }

                        // Tracks from a completed previous index that are not re-extracted are
                        // available to the analysis worker immediately.
                        val scanBaseTracks =
                            if (scanForce) resumeTracks
                            else currentTracksAtScanStart + resumeTracks
                        GlobalData.scanTracks.value = scanBaseTracks
                        GlobalData.libraryScanActive.value = true
                        GlobalData.scanTick.update { it + 1 }
                        val newTrackIndex =
                            scanTracks(
                                context,
                                preferences.value.advancedMetadataExtraction,
                                preferences.value.disableArtworkColorExtraction,
                                scanForce,
                                resumeTracks,
                                oldIndex,
                                preferences.value.artistMetadataSeparators,
                                preferences.value.artistMetadataSeparatorExceptions,
                                preferences.value.genreMetadataSeparators,
                                preferences.value.genreMetadataSeparatorExceptions,
                                onProgressReport = { current, total ->
                                    _libraryScanProgress.update { current to total }
                                },
                                onTracksScanned = { tracks ->
                                    GlobalData.scanTracks.update {
                                        it + tracks.associateBy(Track::id)
                                    }
                                    GlobalData.scanTick.update { it + 1 }
                                },
                            )
                        if (newTrackIndex != null) {
                            // Persist the completed index before dropping the checkpoint, so that
                            // the results survive a process death in between the two operations.
                            if (saveCbor(context, TRACK_INDEX_FILE_NAME, false, newTrackIndex)) {
                                deleteScanCheckpoint(context)
                                GlobalData.pendingLibraryScan.set(false)
                                GlobalData.preferences.update {
                                    it.copy(libraryScanCompleted = true)
                                }
                            }
                            GlobalData.unfilteredTrackIndex.update { newTrackIndex }
                            GlobalData.libraryIndex.first {
                                it.flowVersion >= newTrackIndex.flowVersion
                            }
                            GlobalData.analysisManager.requestAnalyze()
                            Log.d("Phocid", "Library scan completed")
                        } else {
                            Log.d("Phocid", "Library scan aborted: permission denied")
                            if (loadScanCheckpoint(context) == null) {
                                GlobalData.pendingLibraryScan.set(false)
                            }
                        }
                        playlistManager.syncPlaylists()
                    } finally {
                        scanMutex.unlock()
                        // The completed index (or the previously saved one if the scan aborted)
                        // supersedes the incremental scan snapshot.
                        GlobalData.scanTracks.value = emptyMap()
                        GlobalData.libraryScanActive.value = false
                        GlobalData.scanTick.update { it + 1 }
                        _libraryScanState.update { null }
                    }
                } else {
                    scanMutex.withLock {}
                }
            }
        }
    }

    fun updatePreferences(transform: (Preferences) -> Preferences) {
        GlobalData.preferences.update(transform)
    }

    fun updateTabInfo(index: Int, transform: (LibraryScreenTabInfo) -> LibraryScreenTabInfo) {
        GlobalData.preferences.update { preferences ->
            val type = preferences.tabs[index].type
            preferences.copy(
                tabSettings =
                    preferences.tabSettings.mapValues {
                        if (it.key == type) transform(it.value) else it.value
                    },
            )
        }
    }
}
