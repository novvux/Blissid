package org.sunsetware.phocid.data

import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.graphics.Rect
import android.net.Uri
import android.provider.MediaStore
import android.util.Log
import android.util.Size
import android.view.WindowManager
import androidx.compose.ui.graphics.Color
import androidx.palette.graphics.Palette
import androidx.palette.graphics.Target
import coil3.SingletonImageLoader
import coil3.request.ImageRequest
import coil3.request.allowHardware
import coil3.toBitmap
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.max
import kotlin.math.min
import org.apache.commons.io.FilenameUtils
import org.jaudiotagger.audio.AudioFileIO
import org.sunsetware.omio.VORBIS_COMMENT_METADATA_BLOCK_PICTURE
import org.sunsetware.omio.decodeMetadataBlockPicture
import org.sunsetware.omio.readOpusMetadata
import org.sunsetware.phocid.utils.coerceInOrMin
import org.sunsetware.phocid.utils.roundToIntOrZero
import org.sunsetware.phocid.utils.trimAndNormalize

/** https://developer.android.com/media/platform/supported-formats#image-formats */
private val imageFileExtensionScores =
    listOf("png", "bmp", "jpg", "jpeg", "webp", "heif", "heic", "gif")
        .reversed()
        .mapIndexed { index, extension -> extension to index }
        .toMap()

/** "Folder" seems to be off-limits and can't be accessed, listed for completeness */
private val imageFileNameScores =
    listOf("cover", "folder", "artwork", "front", "album")
        .sortedDescending()
        .mapIndexed { index, name -> name to index }
        .toMap()

private val imageMimeTypes =
    setOf(
        "image/bmp",
        "image/gif",
        "image/jpeg",
        "image/png",
        "image/webp",
        "image/heic",
        "image/heif",
    )

private val cachedScreenSize = AtomicInteger(0)

enum class ArtworkSourceType {
    EMBEDDED,
    EXTERNAL,
    MEDIA_STORE,
}

data class ResolvedArtwork(
    val type: ArtworkSourceType,
    val source: String,
    val hash: Long? = null,
)

fun ArtworkSourceType.toArtworkType(): ArtworkType =
    when (this) {
        ArtworkSourceType.EMBEDDED -> ArtworkType.EMBEDDED
        ArtworkSourceType.EXTERNAL -> ArtworkType.EXTERNAL
        ArtworkSourceType.MEDIA_STORE -> ArtworkType.MEDIA_STORE
    }

fun ResolvedArtwork.toArtworkModel(id: Long, path: String): ArtworkModel =
    ArtworkModel(
        type = type.toArtworkType(),
        source = source,
        hash = hash,
        id = id,
        path = path,
    )

/** ConcurrentHashMap does not allow null values, hence this wrapper for a nullable cached hash. */
class CachedNullableHash(val hash: Long?)

data class ArtworkInfo(
    val hasArtwork: Boolean,
    val vibrantColor: Color?,
    val mutedColor: Color?,
)

class ScanCache {
    val artwork = ConcurrentHashMap<String, ArtworkInfo>()
    val folderFiles = ConcurrentHashMap<String, Array<File>>()
    val artworkHash = ConcurrentHashMap<String, CachedNullableHash>()
}

fun resolveArtworkSource(
    path: String?,
    uri: Uri,
    scanCache: ScanCache? = null,
): ResolvedArtwork {
    if (path != null) {
        // 1. Check embedded
        val embeddedHash =
            if (scanCache != null) {
                scanCache.artworkHash
                    .getOrPut(path) { CachedNullableHash(getEmbeddedArtworkHash(path)) }
                    .hash
            } else {
                getEmbeddedArtworkHash(path)
            }
        if (embeddedHash != null) {
            return ResolvedArtwork(ArtworkSourceType.EMBEDDED, path, embeddedHash)
        }

        // 2. Check external artwork file (e.g. trackName.jpg, cover.jpg, folder.jpg)
        val externalFile = findExternalArtworkFile(path, scanCache)
        if (externalFile != null) {
            return ResolvedArtwork(ArtworkSourceType.EXTERNAL, externalFile.absolutePath)
        }
    }

    // 3. Fallback to MediaStore
    return ResolvedArtwork(ArtworkSourceType.MEDIA_STORE, uri.toString())
}

private fun findExternalArtworkFile(path: String?, scanCache: ScanCache? = null): File? {
    return rankExternalArtworkFiles(path, scanCache).firstOrNull()
}

private fun rankExternalArtworkFiles(path: String?, scanCache: ScanCache? = null): List<File> {
    if (path == null) return emptyList()

    val trackName = FilenameUtils.getBaseName(path)
    val directoryName = FilenameUtils.getName(FilenameUtils.getPathNoEndSeparator(path))
    val folderPath = FilenameUtils.getPath(path)
    val files = folderFiles(folderPath, scanCache)

    return files
        .mapNotNull { file -> scoreExternalArtworkFile(file, trackName, directoryName) }
        .sortedByDescending { it.second }
        .map { it.first }
}

