package org.sunsetware.phocid

import android.app.PendingIntent
import android.content.Intent
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.audiofx.AudioEffect
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionParameters.AudioOffloadPreferences
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioOffloadSupportProvider
import androidx.media3.session.CommandButton
import androidx.media3.session.LibraryResult
import androidx.media3.session.MediaLibraryService
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSession.ConnectionResult
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionError
import androidx.media3.session.SessionResult
import com.google.common.collect.ImmutableList
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import java.util.UUID
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.sunsetware.phocid.data.DefaultShuffleMode
import org.sunsetware.phocid.data.RealizedPlaylist
import org.sunsetware.phocid.data.capturePlayerStateSnapshot
import org.sunsetware.phocid.data.captureTransientState
import org.sunsetware.phocid.data.effectiveListeningHistory
import org.sunsetware.phocid.data.effectiveRecommendationFeedbackEnabled
import org.sunsetware.phocid.data.getChildMediaItems
import org.sunsetware.phocid.data.getMediaItem
import org.sunsetware.phocid.data.isFavorite
import org.sunsetware.phocid.data.recommendFromSeeds
import org.sunsetware.phocid.data.recommendationOptions
import org.sunsetware.phocid.data.restorePlayerState
import org.sunsetware.phocid.data.search
import org.sunsetware.phocid.data.transformMediaSessionCallbackItems
import org.sunsetware.phocid.data.transformOnAddTracks
import org.sunsetware.phocid.data.transformOnSetTracks
import org.sunsetware.phocid.globals.GlobalData
import org.sunsetware.phocid.service.AudioOffloadErrors
import org.sunsetware.phocid.service.AudioOffloadFallback
import org.sunsetware.phocid.service.CrossfadeController
import org.sunsetware.phocid.service.CustomizedBitmapLoader
import org.sunsetware.phocid.service.CustomizedPlayer
import org.sunsetware.phocid.service.NotificationButton
import org.sunsetware.phocid.service.PlaybackCache
import org.sunsetware.phocid.utils.Random

private data class PlaybackPreferences(
    val playOnOutputDeviceConnection: Boolean,
    val pauseOnFocusLoss: Boolean,
    val autoplay: Boolean,
    val audioOffloading: Boolean,
    val crossfadeDurationSeconds: Int,
    val crossfadeBeatMatching: Boolean,
    val reshuffleOnRepeat: Boolean,
    val defaultShuffleModeTrack: DefaultShuffleMode,
    val defaultShuffleModeList: DefaultShuffleMode,
    val maxSeekToPreviousPositionMs: Long,
)

private const val AUTOPLAY_TRACK_COUNT = 20
private const val AUTOPLAY_SEED_COUNT = 5

@OptIn(UnstableApi::class)
class PlaybackService : MediaLibraryService() {
    private var mediaSession: MediaLibrarySession? = null
    private val mainScope = MainScope()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var playerStateCaptureScheduled = false
    private var playerStateCaptureJob: Job? = null
    private val timerMutex = Mutex()
    @Volatile private var timerTarget = -1L
    @Volatile private var timerJob = null as Job?
    @Volatile private var timerFinishLastTrack = true
    @Volatile private var playOnOutputDeviceConnection = false
    @Volatile private var audioOffloading = true
    @Volatile private var autoplayEnabled = true
    private var autoplayJob: Job? = null
    private val offloadFallback = AudioOffloadFallback.processWide
    private var appliedOffloadPreferences: AudioOffloadPreferences? = null
    private lateinit var playbackCache: PlaybackCache
    private var bitmapLoader: CustomizedBitmapLoader? = null
    private lateinit var crossfade: CrossfadeController
    @Volatile private var offloadedPlaybackActive = false
    @Volatile private var offloadRecoveryAttempted = false
    @Volatile private var lastIndex = null as Int?
    private var listeningTrackId: Long? = null
    private var listeningTrackStartedAt = 0L
    private var listeningTrackPlayedMs = 0L
    private var listeningTrackMarkedRecent = false
    @Volatile private var reshuffleOnRepeat = false
    @Volatile private var defaultShuffleModeTrack = DefaultShuffleMode.KEEP_CURRENT
    @Volatile private var defaultShuffleModeList = DefaultShuffleMode.KEEP_CURRENT

