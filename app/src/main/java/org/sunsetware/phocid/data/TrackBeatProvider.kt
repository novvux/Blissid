package org.sunsetware.phocid.data

import android.content.Context
import android.util.Log
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sqrt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.sunsetware.phocid.service.BeatDetector

/**
 * Average loudness envelope and beat tempo for the fullscreen artwork pulse. Tempo comes from
 * [BeatDetector] when confident and falls back to 120 BPM otherwise, so every track pulses.
 */
data class TrackAudioProfile(
    val bpm: Float,
    val beatOffsetMs: Float,
    val bucketMillis: Long,
    val intensity: FloatArray,
) {
    fun intensityAt(positionMs: Long): Float {
        if (intensity.isEmpty()) return 0f
        val bucketPos = positionMs.toFloat() / bucketMillis
        val index = bucketPos.toInt().coerceIn(0, intensity.lastIndex)
        val next = min(index + 1, intensity.lastIndex)
        val fraction = (bucketPos - index).coerceIn(0f, 1f)
        return intensity[index] * (1f - fraction) + intensity[next] * fraction
    }
}

/**
 * Audio profiles for UI effects, cached by track ID. Only a few short windows are decoded, off the
 * main thread and through one [AudioSamplesDecoder] instance, following its documented
 * platform-decoder constraints.
 */
object TrackBeatProvider {
    private const val BUCKET_MILLIS = 250L
    private const val WINDOW_COUNT = 4
    private const val WINDOW_MILLIS = 6_000L
    private const val FALLBACK_BPM = 120f
    private const val MIN_TEMPO_RMS = 0.02f
    private const val MAX_CACHE_SIZE = 24

    private val cache =
        object : LinkedHashMap<Long, TrackAudioProfile>(MAX_CACHE_SIZE, 0.75f, true) {
            override fun removeEldestEntry(
                eldest: MutableMap.MutableEntry<Long, TrackAudioProfile>?
            ): Boolean = size > MAX_CACHE_SIZE
        }
    private val mutex = Mutex()
    private var audioDecoder: AudioSamplesDecoder? = null

    suspend fun estimate(context: Context, track: Track): TrackAudioProfile {
        if (track === InvalidTrack) return EMPTY_PROFILE
        synchronized(cache) {
            cache[track.id]?.let {
                return it
            }
        }
        return mutex.withLock {
            synchronized(cache) {
                cache[track.id]?.let {
                    return it
                }
            }
            val profile =
                withContext(Dispatchers.IO) {
                    val durationMs = track.duration.inWholeMilliseconds.coerceAtLeast(BUCKET_MILLIS)
                    val bucketCount = (durationMs / BUCKET_MILLIS + 1).toInt()
                    val rms = FloatArray(bucketCount) { -1f }
                    val windows =
                        List(WINDOW_COUNT) { index ->
                            val startMs =
                                (durationMs * index / WINDOW_COUNT)
                                    .coerceAtMost(durationMs - WINDOW_MILLIS)
                                    .coerceAtLeast(0L)
                            AnalysisWindow(startMs, WINDOW_MILLIS)
                        }
                    val decoder =
                        audioDecoder
                            ?: AudioSamplesDecoder(context.applicationContext).also {
                                audioDecoder = it
                            }
                    val samples = runCatching { decoder.decode(track.uri, windows) }
                        .onFailure {
                            Log.w("Phocid", "Can't decode audio for ${track.displayTitle}", it)
                        }
                        .getOrNull()
                    var beatBpm = FALLBACK_BPM
                    var beatOffsetMs = 0f
                    if (samples != null && samples.samples.isNotEmpty()) {
                        val framesPerWindow =
                            (WINDOW_MILLIS * samples.sampleRate / 1000L).toInt().coerceAtLeast(1)
                        val decodedWindows =
                            min(WINDOW_COUNT, samples.samples.size / framesPerWindow)
                        for (index in 0 until decodedWindows) {
                            val startFrame = index * framesPerWindow
                            val windowSamples =
                                samples.samples.copyOfRange(
                                    startFrame,
                                    startFrame + framesPerWindow,
                                )
                            if (index == 0) {
                                var sumSquares = 0.0
                                for (sample in windowSamples) sumSquares +=
                                    sample.toDouble() * sample
                                val openingRms = sqrt(sumSquares / windowSamples.size).toFloat()
                                if (openingRms >= MIN_TEMPO_RMS) {
                                    BeatDetector.estimate(windowSamples, samples.sampleRate)?.let {
                                        beatBpm = it.bpm
                                        beatOffsetMs = it.beatOffsetMs
                                    }
                                }
                            }
                            fillRms(
                                windowSamples,
                                samples.sampleRate,
                                (windows[index].startMs / BUCKET_MILLIS).toInt(),
                                rms,
                            )
                        }
                    }
                    TrackAudioProfile(
                        beatBpm,
                        beatOffsetMs,
                        BUCKET_MILLIS,
                        buildIntensity(interpolate(rms)),
                    )
                }
            synchronized(cache) { cache[track.id] = profile }
            profile
        }
    }

    private fun fillRms(
        samples: FloatArray,
        sampleRate: Int,
        startBucket: Int,
        rms: FloatArray,
    ) {
        val bucketSamples = (sampleRate.toLong() * BUCKET_MILLIS / 1000L).toInt().coerceAtLeast(1)
        val bucketCount = (samples.size + bucketSamples - 1) / bucketSamples
        for (bucket in 0 until bucketCount) {
            val target = startBucket + bucket
            if (target >= rms.size) break
            val start = bucket * bucketSamples
            val end = min(start + bucketSamples, samples.size)
            var sumSquares = 0.0
            for (i in start until end) sumSquares += samples[i].toDouble() * samples[i]
            rms[target] = sqrt(sumSquares / (end - start)).toFloat()
        }
    }

    /** Fill undecoded gaps by linear interpolation of the surrounding loudness. */
    private fun interpolate(rms: FloatArray): FloatArray {
        var lastKnown = -1
        for (i in rms.indices) {
            if (rms[i] >= 0f) {
                if (lastKnown >= 0) {
                    val span = i - lastKnown
                    for (j in 1 until span) {
                        val fraction = j.toFloat() / span
                        rms[lastKnown + j] = rms[lastKnown] * (1f - fraction) + rms[i] * fraction
                    }
                }
                lastKnown = i
            }
        }
        if (lastKnown < 0) rms.fill(0f)
        else for (i in lastKnown + 1 until rms.size) rms[i] = rms[lastKnown]
        return rms
    }

    /**
     * Normalize loudness against the track's own quiet/loud range so dynamic changes inside a song
     * are clearly visible, while the overall level still scales the pulse across tracks.
     */
    internal fun buildIntensity(rms: FloatArray): FloatArray {
        if (rms.isEmpty()) return rms
        val sorted = rms.sorted()
        val low = sorted[(sorted.size * 0.1).toInt().coerceIn(0, sorted.lastIndex)]
        val high = sorted[(sorted.size * 0.9).toInt().coerceIn(0, sorted.lastIndex)]
        val range = (high - low).coerceAtLeast(0.02f)
        val average = rms.average().toFloat()
        val overall = ((average - 0.01f) / 0.15f).coerceIn(0.2f, 1f)
        return FloatArray(rms.size) { index ->
            val relative = ((rms[index] - low) / range).coerceIn(0f, 1f)
            overall * relative.pow(1.2f)
        }
    }

    private val EMPTY_PROFILE = TrackAudioProfile(FALLBACK_BPM, 0f, BUCKET_MILLIS, FloatArray(0))
}
