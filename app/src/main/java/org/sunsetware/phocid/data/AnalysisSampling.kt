package org.sunsetware.phocid.data

import kotlin.time.Duration

/** A slice of a track, relative to its start, that is decoded and analyzed. */
data class AnalysisWindow(val startMs: Long, val durationMs: Long)

/**
 * How many moments are sampled from each track and how long each moment is. Stronger devices
 * analyze more audio because their extra CPU budget buys better coverage on long tracks, while
 * low-end devices keep a small, fixed amount of work per track.
 */
internal data class AnalysisSamplingPolicy(
    val momentCount: Int,
    val momentDurationMs: Long,
) {
    val totalDurationMs: Long
        get() = momentCount * momentDurationMs
}

internal fun computeAnalysisSamplingPolicy(
    profile: AnalysisDeviceProfile,
): AnalysisSamplingPolicy {
    val maxWorkers = computeAnalysisMaxWorkers(profile)
    return when {
        maxWorkers <= 1 -> AnalysisSamplingPolicy(momentCount = 4, momentDurationMs = 10_000L)
        maxWorkers == 2 -> AnalysisSamplingPolicy(momentCount = 4, momentDurationMs = 12_000L)
        maxWorkers == 3 -> AnalysisSamplingPolicy(momentCount = 4, momentDurationMs = 15_000L)
        else -> AnalysisSamplingPolicy(momentCount = 5, momentDurationMs = 15_000L)
    }
}

/**
 * Builds the audio windows for a track. Short tracks are analyzed in full. Longer tracks (which
 * can be hours long) are sampled at evenly spaced moments across their whole duration so the
 * opening silence or intro does not dominate the feature vector.
 */
internal fun planAnalysisWindows(
    trackDuration: Duration,
    policy: AnalysisSamplingPolicy,
): List<AnalysisWindow> {
    val totalMs = policy.totalDurationMs
    if (!trackDuration.isPositive() || trackDuration.inWholeMilliseconds <= 0L) {
        // Duration is unknown: fall back to analyzing the opening moments.
        return listOf(AnalysisWindow(0L, totalMs))
    }
    val durationMs = trackDuration.inWholeMilliseconds
    // Single-file containers (e.g. DJ sets) can be hours long; cap the arithmetic so an
    // absurdly huge duration cannot overflow.
    if (durationMs > MAX_TRACK_DURATION_MS) {
        return listOf(AnalysisWindow(0L, totalMs))
    }
    if (durationMs <= totalMs) {
        return listOf(AnalysisWindow(0L, durationMs))
    }
    val count = policy.momentCount
    val momentMs = policy.momentDurationMs
    return (0 until count).map { index ->
        // Center each window in an equal-sized bin of the track so intros and outros are not
        // over-weighted and no two windows can overlap.
        val binCenterMs = (durationMs * (2L * index + 1L)) / (2L * count)
        val startMs = (binCenterMs - momentMs / 2L).coerceIn(0L, durationMs - momentMs)
        AnalysisWindow(startMs, momentMs)
    }
}

private const val MAX_TRACK_DURATION_MS = 48L * 60L * 60L * 1000L
