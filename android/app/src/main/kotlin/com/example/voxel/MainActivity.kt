package com.example.voxel

import android.app.Activity
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import kotlin.math.log10
import kotlin.math.sqrt
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.jaudiotagger.audio.AudioFileIO
import org.jaudiotagger.audio.mp3.MP3File
import org.jaudiotagger.tag.FieldKey
import org.jaudiotagger.tag.images.ArtworkFactory
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class MainActivity : FlutterActivity() {
    companion object {
        private const val TAG_CHANNEL = "com.example.voxel/audio_tags"
        private const val WRITE_REQUEST_CODE = 4201
        private const val BATCH_WRITE_REQUEST_CODE = 4202
    }

    private val tagExecutor = Executors.newSingleThreadExecutor()
    private val loudnessExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread({
            try {
                android.os.Process.setThreadPriority(
                    android.os.Process.THREAD_PRIORITY_BACKGROUND
                )
            } catch (_: Throwable) {}
            runnable.run()
        }, "voxel-audio-scan").apply {
            isDaemon = true
        }
    }
    private val mainHandler = Handler(Looper.getMainLooper())

    private var pendingResult: MethodChannel.Result? = null
    private var pendingTempFile: File? = null
    private var pendingMediaUri: Uri? = null
    private var pendingFilePath: String? = null
    private var pendingBatchResult: MethodChannel.Result? = null

    override fun provideFlutterEngine(context: Context): FlutterEngine {
        return AudioServicePlugin.getFlutterEngine(context)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, TAG_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "writeTags" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        val title = call.argument<String>("title") ?: ""
                        val artist = call.argument<String>("artist") ?: ""
                        val album = call.argument<String>("album") ?: ""
                        val artworkPath = call.argument<String>("artworkPath")
                        handleWriteTags(filePath, title, artist, album, artworkPath, result)
                    }
                    "requestWritePermission" -> {
                        val paths = call.argument<List<String>>("filePaths") ?: emptyList()
                        handleRequestWritePermission(paths, result)
                    }
                    "readTagsBatch" -> {
                        val paths = call.argument<List<String>>("filePaths") ?: emptyList()
                        val artworkDir = call.argument<String>("artworkDir") ?: cacheDir.absolutePath
                        handleReadTagsBatch(paths, artworkDir, result)
                    }
                    "measureLoudness" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        handleMeasureLoudness(filePath, result)
                    }
                    "measureTrailingSilence" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        handleMeasureTrailingSilence(filePath, result)
                    }
                    "measureSilenceBounds" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        handleMeasureSilenceBounds(filePath, result)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun handleMeasureTrailingSilence(filePath: String, result: MethodChannel.Result) {
        if (filePath.isEmpty()) {
            safeReply(result, 0)
            return
        }
        loudnessExecutor.execute {
            val bounds = measureSilenceBoundsMs(filePath)
            safeReply(result, bounds["trail"] ?: 0)
        }
    }

    private fun handleMeasureSilenceBounds(filePath: String, result: MethodChannel.Result) {
        if (filePath.isEmpty()) {
            safeReply(result, mapOf("lead" to 0, "trail" to 0))
            return
        }
        loudnessExecutor.execute {
            val bounds = measureSilenceBoundsMs(filePath)
            safeReply(result, bounds)
        }
    }

    private fun safeReply(result: MethodChannel.Result, value: Any?) {
        mainHandler.post {
            try {
                result.success(value)
            } catch (_: Throwable) {
                // Engine may have been detached before background scan finished.
            }
        }
    }

    /**
     * Computes mean-square normalized amplitude (0.0..1.0) for a decoded PCM buffer.
     * Supports 16-bit PCM (default), 32-bit float PCM, and 8-bit unsigned PCM safely.
     */
    private fun computeBufferMeanSq(
        outBuf: java.nio.ByteBuffer,
        offset: Int,
        size: Int,
        pcmEncoding: Int
    ): Double {
        if (size <= 0 || offset < 0 || offset + size > outBuf.capacity()) return 0.0
        outBuf.position(offset)
        outBuf.limit(offset + size)
        var sumSq = 0.0
        var count = 0
        when (pcmEncoding) {
            android.media.AudioFormat.ENCODING_PCM_FLOAT -> {
                val floatCount = size / 4
                val fb = outBuf.order(java.nio.ByteOrder.nativeOrder()).asFloatBuffer()
                var i = 0
                while (i < floatCount) {
                    val sample = fb.get(i).toDouble()
                    if (sample.isFinite()) {
                        sumSq += sample * sample
                        count++
                    }
                    i += 2
                }
            }
            android.media.AudioFormat.ENCODING_PCM_8BIT -> {
                var i = 0
                while (i < size) {
                    val u = outBuf.get(offset + i).toInt() and 0xFF
                    val norm = (u - 128) / 128.0
                    sumSq += norm * norm
                    count++
                    i += 2
                }
            }
            else -> {
                // ENCODING_PCM_16BIT (little-endian signed 16-bit); sample every 2nd frame for low CPU
                val shortCount = size / 2
                var i = 0
                while (i < shortCount) {
                    val byteIdx = offset + i * 2
                    val lo = outBuf.get(byteIdx).toInt() and 0xFF
                    val hi = outBuf.get(byteIdx + 1).toInt()
                    val sample = ((hi shl 8) or lo).toShort()
                    val norm = sample / 32768.0
                    sumSq += norm * norm
                    count++
                    i += 2
                }
            }
        }
        return if (count > 0) sumSq / count else 0.0
    }

    /**
     * Decodes a local audio file with a single MediaExtractor + MediaCodec session
     * to detect both leading and trailing silence adaptively (no fixed tail cap).
     * Never throws; returns zeros on error or unsupported/short files.
     */
    private fun measureSilenceBoundsMs(filePath: String): Map<String, Int> {
        val zero = mapOf("lead" to 0, "trail" to 0)
        val file = File(filePath)
        if (!file.exists() || !file.canRead()) return zero

        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(filePath)
            var trackIndex = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    trackIndex = i
                    format = f
                    break
                }
            }
            if (trackIndex < 0 || format == null) return zero

            val mime = format.getString(MediaFormat.KEY_MIME) ?: return zero
            val durationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                format.getLong(MediaFormat.KEY_DURATION)
            } else {
                0L
            }
            if (durationUs <= 10_000_000L) return zero

            extractor.selectTrack(trackIndex)
            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(format, null, null, 0)
            codec.start()

            val info = MediaCodec.BufferInfo()
            // Threshold: ~ -36 dBFS (keeps soft intros/outros and reverb tails intact)
            val silencePower = 2.5e-4
            var pcmEncoding = android.media.AudioFormat.ENCODING_PCM_16BIT

            fun decodeWindow(startUs: Long, endUs: Long, findFirst: Boolean): Long {
                try {
                    extractor.seekTo(startUs, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                    codec.flush()
                } catch (_: Throwable) {
                    return -1L
                }

                var consecutiveAudible = 0
                var firstAudibleUs = -1L
                var lastAudibleUs = -1L
                var inputDone = false
                var outputDone = false
                var iterations = 0
                val maxIterations = 6000

                while (!outputDone && iterations < maxIterations) {
                    iterations++
                    if (!inputDone) {
                        val inIdx = try {
                            codec.dequeueInputBuffer(10_000)
                        } catch (_: Throwable) {
                            return if (findFirst) firstAudibleUs else lastAudibleUs
                        }
                        if (inIdx >= 0) {
                            val inBuf = try {
                                codec.getInputBuffer(inIdx)
                            } catch (_: Throwable) {
                                null
                            }
                            if (inBuf != null) {
                                val sampleSize = try {
                                    extractor.readSampleData(inBuf, 0)
                                } catch (_: Throwable) {
                                    -1
                                }
                                val sampleTime = extractor.sampleTime
                                try {
                                    if (sampleSize < 0 || sampleTime > endUs) {
                                        codec.queueInputBuffer(
                                            inIdx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM
                                        )
                                        inputDone = true
                                    } else {
                                        codec.queueInputBuffer(inIdx, 0, sampleSize, sampleTime, 0)
                                        extractor.advance()
                                    }
                                } catch (_: Throwable) {
                                    inputDone = true
                                }
                            }
                        }
                    }

                    val outIdx = try {
                        codec.dequeueOutputBuffer(info, 10_000)
                    } catch (_: Throwable) {
                        return if (findFirst) firstAudibleUs else lastAudibleUs
                    }
                    if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        try {
                            val outFmt = codec.outputFormat
                            if (outFmt.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                                pcmEncoding = outFmt.getInteger(MediaFormat.KEY_PCM_ENCODING)
                            }
                        } catch (_: Throwable) {}
                    } else if (outIdx >= 0) {
                        try {
                            val outBuf = codec.getOutputBuffer(outIdx)
                            if (outBuf != null && info.size > 0 && info.presentationTimeUs <= endUs) {
                                val meanSq = computeBufferMeanSq(
                                    outBuf, info.offset, info.size, pcmEncoding
                                )
                                if (meanSq >= silencePower) {
                                    consecutiveAudible++
                                    if (consecutiveAudible >= 2) {
                                        if (findFirst) {
                                            firstAudibleUs = info.presentationTimeUs
                                            outputDone = true
                                        } else if (info.presentationTimeUs > lastAudibleUs) {
                                            lastAudibleUs = info.presentationTimeUs
                                        }
                                    }
                                } else {
                                    consecutiveAudible = 0
                                }
                            }
                        } catch (_: Throwable) {
                        } finally {
                            try {
                                codec.releaseOutputBuffer(outIdx, false)
                            } catch (_: Throwable) {}
                        }
                        if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputDone = true
                        }
                    }
                }
                return if (findFirst) firstAudibleUs else lastAudibleUs
            }

            // 1) Adaptive forward scan for leading silence (10s first, then 20s steps)
            var leadWindowStartUs = 0L
            var firstAudibleUs = -1L
            var leadFirst = true
            var leadWindows = 0
            while (leadWindowStartUs < durationUs && firstAudibleUs < 0L && leadWindows < 12) {
                leadWindows++
                val stepUs = if (leadFirst) 10_000_000L else 20_000_000L
                leadFirst = false
                val endUs = (leadWindowStartUs + stepUs).coerceAtMost(durationUs)
                if (endUs <= leadWindowStartUs) break
                firstAudibleUs = decodeWindow(leadWindowStartUs, endUs, findFirst = true)
                if (firstAudibleUs < 0L) {
                    leadWindowStartUs = endUs
                }
            }

            // 2) Adaptive backward scan for trailing silence (15s first, then 30s steps)
            var trailWindowEndUs = durationUs
            var lastAudibleUs = -1L
            var trailFirst = true
            var trailWindows = 0
            while (trailWindowEndUs > 0L && lastAudibleUs < 0L && trailWindows < 32) {
                trailWindows++
                val stepUs = if (trailFirst) 15_000_000L else 30_000_000L
                trailFirst = false
                val startUs = (trailWindowEndUs - stepUs).coerceAtLeast(0L)
                if (startUs >= trailWindowEndUs) break
                lastAudibleUs = decodeWindow(startUs, trailWindowEndUs, findFirst = false)
                if (lastAudibleUs < 0L) {
                    trailWindowEndUs = startUs
                }
            }

            val durMs = (durationUs / 1000L).toInt()
            var leadMs = if (firstAudibleUs > 0L) (firstAudibleUs / 1000L).toInt() else 0
            var trailMs = if (lastAudibleUs >= 0L) ((durationUs - lastAudibleUs) / 1000L).toInt() else 0

            // Leave gentle breathing room around intros and outros so fades never clip notes.
            if (leadMs > 0) leadMs = (leadMs - 200).coerceAtLeast(0)
            if (trailMs > 0) trailMs = (trailMs - 600).coerceAtLeast(0)

            // Ignore tiny imperceptible gaps
            if (leadMs < 300) leadMs = 0
            if (trailMs < 400) trailMs = 0

            // Always preserve at least 10 seconds of playable audio
            val maxTotalTrimMs = (durMs - 10_000).coerceAtLeast(0)
            if (leadMs + trailMs > maxTotalTrimMs) {
                if (trailMs >= maxTotalTrimMs) {
                    leadMs = 0
                    trailMs = maxTotalTrimMs
                } else {
                    leadMs = (maxTotalTrimMs - trailMs).coerceAtLeast(0)
                }
            }

            Log.i(
                "VoxelSilence",
                "${file.name}: dur=${durMs}ms lead=${leadMs}ms trail=${trailMs}ms"
            )
            return mapOf("lead" to leadMs, "trail" to trailMs)
        } catch (e: Throwable) {
            Log.w("VoxelSilence", "Failed to measure $filePath: ${e.message}")
            return zero
        } finally {
            try {
                codec?.stop()
            } catch (_: Throwable) {}
            try {
                codec?.release()
            } catch (_: Throwable) {}
            try {
                extractor.release()
            } catch (_: Throwable) {}
        }
    }

    private fun handleMeasureLoudness(filePath: String, result: MethodChannel.Result) {
        if (filePath.isEmpty()) {
            result.success(null)
            return
        }
        loudnessExecutor.execute {
            val dbfs = measureTrackLoudnessDbfs(filePath)
            mainHandler.post {
                result.success(dbfs)
            }
        }
    }

    /**
     * Decodes 5 evenly-spaced 1.5s windows across a local audio file using
     * Android's native MediaExtractor + MediaCodec and computes gated RMS
     * loudness in dBFS (ignoring frames quieter than -50 dBFS).
     */
    private fun measureTrackLoudnessDbfs(filePath: String): Double? {
        val file = File(filePath)
        if (!file.exists() || !file.canRead()) return null

        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(filePath)
            var trackIndex = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    trackIndex = i
                    format = f
                    break
                }
            }
            if (trackIndex < 0 || format == null) return null

            val mime = format.getString(MediaFormat.KEY_MIME) ?: return null
            val durationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                format.getLong(MediaFormat.KEY_DURATION)
            } else {
                0L
            }
            extractor.selectTrack(trackIndex)

            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(format, null, null, 0)
            codec.start()

            val windowFractions = if (durationUs > 8_000_000L) {
                doubleArrayOf(0.15, 0.32, 0.50, 0.68, 0.85)
            } else {
                doubleArrayOf(0.0)
            }
            val windowDurationUs = 1_500_000L
            val info = MediaCodec.BufferInfo()
            // Energy gate: ignore silent gaps below -50 dBFS
            val gatePower = 1e-5
            var totalSumSq = 0.0
            var totalSamples = 0L

            for (fraction in windowFractions) {
                val startUs = (durationUs * fraction).toLong()
                val endUs = startUs + windowDurationUs
                if (startUs > 0L) {
                    extractor.seekTo(startUs, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                }
                codec.flush()

                var inputDone = false
                var outputDone = false
                var windowSamples = 0L
                val maxWindowIterations = 600
                var iterations = 0

                while (!outputDone && iterations < maxWindowIterations) {
                    iterations++
                    if (!inputDone) {
                        val inIdx = codec.dequeueInputBuffer(10_000)
                        if (inIdx >= 0) {
                            val inBuf = codec.getInputBuffer(inIdx)
                            if (inBuf != null) {
                                val sampleSize = extractor.readSampleData(inBuf, 0)
                                val sampleTime = extractor.sampleTime
                                if (sampleSize < 0 || (durationUs > 8_000_000L && sampleTime > endUs)) {
                                    codec.queueInputBuffer(
                                        inIdx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM
                                    )
                                    inputDone = true
                                } else {
                                    codec.queueInputBuffer(inIdx, 0, sampleSize, sampleTime, 0)
                                    extractor.advance()
                                }
                            }
                        }
                    }

                    val outIdx = codec.dequeueOutputBuffer(info, 10_000)
                    if (outIdx >= 0) {
                        val outBuf = codec.getOutputBuffer(outIdx)
                        if (outBuf != null && info.size >= 2) {
                            outBuf.position(info.offset)
                            outBuf.limit(info.offset + info.size)
                            val shortCount = info.size / 2
                            var chunkSumSq = 0.0
                            for (s in 0 until shortCount) {
                                val lo = outBuf.get().toInt() and 0xFF
                                val hi = outBuf.get().toInt()
                                val sample = ((hi shl 8) or lo).toShort()
                                val norm = sample / 32768.0
                                chunkSumSq += norm * norm
                            }
                            if (shortCount > 0) {
                                val chunkMeanSq = chunkSumSq / shortCount
                                if (chunkMeanSq >= gatePower) {
                                    totalSumSq += chunkSumSq
                                    totalSamples += shortCount
                                }
                                windowSamples += shortCount
                            }
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                        if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputDone = true
                        } else if (durationUs > 8_000_000L && windowSamples > 48_000L * 2L * 2L) {
                            outputDone = true
                        }
                    }
                }
            }

            if (totalSamples < 1024L || totalSumSq <= 0.0) return null
            val rms = sqrt(totalSumSq / totalSamples)
            if (rms <= 1e-6) return null
            return 20.0 * log10(rms)
        } catch (e: Throwable) {
            Log.w("VoxelLoudness", "Failed to measure $filePath: ${e.message}")
            return null
        } finally {
            try {
                codec?.stop()
                codec?.release()
            } catch (_: Throwable) {}
            try {
                extractor.release()
            } catch (_: Throwable) {}
        }
    }

    private fun handleReadTagsBatch(
        filePaths: List<String>,
        artworkDir: String,
        result: MethodChannel.Result
    ) {
        if (filePaths.isEmpty()) {
            result.success(emptyList<Map<String, Any?>>())
            return
        }
        tagExecutor.execute {
            val out = ArrayList<Map<String, Any?>>(filePaths.size)
            val artFolder = File(artworkDir)
            if (!artFolder.exists()) artFolder.mkdirs()

            for (path in filePaths) {
                try {
                    val file = File(path)
                    if (!file.exists()) continue

                    var title = ""
                    var artist = ""
                    var album = ""
                    var durationMs = 0L
                    var artBytes: ByteArray? = null

                    try {
                        val audioFile = AudioFileIO.read(file)
                        val tag = audioFile.tag
                        val header = audioFile.audioHeader
                        title = tag?.getFirst(FieldKey.TITLE)?.trim() ?: ""
                        artist = tag?.getFirst(FieldKey.ARTIST)?.trim() ?: ""
                        album = tag?.getFirst(FieldKey.ALBUM)?.trim() ?: ""
                        durationMs = (header?.trackLength ?: 0) * 1000L
                        artBytes = tag?.firstArtwork?.binaryData
                    } catch (_: Throwable) {
                        // Fall back to MediaMetadataRetriever below
                    }

                    if (title.isEmpty() || artist.isEmpty() || album.isEmpty() || artBytes == null || durationMs <= 0L) {
                        val mmr = MediaMetadataRetriever()
                        try {
                            mmr.setDataSource(path)
                            if (title.isEmpty()) {
                                title = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)?.trim() ?: ""
                            }
                            if (artist.isEmpty()) {
                                artist = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST)?.trim() ?: ""
                            }
                            if (album.isEmpty()) {
                                album = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM)?.trim() ?: ""
                            }
                            if (durationMs <= 0L) {
                                durationMs = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                            }
                            if (artBytes == null || artBytes.isEmpty()) {
                                artBytes = mmr.embeddedPicture
                            }
                        } catch (_: Throwable) {
                        } finally {
                            try { mmr.release() } catch (_: Throwable) {}
                        }
                    }

                    var albumArtPath = ""
                    if (artBytes != null && artBytes.isNotEmpty()) {
                        val artFile = File(artFolder, "embedded_art_${path.hashCode()}.jpg")
                        artFile.writeBytes(artBytes)
                        albumArtPath = artFile.absolutePath
                    }

                    if (title.isNotEmpty() || artist.isNotEmpty() || album.isNotEmpty() || albumArtPath.isNotEmpty() || durationMs > 0L) {
                        out.add(
                            mapOf(
                                "filePath" to path,
                                "title" to title,
                                "artist" to artist,
                                "album" to album,
                                "albumArt" to albumArtPath,
                                "durationMs" to durationMs
                            )
                        )
                    }
                } catch (_: Throwable) {
                    // Skip unreadable files cleanly
                }
            }
            mainHandler.post { result.success(out) }
        }
    }

    private fun handleRequestWritePermission(
        filePaths: List<String>,
        result: MethodChannel.Result
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || filePaths.isEmpty()) {
            result.success(true)
            return
        }
        tagExecutor.execute {
            try {
                val uris = filePaths
                    .filter { path ->
                        val f = File(path)
                        f.exists() && !f.canWrite()
                    }
                    .mapNotNull { findAudioMediaUri(it) }
                    .distinct()
                if (uris.isEmpty()) {
                    mainHandler.post { result.success(true) }
                    return@execute
                }
                mainHandler.post {
                    try {
                        pendingBatchResult?.success(false)
                        pendingBatchResult = result
                        val pi = MediaStore.createWriteRequest(contentResolver, uris)
                        startIntentSenderForResult(
                            pi.intentSender,
                            BATCH_WRITE_REQUEST_CODE,
                            null,
                            0,
                            0,
                            0
                        )
                    } catch (_: Throwable) {
                        pendingBatchResult = null
                        result.success(false)
                    }
                }
            } catch (t: Throwable) {
                Log.e("VoxelTagWriter", "Failed to request batch write permission", t)
                mainHandler.post { result.success(false) }
            }
        }
    }

    private fun handleWriteTags(
        filePath: String,
        title: String,
        artist: String,
        album: String,
        artworkPath: String?,
        result: MethodChannel.Result
    ) {
        if (filePath.isEmpty()) {
            result.success(false)
            return
        }
        val sourceFile = File(filePath)
        if (!sourceFile.exists()) {
            result.success(false)
            return
        }

        tagExecutor.execute {
            try {
                val ext = sourceFile.extension.ifEmpty { "mp3" }
                val tempFile = File.createTempFile("voxel_tag_", ".$ext", cacheDir)
                sourceFile.copyTo(tempFile, overwrite = true)

                var targetTempFile = tempFile
                var audioFile = try {
                    AudioFileIO.read(targetTempFile)
                } catch (firstErr: Throwable) {
                    val detectedExt = detectAudioExtension(targetTempFile)
                    if (detectedExt != null && !detectedExt.equals(ext, ignoreCase = true)) {
                        val renamed = File.createTempFile("voxel_tag_", ".$detectedExt", cacheDir)
                        targetTempFile.copyTo(renamed, overwrite = true)
                        targetTempFile.delete()
                        targetTempFile = renamed
                        AudioFileIO.read(targetTempFile)
                    } else {
                        throw firstErr
                    }
                }
                if (audioFile is MP3File) {
                    // Remove stale ID3v1 tag so readers always use the updated ID3v2 tag
                    audioFile.setID3v1Tag(null)
                }
                val tag = audioFile.tagOrCreateAndSetDefault
                if (title.isNotEmpty()) {
                    tag.deleteField(FieldKey.TITLE)
                    tag.setField(FieldKey.TITLE, title)
                }
                if (artist.isNotEmpty()) {
                    tag.deleteField(FieldKey.ARTIST)
                    tag.setField(FieldKey.ARTIST, artist)
                    tag.deleteField(FieldKey.ALBUM_ARTIST)
                    tag.setField(FieldKey.ALBUM_ARTIST, artist)
                }
                tag.deleteField(FieldKey.ALBUM)
                if (album.isNotEmpty()) {
                    tag.setField(FieldKey.ALBUM, album)
                }

                if (!artworkPath.isNullOrEmpty()) {
                    try {
                        val artFile = File(artworkPath)
                        if (artFile.exists() && artFile.length() > 0) {
                            tag.deleteArtworkField()
                            val artwork = ArtworkFactory.createArtworkFromFile(artFile)
                            tag.setField(artwork)
                        }
                    } catch (artErr: Throwable) {
                        Log.w("VoxelTagWriter", "Skipping artwork for $filePath: ${artErr.message}")
                    }
                }
                audioFile.commit()

                if (sourceFile.canWrite()) {
                    targetTempFile.copyTo(sourceFile, overwrite = true)
                    targetTempFile.delete()
                    scanFileSync(filePath)
                    mainHandler.post { result.success(true) }
                    return@execute
                }

                // Android 11+ Scoped Storage path: use MediaStore write request
                val mediaUri = findAudioMediaUri(filePath)
                if (mediaUri == null) {
                    targetTempFile.delete()
                    mainHandler.post { result.success(false) }
                    return@execute
                }

                try {
                    writeTempToMediaUri(targetTempFile, mediaUri, filePath)
                    mainHandler.post { result.success(true) }
                } catch (sec: SecurityException) {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        mainHandler.post {
                            pendingResult?.success(false)
                            pendingTempFile?.delete()
                            pendingResult = result
                            pendingTempFile = targetTempFile
                            pendingMediaUri = mediaUri
                            pendingFilePath = filePath
                            val pi = MediaStore.createWriteRequest(
                                contentResolver,
                                listOf(mediaUri)
                            )
                            startIntentSenderForResult(
                                pi.intentSender,
                                WRITE_REQUEST_CODE,
                                null,
                                0,
                                0,
                                0
                            )
                        }
                    } else {
                        targetTempFile.delete()
                        mainHandler.post { result.success(false) }
                    }
                }
            } catch (t: Throwable) {
                Log.e("VoxelTagWriter", "Failed to request batch write permission", t)
                mainHandler.post { result.success(false) }
            }
        }
    }

    private fun detectAudioExtension(file: File): String? {
        return try {
            val header = ByteArray(12)
            val read = file.inputStream().use { it.read(header) }
            if (read < 4) return null
            if (header[0] == 'I'.code.toByte() && header[1] == 'D'.code.toByte() && header[2] == '3'.code.toByte()) {
                return "mp3"
            }
            if (read >= 8 && header[4] == 'f'.code.toByte() && header[5] == 't'.code.toByte() && header[6] == 'y'.code.toByte() && header[7] == 'p'.code.toByte()) {
                return "m4a"
            }
            if (header[0] == 'f'.code.toByte() && header[1] == 'L'.code.toByte() && header[2] == 'a'.code.toByte() && header[3] == 'C'.code.toByte()) {
                return "flac"
            }
            if (header[0] == 'O'.code.toByte() && header[1] == 'g'.code.toByte() && header[2] == 'g'.code.toByte() && header[3] == 'S'.code.toByte()) {
                return "ogg"
            }
            if (header[0] == 'R'.code.toByte() && header[1] == 'I'.code.toByte() && header[2] == 'F'.code.toByte() && header[3] == 'F'.code.toByte()) {
                return "wav"
            }
            null
        } catch (_: Throwable) {
            null
        }
    }

    private fun writeTempToMediaUri(tempFile: File, mediaUri: Uri, filePath: String) {
        var wroteWithPfd = false
        try {
            val pfd = contentResolver.openFileDescriptor(mediaUri, "rw")
            if (pfd != null) {
                pfd.use { descriptor ->
                    java.io.FileOutputStream(descriptor.fileDescriptor).use { out ->
                        out.channel.truncate(0)
                        tempFile.inputStream().use { input ->
                            input.copyTo(out)
                        }
                        out.flush()
                    }
                }
                wroteWithPfd = true
            }
        } catch (sec: SecurityException) {
            throw sec
        } catch (err: Throwable) {
            Log.w("VoxelTagWriter", "PFD rw failed for $mediaUri, trying stream: ${err.message}")
        }

        if (!wroteWithPfd) {
            contentResolver.openOutputStream(mediaUri, "w")?.use { out ->
                tempFile.inputStream().use { input ->
                    input.copyTo(out)
                }
                out.flush()
            } ?: throw IllegalStateException("Cannot open output stream for $mediaUri")
        }
        tempFile.delete()
        scanFileSync(filePath)
    }

    private fun scanFileSync(filePath: String) {
        val latch = CountDownLatch(1)
        try {
            MediaScannerConnection.scanFile(
                applicationContext,
                arrayOf(filePath),
                null
            ) { _, _ -> latch.countDown() }
            latch.await(3, TimeUnit.SECONDS)
        } catch (_: Throwable) {
            // Best-effort MediaStore refresh
        }
    }

    private fun findAudioMediaUri(filePath: String): Uri? {
        val projection = arrayOf(MediaStore.Audio.Media._ID)
        val selection = "${MediaStore.Audio.Media.DATA} = ?"
        contentResolver.query(
            MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
            projection,
            selection,
            arrayOf(filePath),
            null
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val id = cursor.getLong(cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID))
                return ContentUris.withAppendedId(
                    MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                    id
                )
            }
        }
        return null
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == BATCH_WRITE_REQUEST_CODE) {
            val res = pendingBatchResult
            pendingBatchResult = null
            res?.success(resultCode == Activity.RESULT_OK)
            return
        }
        if (requestCode == WRITE_REQUEST_CODE) {
            val res = pendingResult
            val temp = pendingTempFile
            val uri = pendingMediaUri
            val path = pendingFilePath
            pendingResult = null
            pendingTempFile = null
            pendingMediaUri = null
            pendingFilePath = null

            if (resultCode == Activity.RESULT_OK && res != null && temp != null && uri != null && path != null) {
                tagExecutor.execute {
                    try {
                        writeTempToMediaUri(temp, uri, path)
                        mainHandler.post { res.success(true) }
                    } catch (_: Throwable) {
                        temp.delete()
                        mainHandler.post { res.success(false) }
                    }
                }
            } else {
                temp?.delete()
                res?.success(false)
            }
        }
    }
}
