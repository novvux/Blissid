package org.sunsetware.phocid.service

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.Timeline
import androidx.media3.common.TrackSelectionParameters.AudioOffloadPreferences
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.MediaSource
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.sunsetware.phocid.URI_KEY
import org.sunsetware.phocid.data.AnalysisWindow
import org.sunsetware.phocid.data.AudioSamplesDecoder

/**
 * Overlapping crossfade between consecutive queue items.
 *
 * A single [ExoPlayer] renders one item at a time, so the tail of the outgoing track and the head
 * of the incoming one can never be audible together from one player instance. Shortly before the
 * current item ends, this controller arms a second, muted player ("shadow") with the next item and
 * runs equal-power gain ramps on both: the session player fades out, the shadow fades in. Both are
 * real AudioTracks mixed by the OS, so the transition is a true overlap rather than a fade through
 * silence.
 *
 * The session player stays the single owner of the queue, so shuffle, repeat, the notification and
 * the persisted state are untouched. It advances to the incoming item as usual, which is where the
 * handoff happens: the shadow is already a few seconds into that item, so the controller seeks the
 * still-muted session player to the shadow's position, swaps gains and stops the shadow. Both
 * players share a [androidx.media3.datasource.cache.SimpleCache] through [mediaSourceFactory], so
 * the handoff seek reads already-cached bytes instead of re-reading from storage, and the shadow
 * player is reused across transitions rather than built and released on every track change.
 *
 * Only automatic transitions are crossfaded. Manual skips and seeks cancel the fade and restore the
 * session player's volume immediately.
 *
 * When beat matching is enabled and both tracks have a confident tempo estimate, the incoming track
 * is time-stretched (Sonic, so pitch is preserved) to the outgoing track's tempo and started at a
 * beat-aligned position, so the two beat grids coincide during the blend. The session player keeps
 * its own tempo, so after the handoff the incoming track continues at its natural speed.
 */
