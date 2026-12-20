package org.sunsetware.phocid.data

import android.util.Log

/**
 * JNI binding for the bliss-audio analysis native library (`libbliss_jni.so`). If the library is
 * missing or fails to load, [analyzeSamplesOrNull] degrades to `null` so recommendations are simply
 * unavailable instead of crashing.
 */
object BlissNative {
    private val loaded: Boolean

    @JvmStatic external fun analyzeSamples(samples: FloatArray, sampleRate: Int): FloatArray?

    @JvmStatic external fun analyzeAudioFile(path: String, isOpus: Boolean): FloatArray?

    @JvmStatic
    external fun analyzeAudioFileWindows(
        path: String,
        isOpus: Boolean,
        startMs: LongArray,
        durationMs: LongArray,
    ): FloatArray?

    init {
        var success = false
        try {
            System.loadLibrary("bliss_jni")
            success = true
        } catch (ex: Throwable) {
            Log.e("Phocid", "Can't load bliss_jni, recommendations disabled", ex)
        }
        loaded = success
    }

    fun analyzeSamplesOrNull(monoSamples: MonoAudioSamples?): FloatArray? {
        if (!loaded || monoSamples == null) return null
        return try {
            analyzeSamples(monoSamples.samples, monoSamples.sampleRate)
        } catch (ex: Throwable) {
            Log.e("Phocid", "Can't analyze track", ex)
            null
        }
    }

    /**
     * Decodes the audio file at [path] in-process (vendored libopus for opus,
     * Symphonia otherwise) and returns its 23-length feature vector, or `null`.
     */
    fun analyzeAudioFileOrNull(path: String, isOpus: Boolean): FloatArray? {
        if (!loaded) return null
        return try {
            analyzeAudioFile(path, isOpus)
        } catch (ex: Throwable) {
            Log.e("Phocid", "Can't analyze audio file $path", ex)
            null
        }
    }

    /**
     * Decodes only the given [windows] (start offset and length in milliseconds) of the file at
     * [path] and returns the bliss feature vector for the sampled audio, or `null`.
     */
    fun analyzeAudioFileOrNull(
        path: String,
        isOpus: Boolean,
        windows: List<AnalysisWindow>,
    ): FloatArray? {
        if (!loaded || windows.isEmpty()) return null
        return try {
            analyzeAudioFileWindows(
                path,
                isOpus,
                LongArray(windows.size) { windows[it].startMs },
                LongArray(windows.size) { windows[it].durationMs },
            )
        } catch (ex: Throwable) {
            Log.e("Phocid", "Can't analyze audio file $path", ex)
            null
        }
    }
}