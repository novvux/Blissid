package org.sunsetware.phocid.service

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/** Tempo and beat grid of a track, estimated from decoded PCM. */
data class BeatInfo(
    val bpm: Float,
    /** Time from the start of the analyzed samples to a beat, in milliseconds. */
    val beatOffsetMs: Float,
    /** Strength of the tempo peak in the onset autocorrelation, 0..1. */
    val confidence: Float,
)

/** Tempo ratio and start position for a beat-matched transition. */
data class BeatMatchPlan(val speed: Float, val startPositionMs: Long)

/**
 * Plans a beat-matched start for the incoming track.
 *
 * The incoming track is played at [BeatMatchPlan.speed] so that its beat period matches the
 * outgoing one, and started where its beat grid is in phase with the outgoing grid at
 * [outgoingPositionMs] (media time of the outgoing track). The speed ratio is folded by octaves
 * first, because tempo estimators commonly report half or double tempo, and rejected entirely if it
 * would need more than a modest time stretch.
 */
internal fun planBeatMatch(
    outgoing: BeatInfo,
    incoming: BeatInfo,
    outgoingPositionMs: Float,
    minConfidence: Float = 0.5f,
    minSpeed: Float = 0.8f,
    maxSpeed: Float = 1.25f,
): BeatMatchPlan? {
    if (outgoing.confidence < minConfidence || incoming.confidence < minConfidence) return null
    var speed = outgoing.bpm / incoming.bpm
    while (speed > 1.4f) speed /= 2f
    while (speed < 0.7f) speed *= 2f
    if (speed < minSpeed || speed > maxSpeed) return null
    val outgoingPeriodMs = 60_000f / outgoing.bpm
    val incomingPeriodMs = 60_000f / incoming.bpm
    val phaseMs = positiveModulo(outgoingPositionMs - outgoing.beatOffsetMs, outgoingPeriodMs)
    // The incoming track is consumed `speed` times faster, so its beat phase in wall time is
    // `(position - offset) / speed`; start it where that equals the outgoing phase.
    val startMs = positiveModulo(incoming.beatOffsetMs + phaseMs * speed, incomingPeriodMs)
    return BeatMatchPlan(speed, startMs.toLong())
}

private fun positiveModulo(value: Float, modulus: Float): Float {
    val remainder = value % modulus
    return if (remainder < 0f) remainder + modulus else remainder
}

/**
 * Lightweight tempo estimator used to beat-match crossfades.
 *
 * The onset envelope (positive spectral flux per ~12 ms hop) is autocorrelated in the 60-200 BPM
 * lag range, with a mild bias towards dance-music tempos to reduce octave errors. The beat phase is
 * the pulse-train offset that best explains the onsets at the winning period.
 *
 * This is deliberately small: it has to run in a few hundred milliseconds on a phone while music
 * plays, and a wrong estimate must be rejected rather than sound terrible. [BeatInfo.confidence] is
 * what callers gate on; tracks where it is low simply crossfade without beat matching.
 *
 * Only the opening seconds of a track are analyzed, and the beat grid is assumed to be constant for
 * the whole track - true for most produced music, but not for rubato or changing-tempo recordings,
 * which is another reason callers only beat match when the confidence is high.
 */
object BeatDetector {
    private const val ANALYSIS_RATE = 11025
    private const val FRAME_SIZE = 512
    private const val FFT_SIZE = 512
    private const val HOP_SIZE = 128
    private const val MIN_BPM = 60f
    private const val MAX_BPM = 200f
    private const val PREFERRED_BPM = 120f
    private const val MIN_SAMPLES_SECONDS = 4

