package org.sunsetware.phocid

import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.sunsetware.phocid.data.AnalysisDeviceProfile
import org.sunsetware.phocid.data.AnalysisSamplingPolicy
import org.sunsetware.phocid.data.AnalysisWindow
import org.sunsetware.phocid.data.computeAnalysisMaxWorkers
import org.sunsetware.phocid.data.computeAnalysisSamplingPolicy
import org.sunsetware.phocid.data.planAnalysisWindows

class AnalysisSamplingTest {
    private fun profile(cores: Int, equivalentCores: Double, ramGb: Int) =
        AnalysisDeviceProfile(
            cpuCores = cores,
            equivalentCores = equivalentCores,
            peakFreqKHz = 2_000_000L,
            totalMemBytes = ramGb.toLong() * 1024L * 1024L * 1024L,
            isLowRamDevice = false,
        )

    @Test
    fun policy_scalesWithDeviceCapability() {
        val low = computeAnalysisSamplingPolicy(profile(8, 1.2, 2))
        val mid = computeAnalysisSamplingPolicy(profile(8, 3.0, 4))
        val high = computeAnalysisSamplingPolicy(profile(8, 6.0, 12))

        assertThat(computeAnalysisMaxWorkers(profile(8, 1.2, 2))).isEqualTo(1)
        assertThat(low).isEqualTo(AnalysisSamplingPolicy(momentCount = 4, momentDurationMs = 10_000))
        assertThat(mid.totalDurationMs).isGreaterThan(low.totalDurationMs)
        assertThat(high.totalDurationMs).isGreaterThan(mid.totalDurationMs)
        assertThat(low.totalDurationMs).isEqualTo(40_000L)
    }

    @Test
    fun shortTrack_isAnalyzedInFull() {
        val policy = AnalysisSamplingPolicy(momentCount = 4, momentDurationMs = 10_000)
        val windows = planAnalysisWindows(25.seconds, policy)
        assertThat(windows).containsExactly(
            AnalysisWindow(0L, 25_000L)
        )
    }

    @Test
    fun unknownDuration_fallsBackToOpeningMoments() {
        val policy = AnalysisSamplingPolicy(momentCount = 4, momentDurationMs = 10_000)
        val windows = planAnalysisWindows(Duration.ZERO, policy)
        assertThat(windows).containsExactly(
            AnalysisWindow(0L, 40_000L)
        )
    }

    @Test
    fun longTrack_samplesDistributedNonOverlappingMoments() {
        val policy = AnalysisSamplingPolicy(momentCount = 4, momentDurationMs = 10_000)
        val duration = 60.minutes
        val windows = planAnalysisWindows(duration, policy)
        assertThat(windows).hasSize(4)
        assertThat(windows.map { it.durationMs }.distinct()).containsExactly(10_000L)
        assertThat(windows.first().startMs).isGreaterThanOrEqualTo(0L)
        assertThat(windows.last().startMs + windows.last().durationMs)
            .isLessThanOrEqualTo(duration.inWholeMilliseconds)
        for (i in 1 until windows.size) {
            assertThat(windows[i].startMs)
                .isGreaterThanOrEqualTo(windows[i - 1].startMs + windows[i - 1].durationMs)
        }
        // Windows span the track instead of clustering at the beginning.
        assertThat(windows.first().startMs).isLessThan(10.minutes.inWholeMilliseconds)
        assertThat(windows.last().startMs).isGreaterThan(40.minutes.inWholeMilliseconds)
    }

    @Test
    fun multiHourTrack_stillUsesBoundedWork() {
        val policy = AnalysisSamplingPolicy(momentCount = 5, momentDurationMs = 15_000)
        val duration = 600.minutes
        val windows = planAnalysisWindows(duration, policy)
        assertThat(windows).hasSize(5)
        assertThat(windows.sumOf { it.durationMs }).isEqualTo(policy.totalDurationMs)
        // Five evenly spaced moments on a 10-hour file: centered around 60m, 180m, ..., 540m.
        assertThat(windows.first().startMs).isLessThan(90.minutes.inWholeMilliseconds)
        assertThat(windows.last().startMs).isGreaterThan(500.minutes.inWholeMilliseconds)
    }
}
