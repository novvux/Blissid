package org.sunsetware.phocid.data

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.util.Log
import kotlin.math.ceil

data class MonoAudioSamples(val samples: FloatArray, val sampleRate: Int)

/**
 * Decodes audio [Uri]s to mono float samples using [MediaExtractor] + [MediaCodec] — i.e. the
 * platform decoders that understand OPUS/OGG/etc. that Symphonia on the native side can't handle.
 *
 * A single instance owns one extractor and one codec and [decode]s tracks sequentially, so a worker
 * coroutine should keep one instance alive for its lifetime. Spinning up a fresh extractor + codec
 * per track (from multiple threads at once) wedges the platform media services, so don't do that.
 *
 * Only the requested [AnalysisWindow]s are decoded. If seeking is unavailable the decoder falls
 * back to decoding the opening moments of the track so long files still cannot balloon memory.
 */
class AudioSamplesDecoder(private val context: Context) : AutoCloseable {
    private var extractor = MediaExtractor()
    private var codec: MediaCodec? = null
    private var codecMime: String? = null
    private val codecInfo = MediaCodec.BufferInfo()
    private var byteScratch = ByteArray(0)
    private var inputSampleRate = 0
    private var inputChannelCount = 2
    private var inputPcmEncoding = AudioFormat.ENCODING_PCM_16BIT

    fun decode(
        uri: Uri,
        windows: List<AnalysisWindow>,
        isActive: () -> Boolean = { true },
    ): MonoAudioSamples? {
        return decodeWith("$uri", windows, isActive) { it.setDataSource(context, uri, null) }
    }

    /** Decodes the requested [windows] from a regular file into consecutive mono samples. */
    fun decodeFile(
        path: String,
        windows: List<AnalysisWindow>,
        isActive: () -> Boolean = { true },
    ): MonoAudioSamples? {
        return decodeWith(path, windows, isActive) { it.setDataSource(path) }
    }

    private fun decodeWith(
        label: String,
        windows: List<AnalysisWindow>,
        isActive: () -> Boolean,
        open: (MediaExtractor) -> Unit,
    ): MonoAudioSamples? {
        if (windows.isEmpty()) return null
        return try {
            if (!isActive()) return null
            open(extractor)
            val result = decodeAttempt(label, windows, isActive)
            if (!isActive()) return null
            val needsFallback =
                result == null ||
                    (windows.any { it.startMs > 0L } &&
                        result.samples.size <
                            windows.sumOf { it.durationMs } * result.sampleRate / 4000)
            if (!needsFallback) {
                result
            } else {
                // Recreate the extractor/codec for a clean pass from the start of the track.
                releaseExtractorAndCodec()
                extractor = MediaExtractor()
                if (!isActive()) return null
                open(extractor)
                decodeAttempt(
                    label,
                    listOf(AnalysisWindow(0L, windows.sumOf { it.durationMs })),
                    isActive,
                )
            }
        } catch (ex: Exception) {
            Log.w("Phocid", "Can't open $label", ex)
            null
        }
    }