@UnstableApi
class CrossfadeController(
    context: Context,
    private val player: ExoPlayer,
    private val audioAttributes: AudioAttributes,
    private val mediaSourceFactory: MediaSource.Factory,
) : AutoCloseable {
    private val appContext = context.applicationContext

    private enum class State {
        IDLE,
        ARMED,
        FADING,
        HANDOFF,
    }

    private val handler = Handler(Looper.getMainLooper())

    /** Length of the overlap in milliseconds; 0 disables crossfading. */
    @Volatile private var durationMs = 0L

    private var state = State.IDLE
    private var shadow: ExoPlayer? = null

    /** Item the fade was armed for, so a cancelled fade doesn't restart on the same item. */
    private var armedItem: MediaItem? = null
    private var fadeStartPositionMs = 0L
    private var fadeLengthMs = 1L
    private var handoffTargetMs = 0L
    private var handoffStartedAtMs = 0L
    // Predictive seek lead that compensates for the session player's seek latency at handoff.
    private var handoffSeekLeadMs = 100L
    private var expectSeek = false
    private var expectedSeekMs = 0L
    private var expectedSeekAtMs = 0L
    private var closed = false
    private var volumeRestoreFrom = 1f
    private var volumeRestoreStartMs = 0L

    private val beatScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val beatLock = Any()
    private var beatDecoder: AudioSamplesDecoder? = null

    /** Cached tempo estimates by media URI; null marks a track that couldn't be estimated. */
    private val beatCache =
        object : LinkedHashMap<String, BeatInfo?>(BEAT_CACHE_SIZE, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, BeatInfo?>?): Boolean =
                size > BEAT_CACHE_SIZE
        }
    private var beatJob: Job? = null
    private var beatMatchingEnabled = false

    val enabled: Boolean
        get() = durationMs > 0L

    fun setDurationMs(durationMs: Long) {
        val wasEnabled = enabled
        this.durationMs = durationMs
        if (durationMs <= 0L) {
            cancel()
            stopTicker()
        } else if (!wasEnabled && !closed) {
            startTicker()
        }
    }

    fun setBeatMatchingEnabled(enabled: Boolean) {
        beatMatchingEnabled = enabled
        if (enabled) maybePrecomputeBeatInfo()
        else shadow?.playbackParameters = player.playbackParameters
    }

    private val playerListener =
        object : Player.Listener {
            override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
                armedItem = null
                when {
                    state == State.IDLE -> Unit
                    reason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO ||
                        reason == Player.MEDIA_ITEM_TRANSITION_REASON_REPEAT -> beginHandoff()
                    else -> cancel()
                }
                maybePrecomputeBeatInfo()
            }

            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                if (!playWhenReady) cancel()
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                if (state == State.HANDOFF && playbackState == Player.STATE_READY) {
                    scheduleHandoffCheck()
                }
            }

            override fun onPositionDiscontinuity(
                oldPosition: Player.PositionInfo,
                newPosition: Player.PositionInfo,
                reason: Int,
            ) {
                if (
                    reason != Player.DISCONTINUITY_REASON_SEEK &&
                        reason != Player.DISCONTINUITY_REASON_SEEK_ADJUSTMENT
                )
                    return
                // Only the handoff seek issued by this controller is expected, within a bounded
                // position and time window; any other seek is from the user.
                if (
                    expectSeek &&
                        abs(newPosition.positionMs - expectedSeekMs) <= HANDOFF_SEEK_TOLERANCE_MS &&
                        SystemClock.elapsedRealtime() - expectedSeekAtMs <= HANDOFF_TIMEOUT_MS
                ) {
                    expectSeek = false
                    scheduleHandoffCheck()
                } else {
                    cancel()
                }
            }

            override fun onTimelineChanged(timeline: Timeline, reason: Int) {
                cancel()
                maybePrecomputeBeatInfo()
            }

            override fun onPlayerError(error: PlaybackException) {
                cancel()
            }
        }

    private val shadowListener =
        object : Player.Listener {
            override fun onPlayerError(error: PlaybackException) {
                cancel()
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                // The incoming item can be shorter than the fade; don't fade into silence.
                if (playbackState == Player.STATE_ENDED) cancel()
            }
        }

    private val tickRunnable =
        object : Runnable {
            override fun run() {
                if (closed) return
                when (state) {
                    State.IDLE -> maybeArm()
                    State.ARMED -> driveArmed()
                    State.FADING -> driveFade()
                    State.HANDOFF -> driveHandoff()
                }
                if (enabled || state != State.IDLE) {
                    handler.postDelayed(this, if (state == State.IDLE) IDLE_TICK_MS else FADE_TICK_MS)
                }
            }
        }

    private val volumeRestoreRunnable =
        object : Runnable {
            override fun run() {
                if (closed || state != State.IDLE) return
                val progress =
                    ((SystemClock.elapsedRealtime() - volumeRestoreStartMs).toFloat() /
                            VOLUME_RESTORE_MS)
                        .coerceIn(0f, 1f)
                player.volume = volumeRestoreFrom + (1f - volumeRestoreFrom) * progress
                if (progress < 1f) handler.postDelayed(this, FADE_TICK_MS)
            }
        }

    private fun startTicker() {
        handler.removeCallbacks(tickRunnable)
        handler.post(tickRunnable)
    }

    private fun stopTicker() {
        handler.removeCallbacks(tickRunnable)
    }

    /**
     * Arms the shadow player ahead of the fade so player construction and media preparation are
     * already done by the time the gain ramp starts. The shadow stays muted until [driveArmed]
     * sees both the fade window and a ready shadow.
     */
    private fun maybeArm() {
        val fadeMs = durationMs
        if (fadeMs <= 0L) return
        if (!player.isPlaying || player.playbackState != Player.STATE_READY) return
        val currentItem = player.currentMediaItem ?: return
        if (currentItem == armedItem) return
        val duration = player.duration
        if (duration == C.TIME_UNSET || duration <= 0L) return
        val remainingMs = duration - player.currentPosition
        // Never fade more than half of the outgoing item, so short tracks don't start fading
        // almost as soon as they begin.
        val effectiveFadeMs = minOf(fadeMs, duration / 2)
        if (remainingMs <= MIN_FADE_MS || remainingMs > effectiveFadeMs + ARM_LEAD_MS) return
        val nextIndex = nextItemIndex()
        if (nextIndex == C.INDEX_UNSET) return
        armedItem = currentItem
        arm(player.getMediaItemAt(nextIndex), effectiveFadeMs)
    }

    /**
     * Repeat one plays the current item again, which [Player.getNextMediaItemIndex] may or may not
     * report depending on the media3 version; be explicit about it.
     */
    private fun nextItemIndex(): Int =
        if (player.repeatMode == Player.REPEAT_MODE_ONE) player.currentMediaItemIndex
        else player.nextMediaItemIndex

    private fun getOrCreateShadow(): ExoPlayer {
        shadow?.let {
            return it
        }
        val shadowPlayer =
            ExoPlayer.Builder(appContext)
                .setMediaSourceFactory(mediaSourceFactory)
                // The session player already owns audio focus.
                .setAudioAttributes(audioAttributes, false)
                .setHandleAudioBecomingNoisy(false)
                .build()
                .apply {
                    setPreloadConfiguration(ExoPlayer.PreloadConfiguration(SHADOW_PRELOAD_BYTES))
                    val sessionId = player.audioSessionId
                    if (sessionId != C.AUDIO_SESSION_ID_UNSET) {
                        // Share the session so system audio effects (equalizer) apply to both.
                        runCatching { setAudioSessionId(sessionId) }
                            .onFailure {
                                Log.w(TAG, "Can't share audio session with crossfade player", it)
                            }
                    }
                    trackSelectionParameters =
                        trackSelectionParameters
                            .buildUpon()
                            .setAudioOffloadPreferences(
                                AudioOffloadPreferences.Builder()
                                    .setAudioOffloadMode(
                                        AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_DISABLED,
                                    )
                                    .build(),
                            )
                            .build()
                    volume = 0f
                    addListener(shadowListener)
                }
        shadow = shadowPlayer
        return shadowPlayer
    }

    private fun arm(nextItem: MediaItem, effectiveFadeMs: Long) {
        handler.removeCallbacks(volumeRestoreRunnable)
        val shadowPlayer =
            try {
                getOrCreateShadow()
            } catch (ex: Exception) {
                Log.w(TAG, "Can't create crossfade player", ex)
                return
            }
        val beatMatch = if (beatMatchingEnabled) beatMatchFor(nextItem) else null
        try {
            shadowPlayer.apply {
                // Stop and clear the previous item without releasing the player instance;
                // ExoPlayer.release() must run on the main thread and can cause a visible hitch.
                volume = 0f
                setPlayWhenReady(false)
                stop()
                clearMediaItems()
                // Keep the incoming track in step with speed and pitch changes, plus the
                // tempo correction when beat matching.
                playbackParameters =
                    if (beatMatch != null) {
                        PlaybackParameters(
                            player.playbackParameters.speed * beatMatch.speed,
                            player.playbackParameters.pitch,
                        )
                    } else {
                        player.playbackParameters
                    }
                setMediaItem(nextItem)
                if (beatMatch != null) seekTo(beatMatch.startPositionMs)
                // Prepare only; start playback when the fade actually begins so the incoming
                // track is not silently advanced during the pre-arm window.
                prepare()
            }
        } catch (ex: Exception) {
            Log.w(TAG, "Can't start crossfade player", ex)
            stopShadow()
            return
        }
        state = State.ARMED
        fadeLengthMs = effectiveFadeMs.coerceAtLeast(MIN_FADE_MS)
        fadeStartPositionMs = 0L
        Log.i(
            TAG,
            if (beatMatch != null) {
                "Crossfade armed: ${fadeLengthMs} ms overlap, beat matched " +
                    "speed=${"%.3f".format(beatMatch.speed)} start=${beatMatch.startPositionMs} ms"
            } else {
                "Crossfade armed: ${fadeLengthMs} ms overlap"
            },
        )
    }

    private fun driveArmed() {
        val shadowPlayer = shadow
        if (shadowPlayer == null || !player.isPlaying) {
            cancel()
            return
        }
        if (shadowPlayer.playbackState == Player.STATE_ENDED) {
            cancel()
            return
        }
        val duration = player.duration
        if (duration == C.TIME_UNSET) return
        val remainingMs = duration - player.currentPosition
        if (remainingMs > fadeLengthMs) return
        if (remainingMs <= MIN_FADE_MS) {
            // Ready too late to fade cleanly; leave the session player untouched.
            stopShadow()
            state = State.IDLE
            Log.i(TAG, "Crossfade skipped: shadow not ready in time")
            return
        }
        if (shadowPlayer.playbackState != Player.STATE_READY) return
        shadowPlayer.play()
        state = State.FADING
        fadeStartPositionMs = player.currentPosition
        fadeLengthMs = remainingMs.coerceAtLeast(1L)
    }

    private data class BeatMatch(val speed: Float, val startPositionMs: Long)

    /**
     * Decides whether and how the incoming item can be beat matched, using cached tempo estimates
     * of the outgoing and incoming tracks.
     */
    private fun beatMatchFor(nextItem: MediaItem): BeatMatch? {
        val currentKey = player.currentMediaItem?.let(::mediaKey) ?: return null
        val nextKey = mediaKey(nextItem) ?: return null
        val plan =
            planBeatMatch(
                beatCache[currentKey] ?: return null,
                beatCache[nextKey] ?: return null,
                player.currentPosition.toFloat(),
            ) ?: return null
        return BeatMatch(plan.speed, plan.startPositionMs)
    }

    /**
     * Warms the tempo cache for the current and upcoming items so the estimate is ready when the
     * fade starts. Decoding runs off the main thread on a single reused decoder; failures leave the
     * entry null and the transition falls back to a plain crossfade.
     */
    private fun maybePrecomputeBeatInfo() {
        if (!beatMatchingEnabled || beatJob?.isActive == true) return
        val targets = buildList {
            add(player.currentMediaItem ?: return)
            val nextIndex = nextItemIndex()
            if (nextIndex != C.INDEX_UNSET) {
                add(player.getMediaItemAt(nextIndex))
                val nextNextIndex =
                    player.currentTimeline.getNextWindowIndex(
                        nextIndex,
                        player.repeatMode,
                        player.shuffleModeEnabled,
                    )
                if (nextNextIndex != C.INDEX_UNSET) add(player.getMediaItemAt(nextNextIndex))
            }
        }
        val pending =
            targets.mapNotNull(::mediaKey).distinct().filterNot { beatCache.containsKey(it) }
        if (pending.isEmpty()) return
        beatJob =
            beatScope.launch {
                val job = coroutineContext[Job]
                for (key in pending) {
                    if (!isActive) break
                    val info =
                        runCatching {
                                if (!isActive) return@runCatching null
                                val decoder =
                                    synchronized(beatLock) {
                                        beatDecoder
                                            ?: AudioSamplesDecoder(appContext).also {
                                                beatDecoder = it
                                            }
                                    }
                                val samples =
                                    decoder.decode(
                                        Uri.parse(key),
                                        listOf(AnalysisWindow(0L, BEAT_WINDOW_MS)),
                                        isActive = { isActive },
                                    ) ?: return@runCatching null
                                withContext(Dispatchers.Default) {
                                    if (!isActive) return@withContext null
                                    BeatDetector.estimate(samples.samples, samples.sampleRate)
                                }
                            }
                            .getOrNull()
                    handler.post {
                        if (!closed) beatCache[key] = info
                    }
                }
                handler.post {
                    if (!closed && beatJob === job) {
                        beatJob = null
                        maybePrecomputeBeatInfo()
                    }
                }
            }
    }

    private fun mediaKey(item: MediaItem): String? =
        item.mediaMetadata.extras?.getString(URI_KEY) ?: item.localConfiguration?.uri?.toString()

    private fun driveFade() {
        val shadowPlayer = shadow
        if (shadowPlayer == null || !player.isPlaying) {
            cancel()
            return
        }
        val progress =
            ((player.currentPosition - fadeStartPositionMs).toFloat() / fadeLengthMs).coerceIn(
                0f,
                1f,
            )
        // Equal-power curves: sin² + cos² = 1 keeps the perceived loudness constant across the
        // blend.
        val angle = progress * PI / 2
        player.volume = cos(angle).toFloat()
        shadowPlayer.volume = sin(angle).toFloat()
        // The handoff starts from onMediaItemTransition; driving it here could seek the outgoing
        // item if the extrapolated position reaches duration just before the transition fires.
    }

    private fun beginHandoff() {
        val shadowPlayer = shadow
        if (shadowPlayer == null) {
            cancel()
            return
        }
        if (
            shadowPlayer.playbackState != Player.STATE_READY ||
                (shadowPlayer.currentPosition <= 0L && !shadowPlayer.isPlaying)
        ) {
            // The incoming item never became ready (e.g. slow storage). The session player already
            // moved to it, so simply restore it.
            player.volume = 1f
            stopShadow()
            state = State.IDLE
            Log.i(TAG, "Crossfade handoff skipped: incoming track not ready")
            return
        }
        state = State.HANDOFF
        player.volume = 0f
        shadowPlayer.volume = 1f
        handoffStartedAtMs = SystemClock.elapsedRealtime()
        val duration = player.duration
        val shadowPositionMs = shadowPlayer.currentPosition
        // Seek slightly ahead of the shadow so the session player reaches the same content during
        // the seek, instead of jumping back by the seek latency when the shadow stops.
        handoffTargetMs =
            if (duration == C.TIME_UNSET) {
                shadowPositionMs + handoffSeekLeadMs
            } else {
                minOf(
                    shadowPositionMs + handoffSeekLeadMs,
                    (duration - HANDOFF_MARGIN_MS).coerceAtLeast(0L),
                )
            }
        expectSeek = true
        expectedSeekMs = handoffTargetMs
        expectedSeekAtMs = handoffStartedAtMs
        player.seekTo(handoffTargetMs)
        Log.i(TAG, "Crossfade handoff: seeking session player to $handoffTargetMs ms")
    }

    private fun scheduleHandoffCheck() {
        handler.removeCallbacks(handoffCheckRunnable)
        handler.postDelayed(handoffCheckRunnable, HANDOFF_SETTLE_MS)
    }

    private val handoffCheckRunnable = Runnable {
        if (state == State.HANDOFF) driveHandoff()
    }

    private fun driveHandoff() {
        val shadowPlayer = shadow
        if (shadowPlayer == null) {
            cancel()
            return
        }
        val resumed =
            player.playbackState == Player.STATE_READY &&
                player.currentPosition >= handoffTargetMs + HANDOFF_SETTLE_MS
        val timedOut = SystemClock.elapsedRealtime() - handoffStartedAtMs > HANDOFF_TIMEOUT_MS
        if (resumed || timedOut) {
            completeHandoff(resumed)
        }
    }

    private fun completeHandoff(resumed: Boolean) {
        if (resumed) {
            val shadowPositionMs = shadow?.currentPosition ?: handoffTargetMs
            val offsetMs = shadowPositionMs - player.currentPosition
            handoffSeekLeadMs =
                (handoffSeekLeadMs + offsetMs).coerceIn(0L, HANDOFF_MAX_SEEK_LEAD_MS)
        }
        handler.removeCallbacks(handoffCheckRunnable)
        player.volume = 1f
        shadow?.volume = 0f
        stopShadow()
        expectSeek = false
        state = State.IDLE
        Log.i(
            TAG,
            "Crossfade handoff done (${if (resumed) "resumed" else "timed out"}, " +
                "lead=${handoffSeekLeadMs} ms)",
        )
    }

    private fun cancel() {
        if (state == State.IDLE) return
        val wasFading = state != State.IDLE
        state = State.IDLE
        armedItem = null
        expectSeek = false
        handler.removeCallbacks(handoffCheckRunnable)
        stopShadow()
        if (wasFading && player.volume < 1f) {
            handler.removeCallbacks(volumeRestoreRunnable)
            volumeRestoreFrom = player.volume
            volumeRestoreStartMs = SystemClock.elapsedRealtime()
            handler.post(volumeRestoreRunnable)
        } else {
            player.volume = 1f
        }
        Log.i(TAG, "Crossfade cancelled")
    }

    /** Stops the retained shadow player without releasing it, so the next fade can reuse it. */
    private fun stopShadow() {
        val shadowPlayer = shadow ?: return
        shadowPlayer.volume = 0f
        shadowPlayer.setPlayWhenReady(false)
        shadowPlayer.stop()
        shadowPlayer.clearMediaItems()
    }

    override fun close() {
        if (closed) return
        closed = true
        stopTicker()
        handler.removeCallbacks(volumeRestoreRunnable)
        player.volume = 1f
        player.removeListener(playerListener)
        val activeBeatJob = beatJob
        beatScope.cancel()
        cancel()
        shadow?.let {
            shadow = null
            it.removeListener(shadowListener)
            it.release()
        }
        val cleanupScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        cleanupScope.launch {
            runCatching { activeBeatJob?.join() }
            synchronized(beatLock) {
                runCatching { beatDecoder?.close() }
                beatDecoder = null
            }
            cleanupScope.cancel()
        }
    }

    init {
        player.addListener(playerListener)
        if (enabled) startTicker()
    }

    private companion object {
        const val TAG = "Phocid"
        const val IDLE_TICK_MS = 200L
        const val FADE_TICK_MS = 50L
        const val ARM_LEAD_MS = 2_000L
        const val MIN_FADE_MS = 1_000L
        const val HANDOFF_SETTLE_MS = 30L
        const val HANDOFF_MARGIN_MS = 1_000L
        const val HANDOFF_TIMEOUT_MS = 5_000L
        const val HANDOFF_SEEK_TOLERANCE_MS = 250L
        const val HANDOFF_MAX_SEEK_LEAD_MS = 600L
        const val VOLUME_RESTORE_MS = 150L
        const val BEAT_WINDOW_MS = 10_000L
        const val BEAT_CACHE_SIZE = 32
        const val SHADOW_PRELOAD_BYTES = 15_000_000L
    }
}
