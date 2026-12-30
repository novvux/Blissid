@file:OptIn(UnstableApi::class)

package org.sunsetware.phocid.data

import android.os.Bundle
import androidx.annotation.OptIn
import androidx.compose.runtime.Immutable
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.Timeline
import androidx.media3.common.util.UnstableApi
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlinx.serialization.Serializable
import org.sunsetware.phocid.FILE_PATH_KEY
import org.sunsetware.phocid.ROOT_MEDIA_ID
import org.sunsetware.phocid.UNSHUFFLED_INDEX_KEY
import org.sunsetware.phocid.URI_KEY
import org.sunsetware.phocid.globals.Strings
import org.sunsetware.phocid.ui.views.library.LibraryScreenTabType
import org.sunsetware.phocid.utils.Random

@Serializable
@Immutable
data class PlayerState(
    /** To restore the unshuffled play queue: `(0..<length).map { actualPlayQueue[it] }` */
    val unshuffledPlayQueueMapping: List<Int>? = null,
    val actualPlayQueue: List<Long> = emptyList(),
    val currentIndex: Int = 0,
    val currentPosition: Long = 0,
    val shuffle: Boolean = false,
    val repeat: Int = Player.REPEAT_MODE_OFF,
    val speed: Float = 1f,
    val pitch: Float = 1f,
)

@Immutable data class PlayerTransientState(val version: Long = -1, val isPlaying: Boolean = false)

/**
 * Captures the main-thread-owned player fields plus the immutable [Timeline] reference, so the
 * O(queue length) timeline walk in [PlayerStateSnapshot.resolve] can run off the main thread.
 */
fun Player.capturePlayerStateSnapshot(): PlayerStateSnapshot {
    return PlayerStateSnapshot(
        timeline = currentTimeline,
        currentMediaItemIndex = currentMediaItemIndex,
        currentPosition = if (isPlaying) 0 else currentPosition,
        shuffleModeEnabled = shuffleModeEnabled,
        repeatMode = repeatMode,
        speed = playbackParameters.speed,
        pitch = playbackParameters.pitch,
    )
}

/**
 * A main-thread snapshot of the player state. [resolve] only reads the immutable [Timeline], so it
 * is safe to call from a background thread. This method should work even if values of
 * [UNSHUFFLED_INDEX_KEY] are discontinuous.
 */
class PlayerStateSnapshot(
    private val timeline: Timeline,
    private val currentMediaItemIndex: Int,
    private val currentPosition: Long,
    private val shuffleModeEnabled: Boolean,
    private val repeatMode: Int,
    private val speed: Float,
    private val pitch: Float,
) {
    fun resolve(): PlayerState {
        val count = timeline.windowCount
        val window = Timeline.Window()
        val actualPlayQueue = ArrayList<Long>(count)
        val unshuffledPlayQueue =
            if (shuffleModeEnabled) ArrayList<Pair<Int, Int>>(count) else null
        for (index in 0..<count) {
            val mediaItem = timeline.getWindow(index, window).mediaItem
            actualPlayQueue.add(mediaItem.mediaId.toLong())
            if (unshuffledPlayQueue != null) {
                mediaItem.getUnshuffledIndex()?.let { unshuffledPlayQueue.add(index to it) }
            }
        }
        return PlayerState(
            unshuffledPlayQueue?.sortedBy { it.second }?.map { it.first },
            actualPlayQueue,
            currentMediaItemIndex,
            currentPosition,
            shuffleModeEnabled,
            repeatMode,
            speed,
            pitch,
        )
    }
}

fun Player.restorePlayerState(state: PlayerState, unfilteredTrackIndex: UnfilteredTrackIndex) {
    // Shuffle must be set before items or items will be shuffled again
    shuffleModeEnabled = state.shuffle
    val unshuffledIndices =
        state.unshuffledPlayQueueMapping?.let { mapping ->
            // Invert the (actualIndex -> unshuffledIndex) mapping once instead of doing an O(n)
            // indexOf lookup per queue item.
            val inverse = IntArray(state.actualPlayQueue.size) { -1 }
            for (unshuffledIndex in mapping.indices) {
                val actualIndex = mapping[unshuffledIndex]
                if (actualIndex in inverse.indices) inverse[actualIndex] = unshuffledIndex
            }
            inverse
        }
    setMediaItems(
        state.actualPlayQueue.mapIndexedNotNull { index, id ->
            unfilteredTrackIndex.tracks[id]?.getMediaItem(
                unshuffledIndices?.getOrNull(index)?.takeIf { it >= 0 },
            )
        },
    )
    seekTo(state.currentIndex, state.currentPosition)
    repeatMode = state.repeat
    playbackParameters = PlaybackParameters(state.speed, state.pitch)
}