    private fun decodeAttempt(
        label: String,
        windows: List<AnalysisWindow>,
        isActive: () -> Boolean,
    ): MonoAudioSamples? {
        if (!isActive()) return null
        val format =
            selectAudioTrack()
                ?: run {
                    Log.w("Phocid", "No audio track in $label")
                    return null
                }
        val mime =
            format.getString(MediaFormat.KEY_MIME)
                ?: run {
                    Log.w("Phocid", "No mime for $label")
                    return null
                }
        inputSampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE, 0)
        inputChannelCount = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT, 2).coerceAtLeast(1)
        inputPcmEncoding =
            format.getInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
        if (!isActive()) return null
        return try {
            prepareCodec(format, mime)
            decodeLoop(windows, isActive)
        } catch (ex: Exception) {
            Log.e("Phocid", "MediaCodec failed for $label", ex)
            null
        }
    }

    private fun prepareCodec(format: MediaFormat, mime: String) {
        if (codecMime != mime) {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            codec =
                MediaCodec.createDecoderByType(mime).also {
                    it.configure(format, null, null, 0)
                    it.start()
                }
            codecMime = mime
        } else {
            val codec = codec!!
            runCatching { codec.stop() }
            codec.configure(format, null, null, 0)
            codec.start()
        }
    }

    private fun selectAudioTrack(): MediaFormat? {
        for (i in 0 until extractor.trackCount) {
            val format = extractor.getTrackFormat(i)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("audio/")) {
                extractor.selectTrack(i)
                return format
            }
        }
        return null
    }

    private fun decodeLoop(
        windows: List<AnalysisWindow>,
        isActive: () -> Boolean,
    ): MonoAudioSamples? {
        val codec = codec!!
        var samples = FloatArray(INITIAL_SAMPLE_CAPACITY)
        var totalFrames = 0
        // The configured track format is authoritative until the decoder reports its output
        // format. A flush() does not always re-emit INFO_OUTPUT_FORMAT_CHANGED, so starting from
        // the input format keeps the first seeked window decodable.
        var sampleRate = inputSampleRate
        var channelCount = inputChannelCount
        var pcmEncoding = inputPcmEncoding
        var formatKnown = sampleRate > 0

        val sortedWindows = windows.filter { it.durationMs > 0L }.sortedBy { it.startMs }
        if (sortedWindows.isEmpty()) return null

        for ((windowIndex, window) in sortedWindows.withIndex()) {
            if (!isActive()) return null
            val startUs = window.startMs * 1000L
            val endUs = (window.startMs + window.durationMs) * 1000L
            if (startUs > 0L || windowIndex > 0) {
                extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                codec.flush()
            }
            val position = extractor.sampleTime
            if (position < 0L || position >= endUs) {
                continue
            }
            val windowStartNs = System.nanoTime()
            val timeoutNs = 5_000_000_000L
            var inputEos = false
            var outputEos = false
            var windowFrames = 0
            var targetFrames = 0
            if (sampleRate > 0) targetFrames = (window.durationMs * sampleRate / 1000L).toInt()

            while (!outputEos) {
                if (!isActive()) return null
                if (System.nanoTime() - windowStartNs > timeoutNs) {
                    // Platform decoders occasionally wedge on a track. Fail fast and let the caller
                    // fall back to the native decoder instead of stalling all analysis workers.
                    Log.w("Phocid", "platform decode timed out after 5s")
                    return null
                }
                if (targetFrames > 0 && windowFrames >= targetFrames) break
                if (!inputEos) {
                    val index = codec.dequeueInputBuffer(5_000L)
                    if (index >= 0) {
                        val sampleSize = extractor.sampleSize
                        val sampleTime = extractor.sampleTime
                        if (sampleSize < 0 || sampleTime < 0L || sampleTime >= endUs) {
                            inputEos = true
                            codec.queueInputBuffer(
                                index,
                                0,
                                0,
                                sampleTime.coerceAtLeast(0L),
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                        } else {
                            val input = codec.getInputBuffer(index)!!
                            val size = extractor.readSampleData(input, 0)
                            codec.queueInputBuffer(index, 0, size, sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                when (val outIndex = codec.dequeueOutputBuffer(codecInfo, 5_000L)) {
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val outputFormat = codec.outputFormat
                        sampleRate = outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channelCount = outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        pcmEncoding =
                            outputFormat.getInteger(
                                MediaFormat.KEY_PCM_ENCODING,
                                AudioFormat.ENCODING_PCM_16BIT,
                            )
                        formatKnown = true
                        if (sampleRate > 0) {
                            targetFrames = (window.durationMs * sampleRate / 1000L).toInt()
                        }
                    }
                    MediaCodec.INFO_TRY_AGAIN_LATER -> Unit
                    else ->
                        if (outIndex >= 0) {
                            val output = codec.getOutputBuffer(outIndex)!!
                            val size = codecInfo.size
                            if (size > 0 && formatKnown && sampleRate > 0) {
                                if (byteScratch.size < size) byteScratch = ByteArray(size)
                                output.position(codecInfo.offset)
                                output.get(byteScratch, 0, size)
                                val bytesPerSample =
                                    when (pcmEncoding) {
                                        AudioFormat.ENCODING_PCM_FLOAT -> 4
                                        AudioFormat.ENCODING_PCM_8BIT -> 1
                                        else -> 2
                                    }
                                val bytesPerFrame = channelCount * bytesPerSample
                                if (bytesPerFrame > 0) {
                                    val frames = size / bytesPerFrame
                                    val ptsUs = codecInfo.presentationTimeUs
                                    val startFrame: Int
                                    val endFrame: Int
                                    if (ptsUs >= 0L) {
                                        val startOffset =
                                            ceil(
                                                    (startUs - ptsUs).toDouble() *
                                                        sampleRate /
                                                        1_000_000.0,
                                                )
                                                .toInt()
                                                .coerceAtLeast(0)
                                        val endOffset =
                                            ceil(
                                                    (endUs - ptsUs).toDouble() *
                                                        sampleRate /
                                                        1_000_000.0,
                                                )
                                                .toInt()
                                                .coerceIn(0, frames)
                                        startFrame = startOffset.coerceAtMost(frames)
                                        endFrame = endOffset
                                    } else {
                                        startFrame = 0
                                        endFrame = frames
                                    }
                                    if (endFrame > startFrame) {
                                        val take = endFrame - startFrame
                                        val needed = totalFrames + take
                                        if (needed > samples.size) {
                                            var newSize = samples.size
                                            while (newSize < needed) {
                                                newSize =
                                                    if (newSize > Int.MAX_VALUE / 2) Int.MAX_VALUE
                                                    else newSize * 2
                                            }
                                            samples = samples.copyOf(newSize)
                                        }
                                        convertToMonoInto(
                                            byteScratch,
                                            startFrame,
                                            take,
                                            channelCount,
                                            pcmEncoding,
                                            bytesPerSample,
                                            samples,
                                            totalFrames,
                                        )
                                        totalFrames = needed
                                        windowFrames += take
                                    }
                                }
                            }
                            codec.releaseOutputBuffer(outIndex, false)
                            if ((codecInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                                outputEos = true
                            }
                        }
                }
            }
        }
        if (totalFrames == 0) return null
        val result = if (totalFrames == samples.size) samples else samples.copyOf(totalFrames)
        return MonoAudioSamples(result, sampleRate)
    }

    private fun convertToMonoInto(
        chunk: ByteArray,
        startFrame: Int,
        frames: Int,
        channelCount: Int,
        pcmEncoding: Int,
        bytesPerSample: Int,
        output: FloatArray,
        outputOffset: Int,
    ) {
        var p = startFrame * channelCount * bytesPerSample
        when (pcmEncoding) {
            AudioFormat.ENCODING_PCM_FLOAT -> {
                for (f in 0 until frames) {
                    var sum = 0f
                    for (c in 0 until channelCount) {
                        val bits =
                            (chunk[p].toInt() and 0xff) or
                                ((chunk[p + 1].toInt() and 0xff) shl 8) or
                                ((chunk[p + 2].toInt() and 0xff) shl 16) or
                                ((chunk[p + 3].toInt() and 0xff) shl 24)
                        sum += Float.fromBits(bits)
                        p += 4
                    }
                    output[outputOffset + f] = sum / channelCount
                }
            }
            AudioFormat.ENCODING_PCM_8BIT -> {
                for (f in 0 until frames) {
                    var sum = 0f
                    for (c in 0 until channelCount) {
                        sum += (chunk[p].toInt() and 0xff) / 128f - 1f
                        p += 1
                    }
                    output[outputOffset + f] = sum / channelCount
                }
            }
            else -> {
                // 16-bit PCM: what every platform audio decoder emits.
                for (f in 0 until frames) {
                    var sum = 0f
                    for (c in 0 until channelCount) {
                        val lo = chunk[p].toInt() and 0xff
                        val hi = chunk[p + 1].toInt() and 0xff
                        sum += (hi shl 8 or lo).toShort() / 32768f
                        p += 2
                    }
                    output[outputOffset + f] = sum / channelCount
                }
            }
        }
    }

    private fun releaseExtractorAndCodec() {
        codec?.let {
            runCatching { it.stop() }
            runCatching { it.release() }
        }
        codec = null
        codecMime = null
        runCatching { extractor.release() }
    }

    override fun close() {
        releaseExtractorAndCodec()
    }

    private companion object {
        const val INITIAL_SAMPLE_CAPACITY = 65_536
    }
}
