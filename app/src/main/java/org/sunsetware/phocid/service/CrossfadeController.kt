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
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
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
 * still-muted session player to the shadow's position, swaps gains and releases the shadow. The
 * seek is the compromise of this design: for the few hundred milliseconds it takes, the shadow
 * covers playback, and at the swap the beginning of the incoming item may repeat by roughly the
 * seek latency. A role swap between two queue-owning players would remove that seam, but it would
 * move the whole MediaSession, audio focus and every listener between players.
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
    private val context: Context,
    private val player: ExoPlayer,
    private val audioAttributes: AudioAttributes,
) : AutoCloseable {
    private enum class State {
        IDLE,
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
    private var expectSeek = false
    private var closed = false

    private val beatScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    /** Cached tempo estimates by media URI; null marks a track that couldn't be estimated. */
    private val beatCache = HashMap<String, BeatInfo?>()
    private var beatJob: Job? = null
    private var beatMatchingEnabled = false

    val enabled: Boolean
        get() = durationMs > 0L

    fun setDurationMs(durationMs: Long) {
        this.durationMs = durationMs
        if (durationMs <= 0L) cancel()
    }

    fun setBeatMatchingEnabled(enabled: Boolean) {
        beatMatchingEnabled = enabled
        if (!enabled) shadow?.playbackParameters = player.playbackParameters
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
            }

            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                if (!playWhenReady) cancel()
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
                // The seek this controller issues during the handoff is expected; anything else
                // comes from the user.
                if (expectSeek) expectSeek = false else cancel()
            }

            override fun onTimelineChanged(timeline: Timeline, reason: Int) {
                cancel()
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
                    State.IDLE -> {
                        maybePrecomputeBeatInfo()
                        maybeArm()
                    }
                    State.FADING -> driveFade()
                    State.HANDOFF -> driveHandoff()
                }
                handler.postDelayed(this, if (state == State.IDLE) IDLE_TICK_MS else FADE_TICK_MS)
            }
        }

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
        if (remainingMs <= MIN_FADE_MS || remainingMs > effectiveFadeMs) return
        val nextIndex = nextItemIndex()
        if (nextIndex == C.INDEX_UNSET) return
        arm(player.getMediaItemAt(nextIndex), remainingMs)
    }

    /**
     * Repeat one plays the current item again, which [Player.getNextMediaItemIndex] may or may not
     * report depending on the media3 version; be explicit about it.
     */
    private fun nextItemIndex(): Int =
        if (player.repeatMode == Player.REPEAT_MODE_ONE) player.currentMediaItemIndex
        else player.nextMediaItemIndex

    private fun arm(nextItem: MediaItem, remainingMs: Long) {
        val beatMatch = if (beatMatchingEnabled) beatMatchFor(nextItem) else null
        val shadowPlayer =
            try {
                ExoPlayer.Builder(context)
                    // The session player already owns audio focus.
                    .setAudioAttributes(audioAttributes, false)
                    .setHandleAudioBecomingNoisy(false)
                    .build()
                    .apply {
                        val sessionId = player.audioSessionId
                        if (sessionId != C.AUDIO_SESSION_ID_UNSET) {
                            // Share the session so system audio effects (equalizer) apply to both.
                            runCatching { setAudioSessionId(sessionId) }
                                .onFailure {
                                    Log.w(
                                        TAG,
                                        "Can't share audio session with crossfade player",
                                        it,
                                    )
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
                        volume = 0f
                        addListener(shadowListener)
                        setMediaItem(nextItem)
                        if (beatMatch != null) seekTo(beatMatch.startPositionMs)
                        prepare()
                        play()
                    }
            } catch (ex: Exception) {
                Log.w(TAG, "Can't start crossfade player", ex)
                return
            }
        shadow = shadowPlayer
        armedItem = player.currentMediaItem
        fadeStartPositionMs = player.currentPosition
        fadeLengthMs = remainingMs.coerceAtLeast(1L)
        state = State.FADING
        Log.i(
            TAG,
            if (beatMatch != null) {
                "Crossfade armed: $remainingMs ms overlap, beat matched " +
                    "speed=${"%.3f".format(beatMatch.speed)} start=${beatMatch.startPositionMs} ms"
            } else {
                "Crossfade armed: $remainingMs ms overlap"
            },
        )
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
     * Warms the tempo cache for the current and next items so the estimate is ready when the fade
     * starts. Decoding runs off the main thread; failures leave the entry null and the transition
     * falls back to a plain crossfade.
     */
    private fun maybePrecomputeBeatInfo() {
        if (!beatMatchingEnabled || beatJob?.isActive == true) return
        val current = player.currentMediaItem ?: return
        val targets = buildList {
            add(current)
            val nextIndex = nextItemIndex()
            if (nextIndex != C.INDEX_UNSET) add(player.getMediaItemAt(nextIndex))
        }
        for (item in targets) {
            val key = mediaKey(item) ?: continue
            if (!beatCache.containsKey(key)) {
                requestBeatInfo(key)
                return
            }
        }
    }

    private fun requestBeatInfo(key: String) {
        beatJob = beatScope.launch {
            val info = runCatching {
                AudioSamplesDecoder(context).use { decoder ->
                    decoder
                        .decode(Uri.parse(key), listOf(AnalysisWindow(0L, BEAT_WINDOW_MS)))
                        ?.let { BeatDetector.estimate(it.samples, it.sampleRate) }
                }
            }
                .getOrNull()
            handler.post {
                if (closed) return@post
                if (beatCache.size >= BEAT_CACHE_SIZE) beatCache.clear()
                beatCache[key] = info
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
    }

    private fun beginHandoff() {
        val shadowPlayer = shadow
        if (shadowPlayer == null) {
            cancel()
            return
        }
        if (shadowPlayer.currentPosition <= 0L && !shadowPlayer.isPlaying) {
            // The incoming track never started (e.g. slow storage). The session player already
            // moved to it, so simply restore it.
            player.volume = 1f
            releaseShadow()
            state = State.IDLE
            Log.i(TAG, "Crossfade handoff skipped: incoming track never started")
            return
        }
        state = State.HANDOFF
        player.volume = 0f
        shadowPlayer.volume = 1f
        handoffStartedAtMs = SystemClock.elapsedRealtime()
        val duration = player.duration
        handoffTargetMs =
            if (duration == C.TIME_UNSET) {
                shadowPlayer.currentPosition
            } else {
                minOf(
                    shadowPlayer.currentPosition,
                    (duration - HANDOFF_MARGIN_MS).coerceAtLeast(0L),
                )
            }
        expectSeek = true
        player.seekTo(handoffTargetMs)
        Log.i(TAG, "Crossfade handoff: seeking session player to $handoffTargetMs ms")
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
            player.volume = 1f
            shadowPlayer.volume = 0f
            expectSeek = false
            releaseShadow()
            state = State.IDLE
            Log.i(TAG, "Crossfade handoff done (${if (resumed) "resumed" else "timed out"})")
        }
    }

    private fun cancel() {
        if (state == State.IDLE && shadow == null) return
        state = State.IDLE
        expectSeek = false
        player.volume = 1f
        releaseShadow()
        Log.i(TAG, "Crossfade cancelled")
    }

    private fun releaseShadow() {
        val shadowPlayer = shadow ?: return
        shadow = null
        shadowPlayer.removeListener(shadowListener)
        shadowPlayer.volume = 0f
        shadowPlayer.release()
    }

    override fun close() {
        if (closed) return
        closed = true
        handler.removeCallbacksAndMessages(null)
        player.removeListener(playerListener)
        beatScope.cancel()
        cancel()
    }

    init {
        player.addListener(playerListener)
        handler.post(tickRunnable)
    }

    private companion object {
        const val TAG = "Phocid"
        const val IDLE_TICK_MS = 200L
        const val FADE_TICK_MS = 50L
        const val MIN_FADE_MS = 1_000L
        const val HANDOFF_SETTLE_MS = 30L
        const val HANDOFF_MARGIN_MS = 1_000L
        const val HANDOFF_TIMEOUT_MS = 5_000L
        const val BEAT_WINDOW_MS = 10_000L
        const val BEAT_CACHE_SIZE = 32
    }
}