    override fun onCreate() {
        super.onCreate()
        runBlocking { GlobalData.initialized.await() }

        playbackCache = PlaybackCache(this)
        val mediaSourceFactory = playbackCache.mediaSourceFactory(this)
        val player =
            CustomizedPlayer(
                this,
                GlobalData.preferences.value.previousButtonRestartsCurrentTrack
                    .maxSeekToPreviousPositionMs,
                offloadFallback,
                mediaSourceFactory,
            )

        crossfade =
            CrossfadeController(this, player.inner, player.audioAttributes, mediaSourceFactory)
        crossfade.setDurationMs(
            GlobalData.preferences.value.crossfadeDurationSeconds * 1000L,
        )
        crossfade.setBeatMatchingEnabled(GlobalData.preferences.value.crossfadeBeatMatching)

        // Apply the offload preference before playback starts. media3 falls back to PCM decoding
        // automatically when the device cannot offload the current format.
        audioOffloading = GlobalData.preferences.value.audioOffloading
        player.updateAudioOffloading(audioOffloading)
        logOpusOffloadSupport(player)

        // Integrate with system equalizer.
        sendBroadcast(
            Intent(AudioEffect.ACTION_OPEN_AUDIO_EFFECT_CONTROL_SESSION).apply {
                putExtra(AudioEffect.EXTRA_AUDIO_SESSION, player.inner.audioSessionId)
                putExtra(AudioEffect.EXTRA_PACKAGE_NAME, packageName)
            },
        )
        player.addListener(createListener(player))
        player.inner.addAnalyticsListener(createAnalyticsListener(player))

        // Register listener for auto playback on device connection.
        // Must register before restoring the state, or it'll unexpectedly start playback
        // on app startup.
        getSystemService(AudioManager::class.java)
            .registerAudioDeviceCallback(audioDeviceCallback, null)

        // Restore state.
        player.restorePlayerState(
            GlobalData.playerState.value,
            GlobalData.unfilteredTrackIndex.value,
        )
        mainScope.launch {
            GlobalData.preferences
                .map {
                    PlaybackPreferences(
                        it.playOnOutputDeviceConnection,
                        it.pauseOnFocusLoss,
                        it.autoplay,
                        it.audioOffloading,
                        it.crossfadeDurationSeconds,
                        it.crossfadeBeatMatching,
                        it.reshuffleOnRepeat,
                        it.defaultShuffleModeTrack,
                        it.defaultShuffleModeList,
                        it.previousButtonRestartsCurrentTrack.maxSeekToPreviousPositionMs,
                    )
                }
                .distinctUntilChanged()
                .onEach { preferences ->
                    playOnOutputDeviceConnection = preferences.playOnOutputDeviceConnection
                    player.setAudioAttributes(player.audioAttributes, preferences.pauseOnFocusLoss)
                    autoplayEnabled = preferences.autoplay
                    audioOffloading = preferences.audioOffloading
                    crossfade.setDurationMs(preferences.crossfadeDurationSeconds * 1000L)
                    crossfade.setBeatMatchingEnabled(preferences.crossfadeBeatMatching)
                    player.updateAudioOffloading(audioOffloading)
                    reshuffleOnRepeat = preferences.reshuffleOnRepeat
                    defaultShuffleModeTrack = preferences.defaultShuffleModeTrack
                    defaultShuffleModeList = preferences.defaultShuffleModeList
                    player.inner.setMaxSeekToPreviousPositionMs(
                        preferences.maxSeekToPreviousPositionMs,
                    )
                }
                .collect()
        }

        bitmapLoader = CustomizedBitmapLoader(this)
        mediaSession =
            MediaLibrarySession.Builder(
                    this,
                    player,
                    createMediaSessionCallback(player, playerCommands),
                )
                .setSessionActivity(
                    PendingIntent.getActivity(
                        this,
                        0,
                        packageManager.getLaunchIntentForPackage(packageName),
                        PendingIntent.FLAG_IMMUTABLE,
                    ),
                )
                .setBitmapLoader(bitmapLoader!!)
                .setSessionExtras(
                    Bundle().apply { putInt(AUDIO_SESSION_ID_KEY, player.inner.audioSessionId) },
                )
                .setMediaButtonPreferences(commandButtons(player))
                .build()

        // Update command buttons on global data changes.
        mainScope.launch {
            GlobalData.preferences
                .combine(GlobalData.playlistManager.playlists) { preferences, playlists ->
                    preferences.notificationButtons to playlists
                }
                .distinctUntilChanged()
                .onEach { updateMediaButtonPreferences(player) }
                .collect()
        }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaLibrarySession? {
        return mediaSession
    }

    override fun onTaskRemoved(rootIntent: Intent?) {}

    override fun onDestroy() {
        finishListeningSession()
        mainHandler.removeCallbacksAndMessages(null)
        getSystemService(AudioManager::class.java)
            .unregisterAudioDeviceCallback(audioDeviceCallback)
        if (::crossfade.isInitialized) crossfade.close()
        mediaSession?.run {
            player.release()
            release()
            mediaSession = null
        }
        bitmapLoader?.close()
        bitmapLoader = null
        if (::playbackCache.isInitialized) playbackCache.close()
        mainScope.cancel()
        super.onDestroy()
    }

    // region Initialization details

    /**
     * [capturePlayerState] walks the whole play queue, so calling it synchronously for every player
     * event can block the main thread for seconds on large queues when many events fire in quick
     * succession (e.g. renderer retries). Coalesce bursts into one capture.
     */
    private fun schedulePlayerStateCapture(player: Player) {
        if (playerStateCaptureScheduled) return
        playerStateCaptureScheduled = true
        mainHandler.postDelayed(
            {
                playerStateCaptureScheduled = false
                val snapshot = player.capturePlayerStateSnapshot()
                playerStateCaptureJob?.cancel()
                playerStateCaptureJob =
                    mainScope.launch {
                        val state =
                            withContext(Dispatchers.Default) { snapshot.resolve() }
                        GlobalData.playerState.update { state }
                    }
            },
            100,
        )
    }

    private fun pauseListeningSession() {
        if (listeningTrackId != null && listeningTrackStartedAt != 0L) {
            listeningTrackPlayedMs += SystemClock.elapsedRealtime() - listeningTrackStartedAt
            listeningTrackStartedAt = 0L
        }
    }

    private fun finishListeningSession() {
        val trackId = listeningTrackId ?: return
        pauseListeningSession()
        val playedMs = listeningTrackPlayedMs
        listeningTrackId = null
        listeningTrackPlayedMs = 0L
        // Drop the session without recording anything when the user turned statistics off.
        if (!GlobalData.preferences.value.statisticsEnabled) return
        val durationMs =
            GlobalData.libraryIndex.value.tracks[trackId]?.duration?.inWholeMilliseconds ?: 0L
        val thresholdMs =
            if (durationMs > 0) (durationMs / 2).coerceIn(10_000L, 60_000L) else 10_000L
        val now = System.currentTimeMillis()
        val completion =
            if (durationMs > 0) (playedMs.toFloat() / durationMs).coerceIn(0f, 1f) else 0f
        GlobalData.listeningHistory.update { history ->
            if (playedMs >= thresholdMs) history.recordPlay(trackId, now, completion)
            else history.recordSkip(trackId, now)
        }
    }

    private fun maybeAutoplay(player: Player) {
        if (!autoplayEnabled || !player.playWhenReady || autoplayJob != null) return
        val preferences = GlobalData.preferences.value
        val history = preferences.effectiveListeningHistory(GlobalData.listeningHistory.value)
        val library = GlobalData.libraryIndex.value
        val seeds =
            if (preferences.statisticsEnabled) {
                history.entries.entries
                    .asSequence()
                    .filter { it.value.lastPlayedAt > 0 && !it.value.disliked }
                    .sortedByDescending { it.value.lastPlayedAt }
                    .mapNotNull { library.tracks[it.key] }
                    .take(AUTOPLAY_SEED_COUNT)
                    .toList()
            } else {
                // Without statistics, continue the playlist that just ended: seed from its
                // most recent tracks instead of listening history.
                val analysisIndex = GlobalData.analysisIndex.value
                (player.currentMediaItemIndex downTo 0)
                    .asSequence()
                    .mapNotNull { player.getMediaItemAt(it).mediaId.toLongOrNull() }
                    .distinct()
                    .mapNotNull { library.tracks[it] }
                    .filter { analysisIndex.entries[it.id]?.features != null }
                    .take(AUTOPLAY_SEED_COUNT)
                    .toList()
            }
        if (seeds.isEmpty()) return
        val queueIds =
            (0..<player.mediaItemCount)
                .mapNotNull { player.getMediaItemAt(it).mediaId.toLongOrNull() }
                .toSet()
        autoplayJob = mainScope.launch {
            try {
                val recommendations =
                    withContext(Dispatchers.Default) {
                            recommendFromSeeds(
                                seeds,
                                library,
                                GlobalData.analysisIndex.value,
                                count = AUTOPLAY_TRACK_COUNT,
                                metric = preferences.radioMetric,
                                history = history,
                                now = System.currentTimeMillis(),
                                useNegativeFeedback =
                                    preferences.effectiveRecommendationFeedbackEnabled,
                                options = preferences.recommendationOptions(),
                            )
                        }
                        .filter { it.id !in queueIds }
                // The user may have started something else, or disabled statistics, while this
                // was generated.
                if (
                    recommendations.isEmpty() ||
                        (preferences.statisticsEnabled &&
                            !GlobalData.preferences.value.statisticsEnabled) ||
                        player.playbackState != Player.STATE_ENDED
                ) {
                    return@launch
                }
                player.addMediaItems(recommendations.map { it.getMediaItem(null) })
                player.play()
            } finally {
                autoplayJob = null
            }
        }
    }

    private fun updateListeningSession(player: Player) {
        if (!GlobalData.preferences.value.statisticsEnabled) {
            listeningTrackId = null
            listeningTrackPlayedMs = 0L
            listeningTrackStartedAt = 0L
            listeningTrackMarkedRecent = false
            return
        }
        val trackId = player.currentMediaItem?.mediaId?.toLongOrNull()
        if (trackId != listeningTrackId) {
            val previousTrackId = listeningTrackId
            finishListeningSession()
            if (previousTrackId != null && trackId != null) {
                GlobalData.listeningHistory.update {
                    it.recordTransition(previousTrackId, trackId)
                }
            }
            listeningTrackId = trackId
            listeningTrackPlayedMs = 0L
            listeningTrackStartedAt = 0L
            listeningTrackMarkedRecent = false
        }
        if (player.isPlaying) {
            if (listeningTrackStartedAt == 0L) {
                listeningTrackStartedAt = SystemClock.elapsedRealtime()
            }
            if (!listeningTrackMarkedRecent && trackId != null) {
                listeningTrackMarkedRecent = true
                GlobalData.listeningHistory.update { history ->
                    history.markRecentlyPlayed(trackId, System.currentTimeMillis())
                }
            }
        }
    }

    private fun createListener(player: CustomizedPlayer): Player.Listener {
        return object : Player.Listener {
            override fun onEvents(player: Player, events: Player.Events) {
                schedulePlayerStateCapture(player)
                GlobalData.playerTransientState.update { player.captureTransientState() }
                if (
                    events.containsAny(
                        Player.EVENT_TIMELINE_CHANGED,
                        Player.EVENT_MEDIA_ITEM_TRANSITION,
                        Player.EVENT_REPEAT_MODE_CHANGED,
                        Player.EVENT_SHUFFLE_MODE_ENABLED_CHANGED,
                    )
                ) {
                    updateMediaButtonPreferences(player)
                }

                if (
                    events.contains(Player.EVENT_PLAYBACK_STATE_CHANGED) &&
                        player.playbackState == Player.STATE_ENDED
                ) {
                    finishListeningSession()
                    maybeAutoplay(player)
                }
                if (events.contains(Player.EVENT_IS_PLAYING_CHANGED)) {
                    if (player.isPlaying) updateListeningSession(player)
                    else pauseListeningSession()
                }
                if (
                    events.containsAny(
                        Player.EVENT_IS_PLAYING_CHANGED,
                        Player.EVENT_PLAYBACK_STATE_CHANGED,
                    )
                ) {
                    syncAudioSessionId(player)
                }
                if (
                    timerTarget >= 0 &&
                        events.containsAny(
                            Player.EVENT_IS_PLAYING_CHANGED,
                            Player.EVENT_MEDIA_ITEM_TRANSITION,
                        )
                ) {
                    mainScope.launch {
                        timerMutex.withLock {
                            if (
                                timerTarget >= 0 &&
                                    SystemClock.elapsedRealtime() >= timerTarget &&
                                    timerFinishLastTrack
                            ) {
                                player.pause()
                                timerTarget = -1
                                mediaSession?.updateSessionExtras { putLong(TIMER_TARGET_KEY, -1) }
                                timerJob?.cancel()
                                timerJob = null
                            }
                        }
                    }
                }
            }

            override fun onAudioSessionIdChanged(audioSessionId: Int) {
                syncAudioSessionId(player)
            }

            override fun onShuffleModeEnabledChanged(shuffleModeEnabled: Boolean) {
                // onEvent won't trigger for this...
                schedulePlayerStateCapture(player)
                updateMediaButtonPreferences(player)
            }

            override fun onPlaybackParametersChanged(playbackParameters: PlaybackParameters) {
                player.updateAudioOffloading(audioOffloading)
            }

            override fun onPlayerError(error: PlaybackException) {
                if (!AudioOffloadErrors.isOffloadErrorCode(error.errorCode)) return

                val mediaItemIndex = player.currentMediaItemIndex
                val position = player.currentPosition
                val playWhenReady = player.playWhenReady
                disableOffloadAfterFailure(player, error, error.errorCode)

                // A fatal offload error stops the player. Retry the same item from the same
                // position, now on the PCM path. Only once, so a persistent non-offload error
                // can't turn this into a retry loop of our own. Posted to leave the error
                // dispatch before mutating the player.
                if (offloadRecoveryAttempted) return
                offloadRecoveryAttempted = true
                mainHandler.post {
                    player.prepare()
                    player.seekTo(mediaItemIndex, position)
                    player.playWhenReady = playWhenReady
                }
            }

            override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                if (
                    player.currentMediaItemIndex == 0 &&
                        lastIndex == player.mediaItemCount - 1 &&
                        (reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO ||
                            reason == Player.MEDIA_ITEM_TRANSITION_REASON_SEEK) &&
                        player.shuffleModeEnabled &&
                        reshuffleOnRepeat &&
                        player.mediaItemCount > 2
                ) {
                    player.seekTo(Random.nextInt(0, player.mediaItemCount - 1), 0)
                    player.disableShuffle()
                    player.enableShuffle()
                }
                lastIndex = player.currentMediaItemIndex
                updateListeningSession(player)
            }
        }
    }