private val transientStateVersion = AtomicLong(0)

fun Player.captureTransientState(): PlayerTransientState {
    return PlayerTransientState(
        transientStateVersion.getAndIncrement(),
        playWhenReady && playbackState != Player.STATE_ENDED,
    )
}

fun transformOnSetTracks(
    shuffle: Boolean,
    mediaItems: List<MediaItem>,
    index: Int?,
): Pair<List<MediaItem>, Int> {
    if (!shuffle) {
        return mediaItems.map {
            // Rebuilding every item would allocate a new Bundle for the whole queue even when
            // there is no shuffle index to clear.
            if (it.mediaMetadata.extras?.containsKey(UNSHUFFLED_INDEX_KEY) == true) {
                it.setUnshuffledIndex(null)
            } else {
                it
            }
        } to (index ?: 0)
    } else {
        val shuffledIndices =
            if (index != null) {
                listOf(index) + mediaItems.indices.filter { it != index }.shuffled(Random)
            } else {
                mediaItems.indices.shuffled(Random)
            }
        return shuffledIndices.map { i -> mediaItems[i].setUnshuffledIndex(i) } to 0
    }
}

fun transformOnAddTracks(state: PlayerState, mediaItems: List<MediaItem>): List<MediaItem> {
    val firstIndex = state.actualPlayQueue.size
    return mediaItems.mapIndexed { i, mediaItem ->
        mediaItem.setUnshuffledIndex(if (!state.shuffle) null else firstIndex + i)
    }
}

fun transformMediaSessionCallbackItems(
    preferences: Preferences,
    libraryIndex: LibraryIndex,
    playlists: Map<UUID, RealizedPlaylist>,
    /** These only contain valid [MediaItem.mediaId]s; all other fields are null */
    mediaItems: List<MediaItem>,
): List<MediaItem> {
    var items = mediaItems.mapNotNull {
        val trackId = it.mediaId.toLongOrNull()
        if (trackId != null) libraryIndex.tracks[it.mediaId.toLongOrNull()]?.getMediaItem(null)
        else it
    }
    while (items.any { it.mediaId.firstOrNull()?.isDigit() == false }) {
        items = items.flatMap {
            if (it.mediaMetadata.mediaType != MediaMetadata.MEDIA_TYPE_MUSIC) {
                getChildMediaItems(preferences, libraryIndex, playlists, it.mediaId) ?: emptyList()
            } else {
                listOf(it)
            }
        }
    }

    return items
}

/**
 * Minimal item for controller-to-session calls. The session rebuilds full items from the library
 * index in [transformMediaSessionCallbackItems], so sending metadata from the controller would
 * only duplicate work and IPC payload.
 */
fun Track.getMediaItemIdOnly(): MediaItem {
    return MediaItem.Builder().setMediaId(id.toString()).build()
}

fun Track.getMediaItem(unshuffledIndex: Int?): MediaItem {
    val unshuffledMediaItem =
        MediaItem.Builder()
            .setUri(uri)
            .setMediaId(id.toString())
            .setMediaMetadata(
                MediaMetadata.Builder()
                    .setMediaType(MediaMetadata.MEDIA_TYPE_MUSIC)
                    .setIsBrowsable(false)
                    .setIsPlayable(true)
                    .setTitle(displayTitle)
                    .setArtist(displayArtist)
                    .setAlbumTitle(album)
                    .setAlbumArtist(displayAlbumArtist)
                    .setGenre(displayGenre)
                    .setRecordingYear(year)
                    .setTrackNumber(trackNumber)
                    .setDiscNumber(discNumber)
                    .setExtras(
                        Bundle().apply {
                            putString(URI_KEY, uri.toString())
                            putString(FILE_PATH_KEY, path)
                        }
                    )
                    .build(),
            )
            .build()

    return if (unshuffledIndex == null) unshuffledMediaItem
    else unshuffledMediaItem.setUnshuffledIndex(unshuffledIndex)
}

private val tabLookup = LibraryScreenTabType.entries.associateBy { it.mediaId }

/**
 * All non-track [MediaItem.mediaId]s are in the format of `type:path`. Types are defined in
 * [LibraryScreenTabType.mediaId]).
 */