private fun folderFiles(folderPath: String, scanCache: ScanCache?): Array<File> {
    if (scanCache != null) {
        return scanCache.folderFiles.getOrPut(folderPath) { listFolderFiles(folderPath) }
    }
    return listFolderFiles(folderPath)
}

private fun listFolderFiles(folderPath: String): Array<File> {
    return try {
        File(folderPath).listFiles() ?: emptyArray()
    } catch (_: Exception) {
        emptyArray()
    }
}

private fun scoreExternalArtworkFile(
    file: File,
    trackName: String,
    directoryName: String,
): Pair<File, Int>? {
    val name = file.nameWithoutExtension
    val extensionScore = imageFileExtensionScores[file.extension.lowercase()] ?: return null
    val nameScore =
        when {
            name.equals(trackName, true) -> 999
            name.equals(directoryName, true) -> 998
            else -> imageFileNameScores[name.lowercase()] ?: return null
        }
    return file to (nameScore * 1000 + extensionScore)
}

fun loadArtwork(
    context: Context,
    uri: Uri,
    path: String?,
    highRes: Boolean = false,
    sizeLimit: Int? = null,
    crop: Boolean = false,
    allowHardware: Boolean = true,
): Bitmap? {
    val forcedSizeLimit =
        sizeLimit
            ?: cachedScreenSize.get().takeIf { it > 0 }
            ?: run {
                val screenSize =
                    (context.getSystemService(Context.WINDOW_SERVICE) as WindowManager)
                        .maximumWindowMetrics
                        .bounds
                val limit = min(screenSize.width(), screenSize.height()).coerceAtLeast(256)
                cachedScreenSize.set(limit)
                limit
            }

    return if (highRes) {
        loadWithLibrary(path, forcedSizeLimit, crop, allowHardware)
            ?: loadExternal(path, forcedSizeLimit, crop, allowHardware)
            ?: loadWithContentResolver(context, uri, forcedSizeLimit, crop)
    } else {
        loadWithContentResolver(context, uri, forcedSizeLimit, crop)
            ?: loadExternal(path, forcedSizeLimit, crop, allowHardware)
    }
}

fun loadArtwork(
    context: Context,
    id: Long,
    path: String?,
    highRes: Boolean = false,
    sizeLimit: Int? = null,
    crop: Boolean = false,
    allowHardware: Boolean = true,
): Bitmap? {
    return loadArtwork(
        context,
        ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id),
        path,
        highRes,
        sizeLimit,
        crop,
        allowHardware,
    )
}

fun getEmbeddedArtworkHash(path: String?): Long? {
    return readEmbeddedArtworkData(path)?.contentHashCode()?.toLong()
}

private fun readEmbeddedArtworkData(path: String?): ByteArray? {
    if (path == null) return null
    return try {
        val extension = FilenameUtils.getExtension(path).lowercase()
        if (extension == "opus" || extension == "ogg") {
            try {
                val metadata =
                    FileInputStream(File(path)).buffered().use { stream ->
                        readOpusMetadata(stream, false)
                    }
                val opusArtwork =
                    metadata.userComments[VORBIS_COMMENT_METADATA_BLOCK_PICTURE]
                        ?.firstNotNullOfOrNull { block ->
                            decodeMetadataBlockPicture(block)?.takeIf {
                                imageMimeTypes.contains(it.mimeType.trimAndNormalize())
                            }
                        }
                        ?.data
                opusArtwork ?: AudioFileIO.read(File(path)).tag.firstArtwork?.binaryData
            } catch (_: Exception) {
                AudioFileIO.read(File(path)).tag.firstArtwork?.binaryData
            }
        } else {
            AudioFileIO.read(File(path)).tag.firstArtwork?.binaryData
        }
    } catch (_: Exception) {
        null
    }
}

private fun loadWithLibrary(
    path: String?,
    sizeLimit: Int?,
    crop: Boolean,
    allowHardware: Boolean = true,
): Bitmap? {
    val data = readEmbeddedArtworkData(path) ?: return null
    return decodeBitmap(
        data.let(ByteBuffer::wrap).let(ImageDecoder::createSource),
        sizeLimit,
        crop,
        allowHardware,
    )
}

private fun loadWithContentResolver(
    context: Context,
    uri: Uri,
    sizeLimit: Int,
    crop: Boolean,
): Bitmap? {
    return try {
        context.contentResolver.loadThumbnail(uri, Size(sizeLimit, sizeLimit), null).let {
            // TODO: expand loadThumbnail() and crop inside decoder
            if (crop && it.width != it.height) {
                val shortestSide = min(it.width, it.height)
                val x = (it.width - shortestSide) / 2
                val y = (it.height - shortestSide) / 2
                Bitmap.createBitmap(it, x, y, shortestSide, shortestSide)
            } else {
                it
            }
        }
    } catch (_: Exception) {
        null
    }
}

