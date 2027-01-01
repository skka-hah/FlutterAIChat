package com.skka.ai_chat

import android.graphics.Bitmap
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Hardware-accelerated local video inspection bridge over `ai_chat/media_host`.
 *
 * Runs strictly on a Flutter background task queue using built-in Android
 * MediaMetadataRetriever, MediaExtractor, and MediaCodec (zero third-party
 * native binaries).
 */
internal class MediaHostBridge(messenger: BinaryMessenger) {
    private val channel = MethodChannel(
        messenger,
        CHANNEL_NAME,
        StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue()
    )

    init {
        channel.setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *>
            try {
                when (call.method) {
                    "probeVideo" -> {
                        val file = requireReadableFile(args?.get("filePath") as? String)
                        result.success(probeVideo(file))
                    }
                    "extractFrames" -> {
                        val file = requireReadableFile(args?.get("filePath") as? String)
                        val rawTimestamps = args?.get("timestampsMs") as? List<*>
                            ?: throw MediaBridgeError("invalid_argument", "Missing timestampsMs.")
                        val timestamps = rawTimestamps
                            .mapNotNull { (it as? Number)?.toLong() }
                            .filter { it >= 0L }
                            .take(MAX_FRAME_COUNT)
                        val maxDimension = ((args?.get("maxDimension") as? Number)?.toInt() ?: 1024)
                            .coerceIn(MIN_DIMENSION, MAX_DIMENSION)
                        result.success(extractFrames(file, timestamps, maxDimension))
                    }
                    "extractAudioPcm16k" -> {
                        val file = requireReadableFile(args?.get("filePath") as? String)
                        val maxDurationMs = ((args?.get("maxDurationMs") as? Number)?.toInt()
                            ?: MAX_AUDIO_DURATION_MS)
                            .coerceIn(1_000, MAX_AUDIO_DURATION_MS)
                        result.success(extractAudioPcm16k(file, maxDurationMs))
                    }
                    else -> result.notImplemented()
                }
            } catch (error: MediaBridgeError) {
                result.error(error.code, error.message, null)
            } catch (error: Exception) {
                result.error("decode_failed", error.message ?: "Video operation failed.", null)
            }
        }
    }

    private fun requireReadableFile(rawPath: String?): File {
        val trimmed = rawPath?.trim()
        if (trimmed.isNullOrEmpty()) {
            throw MediaBridgeError("invalid_argument", "Missing video file path.")
        }
        val file = File(trimmed)
        if (!file.exists() || !file.isFile || !file.canRead()) {
            throw MediaBridgeError("file_not_found", "Video file is unavailable.")
        }
        return file
    }

    private fun probeVideo(file: File): Map<String, Any> {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(file.absolutePath)
            val durationMs = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull()
                ?.coerceAtLeast(0L)
                ?: 0L
            val rawWidth = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                ?.toIntOrNull()
                ?.coerceAtLeast(0)
                ?: 0
            val rawHeight = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                ?.toIntOrNull()
                ?.coerceAtLeast(0)
                ?: 0
            val rotation = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull()
                ?: 0
            val hasVideoFlag = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO)
                ?.equals("yes", ignoreCase = true) == true
            if (!hasVideoFlag && (rawWidth <= 0 || rawHeight <= 0)) {
                throw MediaBridgeError(
                    "no_video_track",
                    "Container does not expose a decodable video track."
                )
            }
            val (width, height) = if (rotation == 90 || rotation == 270) {
                rawHeight to rawWidth
            } else {
                rawWidth to rawHeight
            }
            val hasAudio = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO)
                ?.equals("yes", ignoreCase = true) == true
            val mimeType = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE)
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?: guessMimeType(file.name)

            return mapOf(
                "durationMs" to durationMs,
                "width" to width,
                "height" to height,
                "hasAudio" to hasAudio,
                "mimeType" to mimeType,
                "byteSize" to file.length()
            )
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun extractFrames(
        file: File,
        timestampsMs: List<Long>,
        maxDimension: Int
    ): List<Map<String, Any>> {
        if (timestampsMs.isEmpty()) return emptyList()

        val retriever = MediaMetadataRetriever()
        val results = mutableListOf<Map<String, Any>>()
        try {
            retriever.setDataSource(file.absolutePath)
            val rawWidth = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                ?.toIntOrNull()
                ?: 0
            val rawHeight = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                ?.toIntOrNull()
                ?: 0
            val rotation = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull()
                ?: 0
            val (displayW, displayH) = if (rotation == 90 || rotation == 270) {
                rawHeight to rawWidth
            } else {
                rawWidth to rawHeight
            }

            for (tsMs in timestampsMs) {
                val tsUs = tsMs * 1000L
                val decoded = decodeScaledFrame(retriever, tsUs, displayW, displayH, maxDimension)
                    ?: continue
                var finalBitmap: Bitmap = decoded
                try {
                    val longest = max(decoded.width, decoded.height)
                    if (longest > maxDimension && longest > 0) {
                        val scale = maxDimension.toFloat() / longest.toFloat()
                        val targetW = max(1, (decoded.width * scale).roundToInt())
                        val targetH = max(1, (decoded.height * scale).roundToInt())
                        finalBitmap = Bitmap.createScaledBitmap(decoded, targetW, targetH, true)
                    }
                    val out = ByteArrayOutputStream()
                    val encodedOk = finalBitmap.compress(
                        Bitmap.CompressFormat.JPEG,
                        JPEG_QUALITY,
                        out
                    )
                    if (!encodedOk) continue
                    val bytes = out.toByteArray()
                    if (bytes.isEmpty()) continue
                    results.add(
                        mapOf(
                            "timestampMs" to tsMs,
                            "bytes" to bytes,
                            "mimeType" to "image/jpeg",
                            "width" to finalBitmap.width,
                            "height" to finalBitmap.height
                        )
                    )
                } finally {
                    if (finalBitmap !== decoded) {
                        finalBitmap.recycle()
                    }
                    decoded.recycle()
                }
            }
            return results
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun decodeScaledFrame(
        retriever: MediaMetadataRetriever,
        timeUs: Long,
        displayWidth: Int,
        displayHeight: Int,
        maxDimension: Int
    ): Bitmap? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1 &&
            displayWidth > 0 && displayHeight > 0
        ) {
            val longest = max(displayWidth, displayHeight)
            val scale = if (longest > maxDimension) {
                maxDimension.toFloat() / longest.toFloat()
            } else {
                1.0f
            }
            val dstW = max(1, (displayWidth * scale).roundToInt())
            val dstH = max(1, (displayHeight * scale).roundToInt())
            return retriever.getScaledFrameAtTime(
                timeUs,
                MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                dstW,
                dstH
            ) ?: retriever.getScaledFrameAtTime(
                timeUs,
                MediaMetadataRetriever.OPTION_CLOSEST,
                dstW,
                dstH
            )
        }
        return retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            ?: retriever.getFrameAtTime(timeUs, MediaMetadataRetriever.OPTION_CLOSEST)
    }

    private fun extractAudioPcm16k(file: File, maxDurationMs: Int): ByteArray? {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(file.absolutePath)
            var audioTrackIndex = -1
            var audioFormat: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(i)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    audioTrackIndex = i
                    audioFormat = format
                    break
                }
            }
            if (audioTrackIndex < 0 || audioFormat == null) {
                return null
            }

            extractor.selectTrack(audioTrackIndex)
            val mime = audioFormat.getString(MediaFormat.KEY_MIME) ?: return null
            var sampleRate = audioFormat.getIntegerOrDefault(MediaFormat.KEY_SAMPLE_RATE, TARGET_SAMPLE_RATE)
            var channelCount = audioFormat.getIntegerOrDefault(MediaFormat.KEY_CHANNEL_COUNT, 1)

            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(audioFormat, null, null, 0)
            codec.start()

            val maxDurationUs = maxDurationMs.toLong() * 1000L
            val maxOutputBytes = maxDurationMs.toLong() * (TARGET_SAMPLE_RATE / 1000L) * 2L
            val pcmOut = ByteArrayOutputStream()
            val bufferInfo = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var idleSpins = 0

            while (!outputDone && pcmOut.size() < maxOutputBytes && idleSpins < MAX_CODEC_IDLE_SPINS) {
                if (!inputDone) {
                    val inputIndex = codec.dequeueInputBuffer(CODEC_TIMEOUT_US)
                    if (inputIndex >= 0) {
                        val inputBuffer = codec.getInputBuffer(inputIndex)
                        if (inputBuffer != null) {
                            val sampleSize = extractor.readSampleData(inputBuffer, 0)
                            val sampleTimeUs = extractor.sampleTime
                            if (sampleSize < 0 || sampleTimeUs > maxDurationUs) {
                                codec.queueInputBuffer(
                                    inputIndex, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM
                                )
                                inputDone = true
                            } else {
                                codec.queueInputBuffer(inputIndex, 0, sampleSize, sampleTimeUs, 0)
                                extractor.advance()
                            }
                        }
                    }
                }

                val outputIndex = codec.dequeueOutputBuffer(bufferInfo, CODEC_TIMEOUT_US)
                when {
                    outputIndex >= 0 -> {
                        idleSpins = 0
                        val outputBuffer = codec.getOutputBuffer(outputIndex)
                        if (outputBuffer != null && bufferInfo.size > 0) {
                            outputBuffer.position(bufferInfo.offset)
                            outputBuffer.limit(bufferInfo.offset + bufferInfo.size)
                            val chunk = ByteArray(bufferInfo.size)
                            outputBuffer.get(chunk)
                            appendResampledMono16k(
                                pcmBytes = chunk,
                                sourceSampleRate = sampleRate,
                                channelCount = channelCount,
                                out = pcmOut,
                                maxTotalBytes = maxOutputBytes.toInt()
                            )
                        }
                        codec.releaseOutputBuffer(outputIndex, false)
                        if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputDone = true
                        }
                    }
                    outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        idleSpins = 0
                        val newFormat = codec.outputFormat
                        sampleRate = newFormat.getIntegerOrDefault(
                            MediaFormat.KEY_SAMPLE_RATE,
                            sampleRate
                        )
                        channelCount = newFormat.getIntegerOrDefault(
                            MediaFormat.KEY_CHANNEL_COUNT,
                            channelCount
                        )
                    }
                    else -> {
                        idleSpins++
                    }
                }
            }

            val resultBytes = pcmOut.toByteArray()
            return if (resultBytes.isEmpty()) null else resultBytes
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { extractor.release() }
        }
    }

    private fun appendResampledMono16k(
        pcmBytes: ByteArray,
        sourceSampleRate: Int,
        channelCount: Int,
        out: ByteArrayOutputStream,
        maxTotalBytes: Int
    ) {
        val channels = max(1, channelCount)
        val srcRate = max(8_000, sourceSampleRate)
        val frameByteStride = channels * 2
        val totalFrames = pcmBytes.size / frameByteStride
        if (totalFrames <= 0 || out.size() >= maxTotalBytes) return

        val shortBuffer = java.nio.ByteBuffer.wrap(pcmBytes)
            .order(ByteOrder.LITTLE_ENDIAN)
            .asShortBuffer()

        val mono = ShortArray(totalFrames)
        for (i in 0 until totalFrames) {
            var sum = 0
            val base = i * channels
            for (c in 0 until channels) {
                sum += shortBuffer.get(base + c).toInt()
            }
            mono[i] = (sum / channels).coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }

        if (srcRate == TARGET_SAMPLE_RATE) {
            val remainingSamples = (maxTotalBytes - out.size()) / 2
            val count = min(mono.size, remainingSamples)
            for (i in 0 until count) {
                val sample = mono[i].toInt()
                out.write(sample and 0xFF)
                out.write((sample shr 8) and 0xFF)
            }
            return
        }

        val ratio = srcRate.toDouble() / TARGET_SAMPLE_RATE.toDouble()
        val outputSamples = ((totalFrames - 1) / ratio).toInt() + 1
        val remainingSamples = (maxTotalBytes - out.size()) / 2
        val count = min(outputSamples, remainingSamples)
        for (i in 0 until count) {
            val srcPos = i * ratio
            val idx0 = srcPos.toInt().coerceIn(0, totalFrames - 1)
            val idx1 = min(idx0 + 1, totalFrames - 1)
            val frac = srcPos - idx0
            val interpolated = (mono[idx0] * (1.0 - frac) + mono[idx1] * frac)
                .roundToInt()
                .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            out.write(interpolated and 0xFF)
            out.write((interpolated shr 8) and 0xFF)
        }
    }

    private fun MediaFormat.getIntegerOrDefault(key: String, defaultValue: Int): Int {
        return if (containsKey(key)) getInteger(key) else defaultValue
    }

    private fun guessMimeType(fileName: String): String {
        return when (fileName.substringAfterLast('.', "").lowercase()) {
            "mp4" -> "video/mp4"
            "mov" -> "video/quicktime"
            "m4v" -> "video/x-m4v"
            "webm" -> "video/webm"
            "mkv" -> "video/x-matroska"
            else -> "video/mp4"
        }
    }

    /** Stop accepting new media requests when the Flutter engine detaches. */
    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    private class MediaBridgeError(val code: String, override val message: String) : Exception(message)

    companion object {
        private const val CHANNEL_NAME = "ai_chat/media_host"
        private const val TARGET_SAMPLE_RATE = 16_000
        private const val MAX_AUDIO_DURATION_MS = 180_000
        private const val MAX_FRAME_COUNT = 8
        private const val MIN_DIMENSION = 64
        private const val MAX_DIMENSION = 2048
        private const val JPEG_QUALITY = 85
        private const val CODEC_TIMEOUT_US = 10_000L
        private const val MAX_CODEC_IDLE_SPINS = 200
    }
}