fun getChildMediaItems(
    preferences: Preferences,
    libraryIndex: LibraryIndex,
    playlists: Map<UUID, RealizedPlaylist>,
    parentId: String,
): List<MediaItem>? {
    val segments = parentId.split(':', limit = 2)
    val type = tabLookup[segments[0]]
    val path = segments.getOrNull(1)
    when {
        parentId == ROOT_MEDIA_ID ->
            return preferences.tabs.map {
                MediaItem.Builder()
                    .setMediaId(it.type.mediaId)
                    .setMediaMetadata(
                        MediaMetadata.Builder()
                            .setMediaType(it.type.mediaType)
                            .setIsBrowsable(true)
                            .setIsPlayable(false)
                            .setTitle(Strings[it.type.stringId])
                            .build(),
                    )
                    .build()
            }
        type != null -> {
            val tabSettings = preferences.tabSettings[type]!!
            val collectionSettings = preferences.collectionViewSorting[type.collectionType]
            val collectionSortingKeys =
                type.collectionType?.sortingOptions[collectionSettings?.first]?.keys ?: emptyList()
            val collectionSortAscending = collectionSettings?.second != false
            when (type) {
                LibraryScreenTabType.TRACKS -> {
                    return libraryIndex.tracks.values
                        .sorted(
                            preferences.sortCollator,
                            tabSettings.sortingKeys,
                            tabSettings.sortAscending,
                        )
                        .map { it.getMediaItem(null) }
                }
                LibraryScreenTabType.ALBUMS -> {
                    return if (path == null)
                        libraryIndex.albums.values
                            .sorted(
                                preferences.sortCollator,
                                tabSettings.sortingKeys,
                                tabSettings.sortAscending,
                            )
                            .map {
                                MediaItem.Builder()
                                    .setMediaId("${type.mediaId}:${it.albumKey}")
                                    .setMediaMetadata(
                                        MediaMetadata.Builder()
                                            .setMediaType(MediaMetadata.MEDIA_TYPE_ALBUM)
                                            .setIsBrowsable(true)
                                            .setIsPlayable(true)
                                            .setTitle(it.name)
                                            .setSubtitle(it.displayAlbumArtist)
                                            .build(),
                                    )
                                    .build()
                            }
                    else
                        libraryIndex.albums[AlbumKey(path)]
                            ?.tracks
                            ?.sorted(
                                preferences.sortCollator,
                                collectionSortingKeys,
                                collectionSortAscending,
                            )
                            ?.map { it.getMediaItem(null) } ?: emptyList()
                }
                LibraryScreenTabType.ARTISTS -> {
                    return if (path == null)
                        libraryIndex.artists.values
                            .sorted(
                                preferences.sortCollator,
                                tabSettings.sortingKeys,
                                tabSettings.sortAscending,
                            )
                            .map {
                                MediaItem.Builder()
                                    .setMediaId("${type.mediaId}:${it.name}")
                                    .setMediaMetadata(
                                        MediaMetadata.Builder()
                                            .setMediaType(MediaMetadata.MEDIA_TYPE_ARTIST)
                                            .setIsBrowsable(true)
                                            .setIsPlayable(true)
                                            .setTitle(it.name)
                                            .build(),
                                    )
                                    .build()
                            }
                    else
                        libraryIndex.artists[path]
                            ?.tracks
                            ?.sorted(
                                preferences.sortCollator,
                                collectionSortingKeys,
                                collectionSortAscending,
                            )
                            ?.map { it.getMediaItem(null) } ?: emptyList()
                }
                LibraryScreenTabType.ALBUM_ARTISTS -> {
                    return if (path == null)
                        libraryIndex.albumArtists.values
                            .sorted(
                                preferences.sortCollator,
                                tabSettings.sortingKeys,
                                tabSettings.sortAscending,
                            )
                            .map {
                                MediaItem.Builder()
                                    .setMediaId("${type.mediaId}:${it.name}")
                                    .setMediaMetadata(
                                        MediaMetadata.Builder()
                                            .setMediaType(MediaMetadata.MEDIA_TYPE_ARTIST)
                                            .setIsBrowsable(true)
                                            .setIsPlayable(true)
                                            .setTitle(it.name)
                                            .build(),
                                    )
                                    .build()
                            }
                    else
                        libraryIndex.albumArtists[path]
                            ?.tracks
                            ?.sorted(
                                preferences.sortCollator,
                                collectionSortingKeys,
                                collectionSortAscending,
                            )
                            ?.map { it.getMediaItem(null) } ?: emptyList()
                }
                LibraryScreenTabType.GENRES -> {
                    return if (path == null)
                        libraryIndex.genres.values
                            .sorted(
                                preferences.sortCollator,
                                tabSettings.sortingKeys,
                                tabSettings.sortAscending,
                            )
                            .map {
                                MediaItem.Builder()
                                    .setMediaId("${type.mediaId}:${it.name}")
                                    .setMediaMetadata(
                                        MediaMetadata.Builder()
                                            .setMediaType(MediaMetadata.MEDIA_TYPE_GENRE)
                                            .setIsBrowsable(true)
                                            .setIsPlayable(true)
                                            .setTitle(it.name)
                                            .build(),
                                    )
                                    .build()
                            }
                    else
                        libraryIndex.genres[path]
                            ?.tracks
                            ?.sorted(
                                preferences.sortCollator,
                                collectionSortingKeys,
                                collectionSortAscending,
                            )
                            ?.map { it.getMediaItem(null) } ?: emptyList()
                }
                LibraryScreenTabType.PLAYLISTS -> {
                    return if (path == null)
                        playlists
                            .asIterable()
                            .sortedBy(
                                preferences.sortCollator,
                                tabSettings.sortingKeys,
                                tabSettings.sortAscending,
                            ) {
                                it.value
                            }
                            .map { (key, value) ->
                                MediaItem.Builder()
                                    .setMediaId("${type.mediaId}:${key}")
                                    .setMediaMetadata(
                                        MediaMetadata.Builder()
                                            .setMediaType(MediaMetadata.MEDIA_TYPE_PLAYLIST)
                                            .setIsBrowsable(true)
                                            .setIsPlayable(true)
                                            .setTitle(value.displayName)
                                            .build(),
                                    )
                                    .build()
                            }
                    else
                        playlists[
                                try {
                                    UUID.fromString(path)
                                } catch (_: Exception) {
                                    null
                                }]
                            ?.entries
                            ?.sortedBy(
                                preferences.sortCollator,
                                collectionSortingKeys,
                                collectionSortAscending,
                            ) {
                                it.track!!
                            }
                            ?.mapNotNull { it.track?.getMediaItem(null) } ?: emptyList()
                }
                LibraryScreenTabType.FOLDERS -> {
                    val folder =
                        libraryIndex.folders[
                                path ?: preferences.folderTabRoot ?: libraryIndex.defaultRootFolder]
                    if (folder == null) return emptyList()
                    return folder.childFolders
                        .mapNotNull { libraryIndex.folders[it] }
                        .plus(folder.childTracks)
                        .let {
                            if (path == null)
                                it.sorted(
                                    preferences.sortCollator,
                                    tabSettings.sortingKeys,
                                    tabSettings.sortAscending,
                                )
                            else
                                it.sorted(
                                    preferences.sortCollator,
                                    collectionSortingKeys,
                                    collectionSortAscending,
                                )
                        }
                        .map {
                            if (it is Folder) {
                                MediaItem.Builder()
                                    .setMediaId("${type.mediaId}:${it.path}")
                                    .setMediaMetadata(
                                        MediaMetadata.Builder()
                                            .setMediaType(MediaMetadata.MEDIA_TYPE_FOLDER_MIXED)
                                            .setIsBrowsable(true)
                                            .setIsPlayable(true)
                                            .setTitle(it.fileName)
                                            .build(),
                                    )
                                    .build()
                            } else if (it is Track) {
                                it.getMediaItem(null)
                            } else {
                                throw Error()
                            }
                        }
                }
            }
        }
        else -> return null
    }
}

fun MediaItem.getUnshuffledIndex(): Int? {
    return mediaMetadata.extras?.getInt(UNSHUFFLED_INDEX_KEY, -1)?.takeIf { it >= 0 }
}

fun MediaItem.setUnshuffledIndex(unshuffledIndex: Int?): MediaItem {
    return buildUpon()
        .setMediaMetadata(
            mediaMetadata
                .buildUpon()
                .setExtras(
                    (mediaMetadata.extras?.clone() as Bundle? ?: Bundle()).apply {
                        putInt(UNSHUFFLED_INDEX_KEY, unshuffledIndex ?: -1)
                    },
                )
                .build(),
        )
        .build()
}

@Immutable
@Serializable
data class PlayerTimerSettings(
    val duration: Duration = 10.minutes,
    val finishLastTrack: Boolean = true,
)
