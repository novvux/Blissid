package org.sunsetware.phocid.service

import androidx.media3.common.PlaybackException
import androidx.media3.exoplayer.audio.AudioSink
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
    private val failures = AtomicInteger(0)

    @Volatile
    var isDisabled: Boolean = false
        private set

    val failureCount: Int
        get() = failures.get()

    /** Marks offload as failed. Returns true if this was the first failure. */
    fun onFailure(): Boolean {
        if (isDisabled) return false
        isDisabled = true
        failures.incrementAndGet()
        return true
    }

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