    private fun createAnalyticsListener(player: CustomizedPlayer): AnalyticsListener {
        return object : AnalyticsListener {
            override fun onAudioTrackInitialized(
                eventTime: AnalyticsListener.EventTime,
                audioTrackConfig: AudioSink.AudioTrackConfig,
            ) {
                offloadedPlaybackActive = audioTrackConfig.offload
            }

            override fun onAudioTrackReleased(
                eventTime: AnalyticsListener.EventTime,
                audioTrackConfig: AudioSink.AudioTrackConfig,
            ) {
                if (audioTrackConfig.offload) offloadedPlaybackActive = false
            }

            override fun onAudioSinkError(
                eventTime: AnalyticsListener.EventTime,
                audioSinkError: Exception,
            ) {
                if (
                    !audioOffloading ||
                        offloadFallback.isDisabled ||
                        !AudioOffloadErrors.isOffloadAudioSinkError(
                            audioSinkError,
                            offloadedPlaybackActive,
                        )
                ) {
                    return
                }
                // This fires before media3 retries the failed renderer, so disabling offload
                // here is what breaks the infinite recovery loop on broken HALs.
                disableOffloadAfterFailure(player, audioSinkError)
            }
        }
    }

    private val defaultLibraryParams =
        LibraryParams.Builder().setOffline(true).setRecent(false).setSuggested(false).build()

