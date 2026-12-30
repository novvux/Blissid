package org.sunsetware.phocid.service

import androidx.media3.common.AudioAttributes
import androidx.media3.common.Format
import androidx.media3.common.PlaybackException
import androidx.media3.exoplayer.audio.AudioOffloadSupport
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * Session-wide offload kill switch shared by the audio sink of [CustomizedPlayer] and the playback
 * service.
 *
 * Some device HALs advertise compressed offload support for a format (notoriously Opus) and then
 * fail on the first AudioTrack write. Media3 treats those errors as recoverable and retries
 * forever. Disabling offload through track selection parameters alone is asynchronous, so the audio
 * sink also consults [isDisabled] synchronously when it reconfigures after a failure.
 */
class AudioOffloadFallback {
    private val disabled = AtomicBoolean(false)
    private val failures = AtomicInteger(0)
    private val supportCache = ConcurrentHashMap<SupportKey, AudioOffloadSupport>()

    val isDisabled: Boolean
        get() = disabled.get()

    val failureCount: Int
        get() = failures.get()

    /**
     * Queries offload support at most once per format. Probing the audio HAL is not free, and the
     * same format is queried again every time a track is prepared.
     */
    fun getAudioOffloadSupport(
        format: Format,
        audioAttributes: AudioAttributes,
        delegate: DefaultAudioSink.AudioOffloadSupportProvider,
    ): AudioOffloadSupport {
        if (isDisabled) return AudioOffloadSupport.DEFAULT_UNSUPPORTED
        val key =
            SupportKey(
                format.sampleMimeType,
                format.sampleRate,
                format.channelCount,
                format.pcmEncoding,
                audioAttributes,
            )
        return supportCache.getOrPut(key) { delegate.getAudioOffloadSupport(format, audioAttributes) }
    }

    /** Marks offload as failed. Returns true if this was the first failure. */
    fun onFailure(): Boolean {
        if (!disabled.compareAndSet(false, true)) return false
        failures.incrementAndGet()
        return true
    }

    private data class SupportKey(
        val sampleMimeType: String?,
        val sampleRate: Int,
        val channelCount: Int,
        val pcmEncoding: Int,
        val audioAttributes: AudioAttributes,
    )

    companion object {
        /**
         * Shared by all playback service instances. Offload stays disabled for the rest of the
         * process even if the service is recreated, so a broken HAL can't restart the retry loop.
         */
        val processWide = AudioOffloadFallback()
    }
}

object AudioOffloadErrors {
    fun isOffloadErrorCode(errorCode: Int): Boolean =
        errorCode == PlaybackException.ERROR_CODE_AUDIO_TRACK_OFFLOAD_WRITE_FAILED ||
            errorCode == PlaybackException.ERROR_CODE_AUDIO_TRACK_OFFLOAD_INIT_FAILED

    /**
     * Whether an [AudioSink] error should disable offload.
     *
     * Initialization failures can happen before the sink ever reports offloaded playback, so they
     * are always suspicious when offload was requested. Write failures only matter while an
     * offloaded output is actually active.
     */
    fun isOffloadAudioSinkError(error: Throwable, offloadedPlaybackActive: Boolean): Boolean =
        when (error) {
            is AudioSink.InitializationException -> true
            is AudioSink.WriteException -> offloadedPlaybackActive
            else -> false
        }
}