    /**
     * Estimates the tempo of mono [samples]. Returns null when the signal is too short or has no
     * usable periodicity.
     */
    fun estimate(
        samples: FloatArray,
        sampleRate: Int,
        minConfidence: Float = MIN_CONFIDENCE,
        minOnsetStrength: Float = MIN_ONSET_STRENGTH,
    ): BeatInfo? {
        if (sampleRate <= 0 || samples.size < sampleRate * MIN_SAMPLES_SECONDS) return null
        val envelope = onsetEnvelope(resample(samples, sampleRate), minOnsetStrength)
        val envelopeRate = ANALYSIS_RATE.toFloat() / HOP_SIZE
        val minLag = (60f * envelopeRate / MAX_BPM).roundToInt().coerceAtLeast(2)
        val maxLag = (60f * envelopeRate / MIN_BPM).roundToInt()
        if (envelope.size < maxLag * 4) return null

        val acf = FloatArray(maxLag + 2)
        for (lag in 1..maxLag) acf[lag] = autocorrelation(envelope, lag)
        val acf0 = autocorrelation(envelope, 0)
        if (acf0 <= 1e-6f) return null

        var bestLag = minLag
        var bestScore = -1f
        for (lag in minLag..maxLag) {
            val score = acf[lag] * tempoWeight(60f * envelopeRate / lag)
            if (score > bestScore) {
                bestScore = score
                bestLag = lag
            }
        }
        val confidence = (acf[bestLag] / acf0).coerceIn(0f, 1f)
        if (confidence < minConfidence) return null

        // Parabolic interpolation around the peak for sub-lag BPM resolution.
        val y0 = acf[(bestLag - 1).coerceAtLeast(1)]
        val y1 = acf[bestLag]
        val y2 = acf[(bestLag + 1).coerceAtMost(maxLag)]
        val denominator = y0 - 2 * y1 + y2
        val shift =
            if (denominator < -1e-6f) (0.5f * (y0 - y2) / denominator).coerceIn(-0.5f, 0.5f) else 0f
        val refinedLag = bestLag + shift
        val bpm = 60f * envelopeRate / refinedLag

        // The beat phase is the pulse offset that collects the most onset energy.
        var bestPhase = 0
        var bestPhaseScore = -1f
        for (phase in 0 until bestLag) {
            var sum = 0f
            var index = phase.toFloat()
            while (index < envelope.size) {
                sum += envelope[index.roundToInt().coerceAtMost(envelope.size - 1)]
                index += refinedLag
            }
            if (sum > bestPhaseScore) {
                bestPhaseScore = sum
                bestPhase = phase
            }
        }
        // The flux of a transient peaks when it is centered in the analysis window, which leads
        // the actual beat by half the window length minus one hop.
        val windowLeadFrames = (FRAME_SIZE / HOP_SIZE - 1) / 2f
        val beatOffsetMs = (bestPhase + windowLeadFrames) * HOP_SIZE * 1000f / ANALYSIS_RATE
        return BeatInfo(bpm, beatOffsetMs, confidence)
    }

    /** Averages input blocks down to [ANALYSIS_RATE]; a crude but sufficient anti-alias filter. */
    private fun resample(samples: FloatArray, sampleRate: Int): FloatArray {
        if (sampleRate <= ANALYSIS_RATE) return samples
        val ratio = sampleRate.toDouble() / ANALYSIS_RATE
        val output = FloatArray((samples.size / ratio).toInt())
        for (i in output.indices) {
            val start = (i * ratio).toInt()
            val end = ((i + 1) * ratio).toInt().coerceIn(start + 1, samples.size)
            var sum = 0f
            for (j in start until end) sum += samples[j]
            output[i] = sum / (end - start)
        }
        return output
    }

