package org.sunsetware.phocid.data

import kotlinx.serialization.Serializable

private const val LISTENING_HISTORY_MAX_ENTRIES = 10_000

/** Local playback statistics used to personalize recommendation seeds and ranking. */
@Serializable
data class TrackListeningStats(
    val playCount: Int = 0,
    val skipCount: Int = 0,
    val lastPlayedAt: Long = 0L,
    val lastSkippedAt: Long = 0L,
)

/**
 * Lightweight local listening history. Kept deliberately small: it only tracks completed plays and
 * early skips, which is enough to bias Daily mix seeds and reranking without needing a full session
 * log.
 */
@Serializable
data class ListeningHistory(
    val entries: Map<Long, TrackListeningStats> = emptyMap(),
    val revision: Long = 0L,
) {
    fun recordPlay(trackId: Long, timestamp: Long = System.currentTimeMillis()): ListeningHistory {
        return update(trackId) { stats ->
            stats.copy(playCount = stats.playCount + 1, lastPlayedAt = timestamp)
        }
    }

    fun recordSkip(trackId: Long, timestamp: Long = System.currentTimeMillis()): ListeningHistory {
        return update(trackId) { stats ->
            stats.copy(skipCount = stats.skipCount + 1, lastSkippedAt = timestamp)
        }
    }

    /** Marks a track as recently played as soon as playback starts. */
    fun markRecentlyPlayed(
        trackId: Long,
        timestamp: Long = System.currentTimeMillis(),
    ): ListeningHistory {
        val existing = entries[trackId]
        if (existing != null && existing.lastPlayedAt >= timestamp) return this
        return update(trackId) { stats -> stats.copy(lastPlayedAt = timestamp) }
    }

    private fun update(trackId: Long, transform: (TrackListeningStats) -> TrackListeningStats): ListeningHistory {
        val updated = entries.toMutableMap()
        updated[trackId] = transform(updated[trackId] ?: TrackListeningStats())
        if (updated.size > LISTENING_HISTORY_MAX_ENTRIES) {
            val oldest =
                updated.entries
                    .minByOrNull { maxOf(it.value.lastPlayedAt, it.value.lastSkippedAt) }
                    ?.key
            if (oldest != null) updated.remove(oldest)
        }
        return copy(entries = updated, revision = revision + 1)
    }
}
