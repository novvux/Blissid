package org.sunsetware.phocid.data

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.util.Log

data class MonoAudioSamples(val samples: FloatArray, val sampleRate: Int)

/**
 * Decodes audio [Uri]s to mono float samples using [MediaExtractor] + [MediaCodec] — i.e. the
 * platform decoders that understand OPUS/OGG/etc. that Symphonia on the native side can't handle.
 *
 * A single instance owns one extractor and one codec and [decode]s tracks sequentially, so a worker
 * coroutine should keep one instance alive for its lifetime. Spinning up a fresh extractor + codec
 * per track (from multiple threads at once) wedges the platform media services, so don't do that.
 *
 * Decoded length is capped at [capSeconds] so a track can't balloon into gigabytes of floats.
 */
class AudioSamplesDecoder(private val context: Context) : AutoCloseable {
    private val extractor = MediaExtractor()
    private var codec: MediaCodec? = null
    private var codecMime: String? = null
    private val codecInfo = MediaCodec.BufferInfo()
    private var byteScratch = ByteArray(0)

    fun decode(uri: Uri, capSeconds: Int = 90): MonoAudioSamples? {
        return try {
            extractor.setDataSource(context, uri, null)
            decodeConfigured(uri.toString(), capSeconds)
        } catch (ex: Exception) {
            Log.w("Phocid", "Can't open $uri", ex)
            null
        }
    }

    /** Decodes a regular file path, e.g. a cached MediaStore copy or direct track path. */
    fun decodeFile(path: String, capSeconds: Int = 90): MonoAudioSamples? {
        return try {
            extractor.setDataSource(path)
            decodeConfigured(path, capSeconds)
        } catch (ex: Exception) {
            Log.w("Phocid", "Can't open $path", ex)
            null
        }
    }

    private fun decodeConfigured(label: String, capSeconds: Int): MonoAudioSamples? {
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
        return try {
            if (codecMime != mime) {
                runCatching { codec?.stop() }
                runCatching { codec?.release() }
                codec =
                    MediaCodec.createDecoderByType(mime).also {
                        it.configure(format, null, null, 0)
                        it.start()
                        codecMime = mime
                    }
            } else {
                val codec = codec!!
                runCatching { codec.stop() }
                codec.configure(format, null, null, 0)
                codec.start()
            }
            decodeLoop(capSeconds)
        } catch (ex: Exception) {
            Log.e("Phocid", "MediaCodec failed for $label", ex)
            null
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

    private fun decodeLoop(capSeconds: Int): MonoAudioSamples? {
        val codec = codec!!
        var samples = FloatArray(INITIAL_SAMPLE_CAPACITY)
        var totalFrames = 0
        var sampleRate = 0
        var channelCount = 2
        var pcmEncoding = AudioFormat.ENCODING_PCM_16BIT
        var formatKnown = false

        var inputEos = false
        var outputEos = false
        var iterSinceOutput = 0
        val startNs = System.nanoTime()
        val timeoutNs = 5_000_000_000L

        while (!outputEos) {
            if (sampleRate > 0 && totalFrames >= sampleRate * capSeconds) {
                inputEos = true
            }
            if (System.nanoTime() - startNs > timeoutNs) {
                // Platform decoders occasionally wedge on a track. Fail fast and let the caller
                // fall back to the native decoder instead of stalling all analysis workers.
                Log.w("Phocid", "platform decode timed out after 5s")
                return null
            }
            if (!inputEos) {
                val index = codec.dequeueInputBuffer(5_000L)
                if (index >= 0) {
                    val sampleSize = extractor.sampleSize
                    if (sampleSize < 0) {
                        inputEos = true
                        codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    } else {
                        val input = codec.getInputBuffer(index)!!
                        val size = extractor.readSampleData(input, 0)
                        codec.queueInputBuffer(index, 0, size, extractor.sampleTime, 0)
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
                }
                MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    iterSinceOutput += 1
                    if (iterSinceOutput > 40 && !formatKnown) {
                        // Some formats only produce output after the first input chunk; allow that.
                        iterSinceOutput = 0
                    }
                }
                else ->
                    if (outIndex >= 0) {
                        iterSinceOutput = 0
                        val output = codec.getOutputBuffer(outIndex)!!
                        val size = codecInfo.size
                        if (size > 0 && formatKnown) {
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
                                val needed = totalFrames + frames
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
                                    frames,
                                    channelCount,
                                    pcmEncoding,
                                    samples,
                                    totalFrames,
                                )
                                totalFrames = needed
                            }
                        }
                        codec.releaseOutputBuffer(outIndex, false)
                        if ((codecInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputEos = true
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
        frames: Int,
        channelCount: Int,
        pcmEncoding: Int,
        output: FloatArray,
        outputOffset: Int,
    ) {
        when (pcmEncoding) {
            AudioFormat.ENCODING_PCM_FLOAT -> {
                var p = 0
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
                var p = 0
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
                var p = 0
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

    override fun close() {
        runCatching { codec?.stop() }
        runCatching { codec?.release() }
        codec = null
        codecMime = null
        runCatching { extractor.release() }
    }

    private companion object {
        const val INITIAL_SAMPLE_CAPACITY = 65_536
    }
}
