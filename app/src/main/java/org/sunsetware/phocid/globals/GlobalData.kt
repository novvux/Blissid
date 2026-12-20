package org.sunsetware.phocid.globals

import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.sunsetware.phocid.data.AnalysisIndex
import org.sunsetware.phocid.data.AnalysisManager
import org.sunsetware.phocid.data.LibraryIndex
import org.sunsetware.phocid.data.ListeningHistory
import org.sunsetware.phocid.data.PlayerState
import org.sunsetware.phocid.data.PlayerTransientState
import org.sunsetware.phocid.data.PlaylistManager
import org.sunsetware.phocid.data.Preferences
import org.sunsetware.phocid.data.Track
import org.sunsetware.phocid.data.UnfilteredTrackIndex

/**
 * These are meant for sharing data between contexts. End consumers should not read these directly!
 *
 * Initialized and saved by [org.sunsetware.phocid.MainApplication].
 */
object GlobalData {
    val initialized = CompletableDeferred<Unit>()

    /** Whether an interrupted library scan is waiting to be resumed. */
    val pendingLibraryScan = AtomicBoolean(false)

    /**
     * Tracks finalized by an in-progress library scan, keyed by id. They are published before the
     * scan completes so bliss analysis can start working on them while metadata extraction is
     * still running. Cleared when the scan finishes.
     */
    val scanTracks = MutableStateFlow<Map<Long, Track>>(emptyMap())

    /** Whether a library scan is currently running. */
    val libraryScanActive = MutableStateFlow(false)

    /** Incremented whenever [scanTracks] changes or a scan starts/finishes. */
    val scanTick = MutableStateFlow(0L)

    @Volatile lateinit var preferences: MutableStateFlow<Preferences>
    @Volatile lateinit var unfilteredTrackIndex: MutableStateFlow<UnfilteredTrackIndex>
    @Volatile lateinit var playerState: MutableStateFlow<PlayerState>

    val playerTransientState = MutableStateFlow(PlayerTransientState())

    @Volatile lateinit var libraryIndex: StateFlow<LibraryIndex>

    @Volatile lateinit var analysisIndex: MutableStateFlow<AnalysisIndex>
    @Volatile lateinit var listeningHistory: MutableStateFlow<ListeningHistory>
    @Volatile lateinit var analysisManager: AnalysisManager

    @Volatile lateinit var playlistManager: PlaylistManager
}
