package org.sunsetware.phocid

import androidx.media3.common.Format
import androidx.media3.exoplayer.audio.AudioSink
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.sunsetware.phocid.service.AudioOffloadErrors
import org.sunsetware.phocid.service.AudioOffloadFallback

class AudioOffloadFallbackTest {
    @Test
    fun offloadErrorCodesAreDetected() {
        assertThat(AudioOffloadErrors.isOffloadErrorCode(5003)).isTrue()
        assertThat(AudioOffloadErrors.isOffloadErrorCode(5004)).isTrue()
        assertThat(AudioOffloadErrors.isOffloadErrorCode(5001)).isFalse()
        assertThat(AudioOffloadErrors.isOffloadErrorCode(5002)).isFalse()
    }

    @Test
    fun writeFailureOnlyDisablesOffloadWhenOffloadedPlaybackWasActive() {
        val error = AudioSink.WriteException(0, Format.Builder().build(), true)
        assertThat(AudioOffloadErrors.isOffloadAudioSinkError(error, true)).isTrue()
        assertThat(AudioOffloadErrors.isOffloadAudioSinkError(error, false)).isFalse()
    }

    @Test
    fun initializationFailureAlwaysDisablesOffload() {
        val error =
            AudioSink.InitializationException(
                "AudioTrack init failed",
                0,
                Format.Builder().build(),
                true,
                null,
            )
        assertThat(AudioOffloadErrors.isOffloadAudioSinkError(error, false)).isTrue()
    }

    @Test
    fun unrelatedSinkErrorIsIgnored() {
        assertThat(AudioOffloadErrors.isOffloadAudioSinkError(RuntimeException("boom"), true))
            .isFalse()
    }

    @Test
    fun firstFailureDisablesOffloadForTheProcess() {
        val fallback = AudioOffloadFallback()
        assertThat(fallback.isDisabled).isFalse()

        assertThat(fallback.onFailure()).isTrue()
        assertThat(fallback.isDisabled).isTrue()
        assertThat(fallback.failureCount).isEqualTo(1)

        assertThat(fallback.onFailure()).isFalse()
        assertThat(fallback.failureCount).isEqualTo(1)
    }
}
