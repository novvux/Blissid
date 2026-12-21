package org.sunsetware.phocid.data

import kotlin.math.abs
import kotlinx.serialization.Serializable

const val PORTABLE_RECOMMENDATIONS_VERSION = 1

/**
 * Recommendation data that can be shared between devices or users. Tracks are identified by
 * metadata instead of MediaStore IDs, and no user data is included.
 */
@Serializable
data class PortableRecommendations(
    val version: Int = PORTABLE_RECOMMENDATIONS_VERSION,
    val tracks: List<PortableTrackRecommendation> = emptyList(),
)

@Serializable
data class PortableTrackRecommendation(
    val title: String,
    val artists: List<String> = emptyList(),
    val album: String? = null,
    val durationMs: Long = 0L,
    val features: List<Float>,
)

data class PortableIntegrationResult(
    val analysisIndex: AnalysisIndex,
    val integrated: Int,
    val skipped: Int,
)

/** Extracts the recommendation features that can be matched against another library. */
fun buildPortableRecommendations(
    analysisIndex: AnalysisIndex,
    tracks: Collection<Track>,
): PortableRecommendations {
    val tracksById = tracks.associateBy { it.id }
    val recommendations =
        analysisIndex.entries.values
            .mapNotNull { entry ->
                val features = entry.features?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                val track = tracksById[entry.id] ?: return@mapNotNull null
                PortableTrackRecommendation(
                    title = track.displayTitle,
                    artists = track.artists,
                    album = track.album,
                    durationMs = track.duration.inWholeMilliseconds,
                    features = features,
                )
            }
            .sortedWith(
                compareBy(
                    { it.title.lowercase() },
                    { it.artists.joinToString().lowercase() },
                    { it.album.orEmpty().lowercase() },
                    { it.durationMs },
                ),
            )
    return PortableRecommendations(tracks = recommendations)
}

/**
 * Merges [portable] into [analysisIndex] by matching track metadata against [tracks]. Entries
 * without a matching track are omitted.
 */
fun integratePortableRecommendations(
    portable: PortableRecommendations,
    analysisIndex: AnalysisIndex,
    tracks: Collection<Track>,
): PortableIntegrationResult {
    val entries = analysisIndex.entries.toMutableMap()
    val integratedIds = HashSet<Long>()
    var skipped = 0
    for (recommendation in portable.tracks) {
        if (recommendation.features.isEmpty()) {
            skipped++
            continue
        }
        val track = findPortableMatch(recommendation, tracks)
        if (track == null) {
            skipped++
            continue
        }
        entries[track.id] =
            AnalysisEntry(
                id = track.id,
                version = track.version,
                features = recommendation.features,
            )
        integratedIds += track.id
    }
    return PortableIntegrationResult(
        analysisIndex = analysisIndex.copy(entries = entries),
        integrated = integratedIds.size,
        skipped = skipped,
    )
}

private fun findPortableMatch(
    recommendation: PortableTrackRecommendation,
    tracks: Collection<Track>,
): Track? {
    val title = recommendation.title.trim()
    if (title.isEmpty()) return null
    val candidates = tracks.filter { it.displayTitle.trim().equals(title, ignoreCase = true) }
    if (candidates.isEmpty()) return null
    if (candidates.size == 1) return candidates.single()

    val scored = candidates.map { track ->
        var score = 0
        if (
            recommendation.artists.any { artist ->
                track.artists.any { it.equals(artist, ignoreCase = true) }
            }
        ) {
            score += 4
        }
        if (
            recommendation.album != null &&
                track.album != null &&
                track.album.equals(recommendation.album, ignoreCase = true)
        ) {
            score += 2
        }
        if (recommendation.durationMs > 0 && track.duration.inWholeMilliseconds > 0) {
            val difference = abs(track.duration.inWholeMilliseconds - recommendation.durationMs)
            score +=
                when {
                    difference <= 1_000 -> 3
                    difference <= 5_000 -> 1
                    else -> -1
                }
        }
        track to score
    }
    val best = scored.maxByOrNull { it.second } ?: return null
    // Ambiguous metadata should not attach someone else's analysis to the wrong track.
    if (best.second <= 0 || scored.count { it.second == best.second } > 1) return null
    return best.first
}