    private fun createMediaSessionCallback(
        player: CustomizedPlayer,
        commands: Map<String, (CustomizedPlayer, MediaSession, Bundle) -> Unit>,
    ): MediaLibrarySession.Callback {
        return object : MediaLibrarySession.Callback {
            override fun onGetLibraryRoot(
                session: MediaLibrarySession,
                browser: MediaSession.ControllerInfo,
                params: LibraryParams?,
            ): ListenableFuture<LibraryResult<MediaItem>> {
                return Futures.immediateFuture(
                    LibraryResult.ofItem(
                        MediaItem.Builder()
                            .setMediaId(ROOT_MEDIA_ID)
                            .setMediaMetadata(
                                MediaMetadata.Builder()
                                    .setMediaType(MediaMetadata.MEDIA_TYPE_FOLDER_MIXED)
                                    .setIsBrowsable(true)
                                    .setIsPlayable(false)
                                    .build(),
                            )
                            .build(),
                        defaultLibraryParams,
                    ),
                )
            }

            override fun onGetChildren(
                session: MediaLibrarySession,
                browser: MediaSession.ControllerInfo,
                parentId: String,
                page: Int,
                pageSize: Int,
                params: LibraryParams?,
            ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> {
                return Futures.immediateFuture(
                    getChildMediaItems(
                            GlobalData.preferences.value,
                            GlobalData.libraryIndex.value,
                            GlobalData.playlistManager.playlists.value,
                            parentId,
                        )
                        ?.let {
                            LibraryResult.ofItemList(
                                it.drop(pageSize * page).take(pageSize),
                                defaultLibraryParams,
                            )
                        } ?: LibraryResult.ofError(SessionError.ERROR_NOT_SUPPORTED),
                )
            }

            override fun onSearch(
                session: MediaLibrarySession,
                browser: MediaSession.ControllerInfo,
                query: String,
                params: LibraryParams?,
            ): ListenableFuture<LibraryResult<Void>> {
                val preferences = GlobalData.preferences.value
                val libraryIndex = GlobalData.libraryIndex.value
                val result =
                    libraryIndex.tracks.values.search(query, preferences.searchCollator).map {
                        it.getMediaItem(null)
                    }
                session.notifySearchResultChanged(browser, query, result.size, defaultLibraryParams)
                return Futures.immediateFuture(LibraryResult.ofVoid())
            }

            override fun onGetSearchResult(
                session: MediaLibrarySession,
                browser: MediaSession.ControllerInfo,
                query: String,
                page: Int,
                pageSize: Int,
                params: LibraryParams?,
            ): ListenableFuture<LibraryResult<ImmutableList<MediaItem>>> {
                val preferences = GlobalData.preferences.value
                val libraryIndex = GlobalData.libraryIndex.value
                val result =
                    libraryIndex.tracks.values.search(query, preferences.searchCollator).map {
                        it.getMediaItem(null)
                    }
                return Futures.immediateFuture(
                    LibraryResult.ofItemList(
                        result.drop(page * pageSize).take(pageSize),
                        defaultLibraryParams,
                    ),
                )
            }

            override fun onSetMediaItems(
                mediaSession: MediaSession,
                controller: MediaSession.ControllerInfo,
                mediaItems: List<MediaItem>,
                startIndex: Int,
                startPositionMs: Long,
            ): ListenableFuture<MediaSession.MediaItemsWithStartPosition> {
                val preferences = GlobalData.preferences.value
                val libraryIndex = GlobalData.libraryIndex.value
                val playerState = GlobalData.playerState.value
                val playlists = GlobalData.playlistManager.playlists.value
                val items =
                    transformMediaSessionCallbackItems(
                        preferences,
                        libraryIndex,
                        playlists,
                        mediaItems,
                    )
                val shuffle =
                    if (startIndex != C.INDEX_UNSET) {
                        when (defaultShuffleModeTrack) {
                            DefaultShuffleMode.KEEP_CURRENT -> playerState.shuffle
                            DefaultShuffleMode.OFF -> false
                            DefaultShuffleMode.ON -> true
                        }
                    } else {
                        when (defaultShuffleModeList) {
                            DefaultShuffleMode.KEEP_CURRENT -> playerState.shuffle
                            DefaultShuffleMode.OFF -> false
                            DefaultShuffleMode.ON -> true
                        }
                    }
                player.setShuffleModeEnabledWithoutReshuffle(shuffle)
                val (newItems, seekIndex) =
                    transformOnSetTracks(shuffle, items, startIndex.takeIf { it != C.INDEX_UNSET })
                return Futures.immediateFuture(
                    MediaSession.MediaItemsWithStartPosition(newItems, seekIndex, startPositionMs),
                )
            }

            override fun onAddMediaItems(
                mediaSession: MediaSession,
                controller: MediaSession.ControllerInfo,
                /** These only contain valid [MediaItem.mediaId]s; all other fields are null */
                mediaItems: List<MediaItem>,
            ): ListenableFuture<List<MediaItem>> {
                val preferences = GlobalData.preferences.value
                val libraryIndex = GlobalData.libraryIndex.value
                val playerState = GlobalData.playerState.value
                val playlists = GlobalData.playlistManager.playlists.value
                val items =
                    transformMediaSessionCallbackItems(
                        preferences,
                        libraryIndex,
                        playlists,
                        mediaItems,
                    )
                return Futures.immediateFuture(transformOnAddTracks(playerState, items))
            }

            override fun onCustomCommand(
                session: MediaSession,
                controller: MediaSession.ControllerInfo,
                customCommand: SessionCommand,
                args: Bundle,
            ): ListenableFuture<SessionResult> {
                val command = commands[customCommand.customAction]
                if (command != null) {
                    command(player, session, args)
                    return Futures.immediateFuture(SessionResult(SessionResult.RESULT_SUCCESS))
                } else {
                    return Futures.immediateFuture(SessionResult(SessionError.ERROR_NOT_SUPPORTED))
                }
            }

            override fun onConnect(
                session: MediaSession,
                controller: MediaSession.ControllerInfo,
            ): ConnectionResult {
                return ConnectionResult.AcceptedResultBuilder(session, controller)
                    .setAvailableSessionCommands(
                        ConnectionResult.DEFAULT_SESSION_AND_LIBRARY_COMMANDS.buildUpon()
                            .addSessionCommands(
                                commands.map { (command, _) ->
                                    SessionCommand(command, Bundle.EMPTY)
                                },
                            )
                            .build(),
                    )
                    .setMediaButtonPreferences(commandButtons(player))
                    .build()
            }
        }
    }

    private val audioDeviceCallback =
        object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo?>?) {
                if (playOnOutputDeviceConnection) {
                    mediaSession?.player?.play()
                }
            }
        }

    // endregion

    // region Commands

    private val playerCommands =
        mapOf(
            SET_TIMER_COMMAND to ::onSetTimer,
            EXTERNAL_REPEAT_COMMAND to ::onExternalRepeat,
            EXTERNAL_SHUFFLE_COMMAND to ::onExternalShuffle,
            EXTERNAL_FAVORITE_COMMAND to ::onExternalFavorite,
        )

    private data class CommandButtonsCacheKey(
        val trackId: Long?,
        val repeatMode: Int,
        val shuffleModeEnabled: Boolean,
        val notificationButtons: List<NotificationButton>,
        val playlists: Map<UUID, RealizedPlaylist>,
    )

    private var lastCommandButtonsKey: CommandButtonsCacheKey? = null

    /**
     * Avoids rebuilding notification buttons and doing a full favorites scan on every timeline
     * event (including crossfade handoffs) when the current track and button settings are unchanged.
     */
    private fun updateMediaButtonPreferences(player: Player) {
        val trackId = player.currentMediaItem?.mediaId?.toLongOrNull()
        val key =
            CommandButtonsCacheKey(
                trackId,
                player.repeatMode,
                player.shuffleModeEnabled,
                GlobalData.preferences.value.notificationButtons,
                GlobalData.playlistManager.playlists.value,
            )
        if (key == lastCommandButtonsKey) return
        lastCommandButtonsKey = key
        mediaSession?.setMediaButtonPreferences(commandButtons(player))
    }

    private fun commandButtons(player: Player): List<CommandButton> {
        val trackId = player.currentMediaItem?.mediaId?.toLongOrNull()
        val isFavorite =
            GlobalData.libraryIndex.value.tracks[trackId]?.let {
                GlobalData.playlistManager.playlists.value.isFavorite(it)
            } == true
        return GlobalData.preferences.value.notificationButtons.map {
            it.build(player, isFavorite)
        }
    }

    private fun newTimerJob(player: Player): Job {
        return mainScope.launch {
            while (isActive) {
                timerMutex.withLock {
                    if (
                        timerTarget >= 0 &&
                            SystemClock.elapsedRealtime() >= timerTarget &&
                            (!timerFinishLastTrack || !player.isPlaying)
                    ) {
                        player.pause()
                        timerTarget = -1
                        mediaSession?.updateSessionExtras { putLong(TIMER_TARGET_KEY, -1) }
                        timerJob?.cancel()
                        timerJob = null
                    } else if (timerTarget < 0) {
                        timerJob?.cancel()
                        timerJob = null
                    }
                }

                delay(1.seconds)
            }
        }
    }

    private fun onSetTimer(player: CustomizedPlayer, session: MediaSession, args: Bundle) {
        mainScope.launch {
            timerMutex.withLock {
                val target = args.getLong(TIMER_TARGET_KEY, -1)
                val finishLastTrack = args.getBoolean(TIMER_FINISH_LAST_TRACK_KEY, true)
                timerTarget = target
                timerFinishLastTrack = finishLastTrack
                session.updateSessionExtras {
                    putLong(TIMER_TARGET_KEY, target)
                    putBoolean(TIMER_FINISH_LAST_TRACK_KEY, finishLastTrack)
                }
                timerJob?.cancel()
                timerJob = newTimerJob(player)
            }
        }
    }

    private fun onExternalRepeat(
        player: CustomizedPlayer,
        @Suppress("unused") session: MediaSession,
        @Suppress("unused") args: Bundle,
    ) {
        player.repeatMode =
            when (player.repeatMode) {
                Player.REPEAT_MODE_OFF -> Player.REPEAT_MODE_ALL
                Player.REPEAT_MODE_ALL -> Player.REPEAT_MODE_ONE
                Player.REPEAT_MODE_ONE -> Player.REPEAT_MODE_OFF
                else -> Player.REPEAT_MODE_OFF
            }
    }

    private fun onExternalShuffle(
        player: CustomizedPlayer,
        @Suppress("unused") session: MediaSession,
        @Suppress("unused") args: Bundle,
    ) {
        player.shuffleModeEnabled = !player.shuffleModeEnabled
    }

    private fun onExternalFavorite(
        player: CustomizedPlayer,
        @Suppress("unused") session: MediaSession,
        @Suppress("unused") args: Bundle,
    ) {
        GlobalData.libraryIndex.value.tracks[player.currentMediaItem?.mediaId?.toLongOrNull()]?.let(
            GlobalData.playlistManager::toggleFavorite,
        )
    }

    // endregion

    // region Utils

    private fun syncAudioSessionId(player: Player) {
        val id = player.audioSessionId
        if (
            id != C.AUDIO_SESSION_ID_UNSET &&
                mediaSession?.sessionExtras?.getInt(AUDIO_SESSION_ID_KEY) != id
        ) {
            mediaSession?.updateSessionExtras { putInt(AUDIO_SESSION_ID_KEY, id) }
        }
    }

    private inline fun MediaSession.updateSessionExtras(crossinline action: Bundle.() -> Unit) {
        val bundle = sessionExtras.clone() as Bundle
        action(bundle)
        sessionExtras = bundle
    }

    private fun disableOffloadAfterFailure(
        player: CustomizedPlayer,
        cause: Throwable,
        errorCode: Int? = null,
    ) {
        val firstFailure = offloadFallback.onFailure()
        Log.w(
            "Phocid",
            "Audio offload failed (code=$errorCode, offloaded=$offloadedPlaybackActive, " +
                "failures=${offloadFallback.failureCount}); falling back to PCM for this process",
            cause,
        )
        if (firstFailure) player.updateAudioOffloading(audioOffloading)
    }

    private fun Player.updateAudioOffloading(audioOffloading: Boolean) {
        // Crossfade needs the PCM path: offloaded output adds a large, device-dependent latency,
        // which would misalign the two players during the blend and the handoff.
        val offloadPreferences =
            if (audioOffloading && !offloadFallback.isDisabled && !crossfade.enabled) {
                AudioOffloadPreferences.Builder()
                    .setAudioOffloadMode(AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_ENABLED)
                    // Offload trades gapless transitions for battery savings on devices that
                    // support the format but not gapless offload.
                    .setIsGaplessSupportRequired(false)
                    .setIsSpeedChangeSupportRequired(
                        playbackParameters.speed != 1f || playbackParameters.pitch != 1f,
                    )
                    .build()
            } else {
                AudioOffloadPreferences.Builder()
                    .setAudioOffloadMode(AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_DISABLED)
                    .build()
            }
        // Setting track selection parameters can trigger track reselection. The preference
        // collector and playback-parameter changes often produce the same values.
        if (offloadPreferences == appliedOffloadPreferences) return
        appliedOffloadPreferences = offloadPreferences
        trackSelectionParameters =
            trackSelectionParameters
                .buildUpon()
                .setAudioOffloadPreferences(offloadPreferences)
                .build()
    }

    private fun logOpusOffloadSupport(player: CustomizedPlayer) {
        val format =
            Format.Builder()
                .setSampleMimeType(MimeTypes.AUDIO_OPUS)
                .setSampleRate(48_000)
                .setChannelCount(2)
                .build()
        val support =
            offloadFallback.getAudioOffloadSupport(
                format,
                player.audioAttributes,
                DefaultAudioOffloadSupportProvider(this),
            )
        Log.i(
            "Phocid",
            "Audio offload preference=$audioOffloading Opus offload supported=${support.isFormatSupported} gapless=${support.isGaplessSupported} speedChange=${support.isSpeedChangeSupported}",
        )
    }

    // endregion
}
