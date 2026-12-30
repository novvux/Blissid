package org.sunsetware.phocid.service

import android.content.Context
import android.util.Log
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import java.io.File
import java.io.IOException

/**
 * Shared media cache for the session player and the crossfade shadow player.
 *
 * Crossfading hands off from the shadow to the session player by seeking to the shadow's position,
 * so without a shared cache the same bytes are read from storage twice on every automatic track
 * change. The cache is bounded and lives in the app's internal cache directory.
 */
@UnstableApi
class PlaybackCache(context: Context) : AutoCloseable {
    private val appContext = context.applicationContext
    private val cache: SimpleCache? = openCache(appContext)
    private val dataSourceFactory: CacheDataSource.Factory? =
        cache?.let {
            CacheDataSource.Factory()
                .setCache(it)
                .setUpstreamDataSourceFactory(DefaultDataSource.Factory(appContext))
                .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
        }

    fun mediaSourceFactory(): MediaSource.Factory =
        DefaultMediaSourceFactory(appContext).apply {
            dataSourceFactory?.let(::setDataSourceFactory)
        }

    override fun close() {
        cache?.release()
    }

    private companion object {
        const val TAG = "Phocid"
        const val CACHE_SIZE_BYTES = 64L * 1024 * 1024

        fun cacheDir(context: Context): File = File(context.cacheDir, "playback_cache")

        fun openCache(context: Context): SimpleCache? =
            try {
                SimpleCache(cacheDir(context), LeastRecentlyUsedCacheEvictor(CACHE_SIZE_BYTES))
            } catch (ex: IllegalStateException) {
                // Another live SimpleCache owns this folder; do not wipe it, just play uncached.
                Log.w(TAG, "Playback cache is already in use; continuing without cache", ex)
                null
            } catch (_: IOException) {
                // A corrupt index left behind by a killed process can prevent opening the cache;
                // wipe it once and retry.
                cacheDir(context).deleteRecursively()
                try {
                    SimpleCache(cacheDir(context), LeastRecentlyUsedCacheEvictor(CACHE_SIZE_BYTES))
                } catch (ex: Exception) {
                    Log.w(TAG, "Playback cache unavailable; continuing without cache", ex)
                    null
                }
            } catch (ex: Exception) {
                Log.w(TAG, "Playback cache unavailable; continuing without cache", ex)
                null
            }
    }
}