private fun loadExternal(
    path: String?,
    sizeLimit: Int?,
    crop: Boolean,
    allowHardware: Boolean = true,
): Bitmap? {
    return rankExternalArtworkFiles(path).firstNotNullOfOrNull { file ->
        decodeBitmap(ImageDecoder.createSource(file), sizeLimit, crop, allowHardware)
    }
}

suspend fun resolveTrackArtwork(
    context: Context,
    id: Long,
    path: String,
    uri: Uri,
    disableColorExtraction: Boolean,
    scanCache: ScanCache,
): ResolvedTrackArtwork {
    val resolvedArtwork = resolveArtworkSource(path, uri, scanCache)
    val cacheKey =
        when (resolvedArtwork.type) {
            ArtworkSourceType.EMBEDDED -> resolvedArtwork.hash?.let { "hash_$it" }
            ArtworkSourceType.EXTERNAL -> resolvedArtwork.source
            ArtworkSourceType.MEDIA_STORE -> null
        }
    val artworkInfo =
        cacheKey?.let { scanCache.artwork[it] }
            ?: loadArtworkInfo(context, id, path, resolvedArtwork, disableColorExtraction).also {
                if (cacheKey != null) scanCache.artwork[cacheKey] = it
            }
    if (!artworkInfo.hasArtwork) return ResolvedTrackArtwork(hasArtwork = false)
    return ResolvedTrackArtwork(
        hasArtwork = true,
        artworkType = resolvedArtwork.type.toArtworkType(),
        sourcePath = resolvedArtwork.source,
        hash = resolvedArtwork.hash,
        vibrantColor = artworkInfo.vibrantColor,
        mutedColor = artworkInfo.mutedColor,
    )
}

data class ResolvedTrackArtwork(
    val hasArtwork: Boolean,
    val artworkType: ArtworkType = ArtworkType.NONE,
    val sourcePath: String? = null,
    val hash: Long? = null,
    val vibrantColor: Color? = null,
    val mutedColor: Color? = null,
)

private suspend fun loadArtworkInfo(
    context: Context,
    id: Long,
    path: String,
    resolvedArtwork: ResolvedArtwork,
    disableColorExtraction: Boolean,
): ArtworkInfo {
    return try {
        val request =
            ImageRequest.Builder(context)
                .data(resolvedArtwork.toArtworkModel(id, path))
                .size(64, 64)
                .allowHardware(false)
                .build()
        val bitmap =
            SingletonImageLoader.get(context).execute(request).image?.toBitmap()
                ?: return ArtworkInfo(hasArtwork = false, vibrantColor = null, mutedColor = null)
        if (disableColorExtraction) {
            return ArtworkInfo(hasArtwork = true, vibrantColor = null, mutedColor = null)
        }
        val softwareBitmap =
            if (bitmap.config == Bitmap.Config.HARDWARE) {
                bitmap.copy(Bitmap.Config.ARGB_8888, false)
            } else {
                bitmap
            }
        val palette =
            Palette.from(softwareBitmap)
                .clearTargets()
                .apply {
                    addTarget(Target.VIBRANT)
                    addTarget(Target.MUTED)
                }
                .generate()
        ArtworkInfo(
            hasArtwork = true,
            vibrantColor = palette.getSwatchForTarget(Target.VIBRANT)?.rgb?.let { Color(it) },
            mutedColor = palette.getSwatchForTarget(Target.MUTED)?.rgb?.let { Color(it) },
        )
    } catch (ex: Exception) {
        Log.e("Phocid", "Error loading artwork for $path", ex)
        ArtworkInfo(hasArtwork = false, vibrantColor = null, mutedColor = null)
    }
}

private fun decodeBitmap(
    source: ImageDecoder.Source,
    sizeLimit: Int?,
    crop: Boolean,
    allowHardware: Boolean = true,
): Bitmap? {
    return try {
        ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator =
                if (allowHardware) ImageDecoder.ALLOCATOR_DEFAULT
                else ImageDecoder.ALLOCATOR_SOFTWARE

            val resizeFactor =
                sizeLimit?.toFloat()?.div(max(info.size.width, info.size.height))?.takeIf {
                    it.isFinite() && it > 0 && it < 1
                } ?: 1f
            val finalWidth =
                (resizeFactor * info.size.width)
                    .roundToIntOrZero()
                    .coerceInOrMin(1, info.size.width)
            val finalHeight =
                (resizeFactor * info.size.height)
                    .roundToIntOrZero()
                    .coerceInOrMin(1, info.size.height)

            if (resizeFactor != 1f) {
                decoder.setTargetSize(finalWidth, finalHeight)
            }
            if (crop && finalWidth != finalHeight) {
                val shortestSide = min(finalWidth, finalHeight)
                val x = (finalWidth - shortestSide) / 2
                val y = (finalHeight - shortestSide) / 2
                decoder.crop = Rect(x, y, x + shortestSide, y + shortestSide)
            }
        }
    } catch (ex: Exception) {
        Log.e("Phocid", "Can't decode bitmap", ex)
        null
    }
}
