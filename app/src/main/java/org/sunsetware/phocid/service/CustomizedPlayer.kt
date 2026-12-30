package org.sunsetware.phocid.service

import android.content.Context
import android.util.Log
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioOffloadSupport
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.AudioTrackAudioOutputProvider
import androidx.media3.exoplayer.audio.DefaultAudioOffloadSupportProvider
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.source.MediaSource
import org.sunsetware.phocid.data.getUnshuffledIndex
import org.sunsetware.phocid.data.setUnshuffledIndex
import org.sunsetware.phocid.utils.Random

@UnstableApi
class CustomizedPlayer(val inner: ExoPlayer) : ForwardingPlayer(inner) {
    private val listeners = mutableSetOf<Player.Listener>()
    private var shuffle = false

    init {
        inner.addAudioOffloadListener(
            object : ExoPlayer.AudioOffloadListener {
                override fun onOffloadedPlayback(isOffloaded: Boolean) {
                    Log.i(
                        "Phocid",
                        "Audio offload ${if (isOffloaded) "engaged" else "not active"}",
                    )
                }
            },
        )
    }

    override fun addListener(listener: Player.Listener) {
        listeners.add(listener)
        super.addListener(listener)
    }

    override fun removeListener(listener: Player.Listener) {
        listeners.remove(listener)
        super.removeListener(listener)
    }

    override fun getShuffleModeEnabled(): Boolean {
        return shuffle
    }

    override fun setShuffleModeEnabled(shuffleModeEnabled: Boolean) {
        var raiseEvent = true
        if (shuffleModeEnabled && !shuffle) {
            enableShuffle()
        } else if (!shuffleModeEnabled && shuffle) {
            disableShuffle()
        } else {
            raiseEvent = false
        }

        shuffle = shuffleModeEnabled

        if (raiseEvent) {
            for (listener in listeners) {
                listener.onShuffleModeEnabledChanged(shuffleModeEnabled)
            }
        }
    }

    fun setShuffleModeEnabledWithoutReshuffle(shuffleModeEnabled: Boolean) {
        val raiseEvent = shuffleModeEnabled != shuffle
        shuffle = shuffleModeEnabled
        if (raiseEvent) {
            for (listener in listeners) {
                listener.onShuffleModeEnabledChanged(shuffleModeEnabled)
            }
        }
    }

    fun enableShuffle() {
        if (currentTimeline.isEmpty) return

        val currentIndex = currentMediaItemIndex
        val itemCount = mediaItemCount
        val shuffledPlayQueue =
            (0..<itemCount)
                .map { getMediaItemAt(it) }
                .mapIndexed { index, mediaItem -> index to mediaItem.setUnshuffledIndex(index) }
                .filter { it.first != currentIndex }
                .shuffled(Random)
                .map { it.second }
        replaceMediaItems(currentIndex + 1, itemCount, shuffledPlayQueue)
        removeMediaItems(0, currentIndex)
        replaceMediaItem(0, currentMediaItem!!.setUnshuffledIndex(currentIndex))
    }

    fun disableShuffle() {
        if (currentTimeline.isEmpty) return

        val currentIndex = currentMediaItemIndex
        val itemCount = mediaItemCount
        val unshuffledIndex = currentMediaItem!!.getUnshuffledIndex()
        if (unshuffledIndex == null) {
            Log.e("Phocid", "Current track has no unshuffled index when disabling shuffle")
            replaceMediaItems(
                0,
                itemCount,
                (0..<itemCount).map { getMediaItemAt(it).setUnshuffledIndex(null) },
            )
        } else {
            val unshuffledPlayQueue =
                (0..<itemCount)
                    .map { getMediaItemAt(it) }
                    .mapNotNull { mediaItem ->
                        mediaItem.getUnshuffledIndex()?.let { Pair(mediaItem, it) }
                    }
                    .sortedBy { it.second }
                    .map { it.first }
            replaceMediaItem(currentIndex, currentMediaItem!!.setUnshuffledIndex(null))
            replaceMediaItems(
                currentIndex + 1,
                itemCount,
                unshuffledPlayQueue.subList(unshuffledIndex + 1, unshuffledPlayQueue.size).map {
                    it.setUnshuffledIndex(null)
                },
            )
            replaceMediaItems(
                0,
                currentIndex,
                unshuffledPlayQueue.subList(0, unshuffledIndex).map { it.setUnshuffledIndex(null) },
            )
        }
    }
}

@UnstableApi
fun CustomizedPlayer(
    context: Context,
    maxSeekToPreviousPositionMs: Long,
    offloadFallback: AudioOffloadFallback,
    mediaSourceFactory: MediaSource.Factory,
): CustomizedPlayer {
    val renderersFactory =
        object : DefaultRenderersFactory(context) {
            override fun buildAudioSink(
                context: Context,
                enableFloatOutput: Boolean,
                enableAudioOutputPlaybackParameters: Boolean,
            ): AudioSink {
                val offloadSupportProvider = DefaultAudioOffloadSupportProvider(context)
                val audioOutputProvider =
                    AudioTrackAudioOutputProvider.Builder(context)
                        // Refuse offload synchronously after a HAL failure. Track selection
                        // parameters are applied asynchronously, so this stops the renderer
                        // retry loop on the very next audio sink configuration.
                        .setAudioOffloadSupportProvider(
                            object : DefaultAudioSink.AudioOffloadSupportProvider {
                                override fun getAudioOffloadSupport(
                                    format: Format,
                                    audioAttributes: AudioAttributes,
                                ): AudioOffloadSupport {
                                    return offloadFallback.getAudioOffloadSupport(
                                        format,
                                        audioAttributes,
                                        offloadSupportProvider,
                                    )
                                }
                            },
                        )
                        .build()
                return DefaultAudioSink.Builder(context)
                    .setEnableFloatOutput(enableFloatOutput)
                    .setEnableAudioOutputPlaybackParameters(enableAudioOutputPlaybackParameters)
                    .setAudioOutputProvider(audioOutputProvider)
                    .build()
            }
        }

    return ExoPlayer.Builder(context)
        .setRenderersFactory(renderersFactory)
        .setMediaSourceFactory(mediaSourceFactory)
        .setMaxSeekToPreviousPositionMs(maxSeekToPreviousPositionMs)
        .setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                .build(),
            true,
        )
        .setHandleAudioBecomingNoisy(true)
        .setWakeMode(C.WAKE_MODE_LOCAL)
        .build()
        .apply {
            // Buffer the next queue item in advance so track transitions don't stall. Bounded
            // so preloading can't hold a large part of the queue in memory.
            setPreloadConfiguration(ExoPlayer.PreloadConfiguration(15_000_000L))
        }
        .let { CustomizedPlayer(it) }
}
