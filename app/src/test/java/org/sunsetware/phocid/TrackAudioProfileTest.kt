package org.sunsetware.phocid

import org.assertj.core.api.Assertions.assertThat
import org.assertj.core.data.Offset
import org.junit.Test
import org.sunsetware.phocid.data.TrackAudioProfile
import org.sunsetware.phocid.data.TrackBeatProvider

class TrackAudioProfileTest {
    @Test
    fun intensityAt_InterpolatesAndClamps() {
        val profile = TrackAudioProfile(120f, 0f, 1000L, floatArrayOf(0.2f, 0.6f, 0.8f))

        assertThat(profile.intensityAt(-500L)).isEqualTo(0.2f)
        assertThat(profile.intensityAt(500L)).isEqualTo(0.4f, Offset.offset(1e-6f))
        assertThat(profile.intensityAt(1500L)).isEqualTo(0.7f, Offset.offset(1e-6f))
        assertThat(profile.intensityAt(10_000L)).isEqualTo(0.8f)
    }

    @Test
    fun intensityAt_EmptyProfileIsSilent() {
        val profile = TrackAudioProfile(120f, 0f, 1000L, FloatArray(0))
        assertThat(profile.intensityAt(1234L)).isEqualTo(0f)
    }

    @Test
    fun buildIntensity_EmphasizesDynamicRangeAndOverallLevel() {
        val quietTrack = FloatArray(100) { 0.03f }.also { it[50] = 0.07f }
        val loudTrack = FloatArray(100) { 0.14f }.also { it[50] = 0.28f }
        val quiet = TrackBeatProvider.buildIntensity(quietTrack)
        val loud = TrackBeatProvider.buildIntensity(loudTrack)

        assertThat(quiet[0]).isCloseTo(0f, Offset.offset(0.001f))
        assertThat(loud[0]).isCloseTo(0f, Offset.offset(0.001f))
        assertThat(quiet[50]).isGreaterThan(0.15f)
        assertThat(loud[50]).isGreaterThan(quiet[50])
    }
}
