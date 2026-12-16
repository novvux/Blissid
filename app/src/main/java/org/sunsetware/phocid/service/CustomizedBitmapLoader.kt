package org.sunsetware.phocid.service

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.util.LruCache
import androidx.core.net.toUri
import androidx.media3.common.C
import androidx.media3.common.MediaMetadata
import androidx.media3.common.util.BitmapLoader
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.datasource.BitmapUtil
import androidx.media3.datasource.DataSourceUtil
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import com.google.common.base.Supplier
import com.google.common.base.Suppliers
import com.google.common.util.concurrent.ListenableFuture
import com.google.common.util.concurrent.ListeningExecutorService
import com.google.common.util.concurrent.MoreExecutors
import java.util.concurrent.Executors
import org.sunsetware.phocid.FILE_PATH_KEY
import org.sunsetware.phocid.URI_KEY
import org.sunsetware.phocid.data.loadArtwork

private const val NOTIFICATION_ARTWORK_SIZE_PX = 512

@UnstableApi
class CustomizedBitmapLoader(private val context: Context) : BitmapLoader {
    private val listeningExecutorService = requireNotNull(DefaultExecutorService.get())
    private val dataSourceFactory = DefaultDataSource.Factory(context)

    // All tracks in an album folder share the same artwork. Keep a few decoded bitmaps so the
    // notification doesn't re-parse each Opus file and re-decode a screen-sized image per track.
    private val artworkCache = LruCache<String, Bitmap>(4)

    override fun supportsMimeType(mimeType: String): Boolean {
        return Util.isBitmapFactorySupportedMimeType(mimeType)
    }

    override fun decodeBitmap(data: ByteArray): ListenableFuture<Bitmap> {
        return listeningExecutorService.submit<Bitmap> {
            BitmapUtil.decode(data, data.size, null, C.LENGTH_UNSET)
        }
    }

    override fun loadBitmap(uri: Uri): ListenableFuture<Bitmap> {
        return listeningExecutorService.submit<Bitmap> {
            val dataSource = dataSourceFactory.createDataSource()
            try {
                val dataSpec = DataSpec(uri)
                dataSource.open(dataSpec)
                val readData = DataSourceUtil.readToEnd(dataSource)
                BitmapUtil.decode(readData, readData.size, null, C.LENGTH_UNSET)
            } finally {
                dataSource.close()
            }
        }
    }

    override fun loadBitmapFromMetadata(metadata: MediaMetadata): ListenableFuture<Bitmap>? {
        val path = metadata.extras?.getString(FILE_PATH_KEY)
        val uri = metadata.extras?.getString(URI_KEY)?.toUri()
        return if (uri != null)
            listeningExecutorService.submit<Bitmap> {
                val cacheKey = "${path?.substringBeforeLast('/') ?: uri}|$NOTIFICATION_ARTWORK_SIZE_PX"
                artworkCache.get(cacheKey)
                    ?: loadArtwork(context, uri, path, true, NOTIFICATION_ARTWORK_SIZE_PX)
                        .also { if (it != null) artworkCache.put(cacheKey, it) }
                        .let(::requireNotNull)
            }
        else {
            null
        }
    }
}

private val DefaultExecutorService =
    Suppliers.memoize<ListeningExecutorService?>(
        Supplier { MoreExecutors.listeningDecorator(Executors.newSingleThreadExecutor()) },
    )