    private fun onsetEnvelope(samples: FloatArray, minOnsetStrength: Float): FloatArray {
        val frameCount = (samples.size - FRAME_SIZE) / HOP_SIZE + 1
        if (frameCount < 2) return FloatArray(0)
        val hann = FloatArray(FRAME_SIZE) { 0.5f - 0.5f * cos(2 * PI * it / FRAME_SIZE).toFloat() }
        val real = FloatArray(FFT_SIZE)
        val imaginary = FloatArray(FFT_SIZE)
        val bins = FFT_SIZE / 2
        val runningMean = FloatArray(bins)
        var runningMeanInitialized = false
        val onset = FloatArray(frameCount)
        var fluxTotal = 0.0
        var magnitudeTotal = 0.0
        for (frame in 0 until frameCount) {
            real.fill(0f)
            imaginary.fill(0f)
            val start = frame * HOP_SIZE
            for (i in 0 until FRAME_SIZE) real[i] = samples[start + i] * hann[i]
            fft(real, imaginary)
            var flux = 0f
            for (bin in 0 until bins) {
                val value = ln(1f + sqrt(real[bin] * real[bin] + imaginary[bin] * imaginary[bin]))
                // Adaptive whitening: a steady spectrum (sustained tones, pads) falls to the
                // running mean and stops producing onsets, while transients stand out.
                if (!runningMeanInitialized) runningMean[bin] = value
                flux += max(0f, value - runningMean[bin])
                runningMean[bin] += (value - runningMean[bin]) * WHITENING_RATE
                magnitudeTotal += value
            }
            runningMeanInitialized = true
            onset[frame] = flux
            fluxTotal += flux
        }
        // Transient energy relative to overall spectral energy. Sustained material has almost
        // none, which is what keeps a smooth pad from looking like a beat.
        if (fluxTotal / magnitudeTotal < minOnsetStrength) return FloatArray(0)
        // Remove the DC part and normalize so the confidence is comparable across tracks.
        var mean = 0.0
        for (value in onset) mean += value
        mean /= onset.size
        var norm = 0.0
        for (i in onset.indices) {
            onset[i] = (onset[i] - mean.toFloat()).coerceAtLeast(0f)
            norm += onset[i].toDouble() * onset[i]
        }
        norm = sqrt(norm)
        if (norm > 0.0) for (i in onset.indices) onset[i] = (onset[i] / norm).toFloat()
        return onset
    }

    /** In-place iterative radix-2 FFT. */
    private fun fft(real: FloatArray, imaginary: FloatArray) {
        val size = real.size
        var reversed = 0
        for (i in 1 until size) {
            var bit = size shr 1
            while (reversed and bit != 0) {
                reversed = reversed xor bit
                bit = bit shr 1
            }
            reversed = reversed or bit
            if (i < reversed) {
                var temp = real[i]
                real[i] = real[reversed]
                real[reversed] = temp
                temp = imaginary[i]
                imaginary[i] = imaginary[reversed]
                imaginary[reversed] = temp
            }
        }
        var length = 2
        while (length <= size) {
            val angle = -2.0 * PI / length
            val stepReal = cos(angle).toFloat()
            val stepImaginary = sin(angle).toFloat()
            var start = 0
            while (start < size) {
                var twiddleReal = 1f
                var twiddleImaginary = 0f
                val half = length / 2
                for (k in 0 until half) {
                    val evenReal = real[start + k]
                    val evenImaginary = imaginary[start + k]
                    val oddReal =
                        real[start + k + half] * twiddleReal -
                            imaginary[start + k + half] * twiddleImaginary
                    val oddImaginary =
                        real[start + k + half] * twiddleImaginary +
                            imaginary[start + k + half] * twiddleReal
                    real[start + k] = evenReal + oddReal
                    imaginary[start + k] = evenImaginary + oddImaginary
                    real[start + k + half] = evenReal - oddReal
                    imaginary[start + k + half] = evenImaginary - oddImaginary
                    val nextReal = twiddleReal * stepReal - twiddleImaginary * stepImaginary
                    twiddleImaginary = twiddleReal * stepImaginary + twiddleImaginary * stepReal
                    twiddleReal = nextReal
                }
                start += length
            }
            length = length shl 1
        }
    }

    private fun autocorrelation(envelope: FloatArray, lag: Int): Float {
        var sum = 0.0
        for (i in lag until envelope.size) sum += envelope[i].toDouble() * envelope[i - lag]
        return (sum / (envelope.size - lag)).toFloat()
    }

    /** Soft preference for 90-160 BPM, so a 2-beat or half-beat lag rarely wins by accident. */
    private fun tempoWeight(bpm: Float): Float {
        val octaves = ln(bpm / PREFERRED_BPM) / LN2
        return kotlin.math.exp(-0.5f * octaves * octaves / (0.9f * 0.9f)).coerceAtLeast(0.35f)
    }

    private const val MIN_CONFIDENCE = 0.45f
    private const val MIN_ONSET_STRENGTH = 0.3f
    private const val WHITENING_RATE = 0.02f
    private val LN2 = ln(2f)
}
