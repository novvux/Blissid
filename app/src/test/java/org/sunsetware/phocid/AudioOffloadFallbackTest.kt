package org.sunsetware.phocid

import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.exoplayer.audio.AudioOffloadSupport
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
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
    fun offloadSupportIsCachedPerFormat() {
        val fallback = AudioOffloadFallback()
        var queries = 0
        val delegate =
            object : DefaultAudioSink.AudioOffloadSupportProvider {
                override fun getAudioOffloadSupport(
                    format: Format,
                    audioAttributes: AudioAttributes,
                ): AudioOffloadSupport {
                    queries++
                    return AudioOffloadSupport.Builder().setIsFormatSupported(true).build()
                }
            }
        val format =
            Format.Builder()
                .setSampleMimeType(MimeTypes.AUDIO_OPUS)
                .setSampleRate(48_000)
                .setChannelCount(2)
                .build()
        val attributes =
            AudioAttributes.Builder()
                .setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                .build()

        assertThat(fallback.getAudioOffloadSupport(format, attributes, delegate).isFormatSupported)
            .isTrue()
        assertThat(fallback.getAudioOffloadSupport(format, attributes, delegate).isFormatSupported)
            .isTrue()
        assertThat(queries).isEqualTo(1)

        fallback.onFailure()
        assertThat(fallback.getAudioOffloadSupport(format, attributes, delegate).isFormatSupported)
            .isFalse()
        assertThat(queries).isEqualTo(1)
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
