package org.sunsetware.phocid.data

import kotlinx.serialization.Serializable

private const val LISTENING_HISTORY_MAX_ENTRIES = 10_000
private const val LISTENING_HISTORY_MAX_TRANSITION_SOURCES = 2_000
private const val LISTENING_HISTORY_MAX_TRANSITIONS_PER_SOURCE = 200

/** Local playback statistics used to personalize recommendation seeds and ranking. */
@Serializable
data class TrackListeningStats(
    val playCount: Int = 0,
    val skipCount: Int = 0,
    val lastPlayedAt: Long = 0L,
    val lastSkippedAt: Long = 0L,
    /** Sum of played fractions (0..1) over recorded plays. */
    val completionSum: Float = 0f,
    val disliked: Boolean = false,
) {
    val averageCompletion: Float
        get() = if (playCount == 0) 0f else completionSum / playCount
}

/**
 * Local listening history: completed/partial plays, skips, track-to-track transitions and
 * explicit dislikes. Everything stays on the device and is used to bias recommendation seeds and
 * ranking.
 */
@Serializable
data class ListeningHistory(
    val entries: Map<Long, TrackListeningStats> = emptyMap(),
    /** From track ID to (following track ID to count). */
    val transitions: Map<Long, Map<Long, Int>> = emptyMap(),
    val bannedArtists: Set<String> = emptySet(),
    val revision: Long = 0L,
) {
    fun recordPlay(
        trackId: Long,
        timestamp: Long = System.currentTimeMillis(),
        completion: Float = 1f,
    ): ListeningHistory {
        return update(trackId) { stats ->
            stats.copy(
                playCount = stats.playCount + 1,
                lastPlayedAt = timestamp,
                completionSum = stats.completionSum + completion.coerceIn(0f, 1f),
            )
        }
    }

    fun recordSkip(trackId: Long, timestamp: Long = System.currentTimeMillis()): ListeningHistory {
        return update(trackId) { stats ->
            stats.copy(skipCount = stats.skipCount + 1, lastSkippedAt = timestamp)
        }
    }

    /** Records that [toTrackId] started right after [fromTrackId]. */
    fun recordTransition(fromTrackId: Long, toTrackId: Long): ListeningHistory {
        if (fromTrackId == toTrackId) return this
        val edges = transitions[fromTrackId].orEmpty().toMutableMap()
        edges[toTrackId] = (edges[toTrackId] ?: 0) + 1
        val updated = transitions.toMutableMap()
        updated[fromTrackId] = edges
        trimTransitions(updated)
        return copy(transitions = updated, revision = revision + 1)
    }

    fun setDisliked(trackId: Long, disliked: Boolean): ListeningHistory {
        return update(trackId) { it.copy(disliked = disliked) }
    }

    fun banArtist(artist: String): ListeningHistory {
        if (artist in bannedArtists) return this
        return copy(bannedArtists = bannedArtists + artist, revision = revision + 1)
    }

    fun unbanArtist(artist: String): ListeningHistory {
        if (artist !in bannedArtists) return this
        return copy(bannedArtists = bannedArtists - artist, revision = revision + 1)
    }

    fun clear(): ListeningHistory {
        return ListeningHistory()
    }

    private fun trimTransitions(transitions: MutableMap<Long, Map<Long, Int>>) {
        while (transitions.size > LISTENING_HISTORY_MAX_TRANSITION_SOURCES) {
            val leastUsed = transitions.entries.minByOrNull { it.value.values.sum() } ?: break
            transitions.remove(leastUsed.key)
        }
        for ((from, edges) in transitions) {
            if (edges.size <= LISTENING_HISTORY_MAX_TRANSITIONS_PER_SOURCE) continue
            transitions[from] =
                edges.entries
                    .sortedByDescending { it.value }
                    .take(LISTENING_HISTORY_MAX_TRANSITIONS_PER_SOURCE)
                    .associateTo(mutableMapOf()) { it.key to it.value }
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

/**
 * The listening history recommendation systems may consume. Empty when statistics are disabled,
 * so tracks are never personalized with data the user asked not to collect.
 */
fun Preferences.effectiveListeningHistory(history: ListeningHistory): ListeningHistory =
    if (statisticsEnabled) history else ListeningHistory()

/** Whether explicit "not interested" feedback can be applied to recommendations. */
val Preferences.effectiveRecommendationFeedbackEnabled: Boolean
    get() = recommendationFeedbackEnabled && statisticsEnabled
