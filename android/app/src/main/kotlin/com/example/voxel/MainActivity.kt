package com.example.voxel

import android.app.Activity
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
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
                    else -> result.notImplemented()
                }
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
