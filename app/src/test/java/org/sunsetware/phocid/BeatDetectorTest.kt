package org.sunsetware.phocid

import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.random.Random
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.sunsetware.phocid.service.BeatDetector
import org.sunsetware.phocid.service.BeatInfo
import org.sunsetware.phocid.service.planBeatMatch

class BeatDetectorTest {
    private val sampleRate = 44_100

    /** Percussive click train: a short decaying tone burst every beat. */
    private fun clickTrain(bpm: Float, seconds: Int, offsetMs: Long = 0L): FloatArray {
        val samples = FloatArray(sampleRate * seconds)
        val periodMs = 60_000.0 / bpm
        var beatMs = offsetMs.toDouble()
        while (beatMs < seconds * 1000.0) {
            val start = (beatMs / 1000.0 * sampleRate).toInt()
            for (i in 0 until 900) {
                val index = start + i
                if (index >= samples.size) break
                samples[index] +=
                    (exp(-i / 160.0) * sin(i * 0.35)).toFloat().coerceIn(-1f, 1f) * 0.8f
            }
            beatMs += periodMs
        }
        return samples
    }

    private fun octaveDistance(detected: Float, expected: Float): Float {
        val octaves = ln(detected / expected) / ln(2f)
        return abs(octaves - octaves.roundToInt())
    }

    @Test
    fun detectsCommonTempos() {
        for (bpm in listOf(90f, 100f, 120f, 128f, 140f, 174f)) {
            val info = BeatDetector.estimate(clickTrain(bpm, 20), sampleRate)
            assertThat(info).describedAs("bpm $bpm").isNotNull
            assertThat(octaveDistance(info!!.bpm, bpm))
                .describedAs("bpm $bpm detected as ${info.bpm}")
                .isLessThan(0.06f)
        }
    }

    @Test
    fun detectsBeatPhase() {
        val info = BeatDetector.estimate(clickTrain(120f, 20, offsetMs = 250L), sampleRate)
        assertThat(info).isNotNull
        val periodMs = 60_000f / info!!.bpm
        var phaseError = (info.beatOffsetMs - 250f) % periodMs
        if (phaseError < 0) phaseError += periodMs
        val distance = minOf(phaseError, periodMs - phaseError)
        assertThat(distance)
            .describedAs("phase ${info.beatOffsetMs} at ${info.bpm} bpm")
            .isLessThan(30f)
    }

    @Test
    fun rejectsUnstructuredSignals() {
        val noise = FloatArray(sampleRate * 10) { Random.nextFloat() * 2f - 1f }
        assertThat(BeatDetector.estimate(noise, sampleRate)).isNull()

        val silence = FloatArray(sampleRate * 10)
        assertThat(BeatDetector.estimate(silence, sampleRate)).isNull()

        val tone = FloatArray(sampleRate * 10) { sin(it * 0.05).toFloat() * 0.5f }
        assertThat(BeatDetector.estimate(tone, sampleRate)).isNull()
    }

    @Test
    fun rejectsShortInput() {
        assertThat(BeatDetector.estimate(clickTrain(120f, 2), sampleRate)).isNull()
    }

    @Test
    fun plansTempoAndPhaseMatch() {
        val outgoing = BeatInfo(bpm = 120f, beatOffsetMs = 0f, confidence = 0.9f)
        val incoming = BeatInfo(bpm = 100f, beatOffsetMs = 100f, confidence = 0.8f)
        val plan = planBeatMatch(outgoing, incoming, outgoingPositionMs = 250f)
        assertThat(plan).isNotNull
        // The incoming track is 20% slower, so it plays 1.2x faster.
        assertThat(abs(plan!!.speed - 1.2f)).isLessThan(0.001f)
        // The outgoing track is 250 ms into a 500 ms beat. The incoming beat is 600 ms long,
        // and 250 ms of outgoing phase is 300 ms of incoming media time: 100 + 300 = 400 ms.
        assertThat(plan.startPositionMs).isEqualTo(400L)
    }

    @Test
    fun foldsOctavesBeforeMatching() {
        val outgoing = BeatInfo(120f, 0f, 0.9f)
        // 60 BPM is the same pulse at half tempo: folded to a 1.0x match.
        val plan = planBeatMatch(outgoing, BeatInfo(60f, 0f, 0.9f), 0f)
        assertThat(plan).isNotNull
        assertThat(abs(plan!!.speed - 1f)).isLessThan(0.001f)
    }

    @Test
    fun rejectsUnmatchableBeats() {
        val outgoing = BeatInfo(120f, 0f, 0.9f)
        // 120/80 = 1.5, folded to 0.75x - too much of a stretch.
        assertThat(planBeatMatch(outgoing, BeatInfo(80f, 0f, 0.9f), 0f)).isNull()
        // Low confidence on either side rejects the match.
        assertThat(planBeatMatch(outgoing, BeatInfo(120f, 0f, 0.2f), 0f)).isNull()
        assertThat(planBeatMatch(BeatInfo(120f, 0f, 0.1f), BeatInfo(120f, 0f, 0.9f), 0f)).isNull()
    }
}
