package org.sunsetware.phocid

import com.ibm.icu.text.Collator
import java.util.Locale
import org.assertj.core.api.Assertions.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.sunsetware.phocid.data.AnalysisEntry
import org.sunsetware.phocid.data.AnalysisIndex
import org.sunsetware.phocid.data.ListeningHistory
import org.sunsetware.phocid.data.InvalidTrack
import org.sunsetware.phocid.data.LibraryIndex
import org.sunsetware.phocid.data.Preferences
import org.sunsetware.phocid.data.RecommendationMetric
import org.sunsetware.phocid.data.Track
import org.sunsetware.phocid.data.UnfilteredTrackIndex
import org.sunsetware.phocid.data.normalize
import org.sunsetware.phocid.data.recommend
import org.sunsetware.phocid.data.recommendFromSeeds
import org.sunsetware.phocid.data.trainLogisticWeights

@RunWith(RobolectricTestRunner::class)
class RecommendationsTest {
    val collator = Collator.getInstance(Locale.ROOT).freeze()

    fun track(id: Long): Track {
        return InvalidTrack.copy(id = id)
    }

    fun track(id: Long, artists: List<String>, genres: List<String>): Track {
        return InvalidTrack.copy(id = id, artists = artists, genres = genres)
    }

    fun track(
        id: Long,
        artists: List<String>,
        genres: List<String>,
        album: String?,
    ): Track {
        return InvalidTrack.copy(id = id, artists = artists, genres = genres, album = album)
    }

    fun features(vararg values: Double): List<Float> {
        return List(20) { i -> values.getOrNull(i)?.toFloat() ?: 0f }
    }

    fun libraryIndex(tracks: List<Track>): LibraryIndex {
        return LibraryIndex(
            UnfilteredTrackIndex(null, tracks.associateBy { it.id }),
            collator,
            emptyList(),
            emptyList(),
        )
    }

    @Test
    fun recommend_identicalFeatures_RecommendedFirst() {
        val seed = track(1)
        val identical = track(2)
        val different = track(3)
        val index = libraryIndex(listOf(seed, identical, different))
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0, 0.5, -1.0, 2.0)),
                2L to AnalysisEntry(2, 1, features(1.0, 0.5, -1.0, 2.0)),
                3L to AnalysisEntry(3, 1, features(9.0, 9.0, 9.0, 9.0)),
            )
        val result = recommend(seed, index, AnalysisIndex(entries))
        assertThat(result.map { it.id }).containsExactly(1L, 2L, 3L)
    }

    @Test
    fun recommend_orthogonalFeatures_OrderedByDistance() {
        val seed = track(1)
        val near = track(2)
        val orthogonal = track(3)
        val far = track(4)
        val index = libraryIndex(listOf(seed, near, orthogonal, far))
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0)),
                2L to AnalysisEntry(2, 1, features(2.0)),
                3L to AnalysisEntry(3, 1, features(0.0, 1.0)),
                4L to AnalysisEntry(4, 1, features(0.0, 0.0, 3.0)),
            )
        val result = recommend(seed, index, AnalysisIndex(entries))
        assertThat(result.map { it.id }).containsExactly(1L, 2L, 3L, 4L)
    }

    @Test
    fun recommend_exclusionsAndUnanalyzed_AreSkipped() {
        val seed = track(1)
        val excluded = track(2)
        val unanalyzed = track(3)
        val included = track(4)
        val index = libraryIndex(listOf(seed, excluded, unanalyzed, included))
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0)),
                2L to AnalysisEntry(2, 1, features(2.0)),
                4L to AnalysisEntry(4, 1, features(3.0)),
            )
        val result = recommend(seed, index, AnalysisIndex(entries), excludeIds = setOf(2L))
        assertThat(result.map { it.id }).containsExactly(1L, 4L)
    }

    @Test
    fun recommend_seedWithoutAnalysis_ReturnsEmpty() {
        val seed = track(1)
        val index = libraryIndex(listOf(seed, track(2)))
        val result =
            recommend(seed, index, AnalysisIndex(mapOf(2L to AnalysisEntry(2, 1, features(1.0)))))
        assertThat(result).isEmpty()
    }

    @Test
    fun normalize_constantFeature_ZeroedOut() {
        val entries =
            (1L..12L).map { id -> AnalysisEntry(id, 1, features(id * 1.0, 5.0, 100.0, -3.0)) }
        val normalized = normalize(entries)
        assertThat(normalized).hasSize(12)
        for (id in 1L..12L) {
            val vector = normalized[id]!!
            assertThat(vector[1]).isEqualTo(0f)
            assertThat(vector[2]).isEqualTo(0f)
            assertThat(vector[3]).isEqualTo(0f)
        }
        val values = (1L..12L).map { normalized[it]!![0].toDouble() }
        val mean = values.average()
        assertThat(mean).isCloseTo(0.0, within(1e-9))
        val variance = values.map { it * it }.average() - mean * mean
        assertThat(variance).isCloseTo(1.0, within(1e-6))
    }

    @Test
    fun recommend_normalized_OrdersByZScoredDistance() {
        val seed = track(1)
        val candidates = (2L..11L).map { track(it) }.toMutableList()
        val index = libraryIndex(listOf(seed) + candidates)
        val entries =
            mapOf(1L to AnalysisEntry(1, 1, features(1.0))) +
                candidates.mapIndexed { i, it ->
                    it.id to AnalysisEntry(it.id, 1, features((i + 1) * 1.0))
                }
        val result = recommend(seed, index, AnalysisIndex(entries))
        assertThat(result.map { it.id }.first()).isEqualTo(1L)
        assertThat(result.map { it.id }).hasSize(candidates.size + 1)
    }

    @Test
    fun recommend_artistBlend_SameArtistPushedDown() {
        val seed = track(1, listOf("A"), listOf("Rock"))
        val sameArtist = track(2, listOf("A"), listOf("Rock"))
        val otherArtist = track(3, listOf("B"), listOf("Rock"))
        val index = libraryIndex(listOf(seed, sameArtist, otherArtist))
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0)),
                2L to AnalysisEntry(2, 1, features(1.0)),
                3L to AnalysisEntry(3, 1, features(1.0, 1.0)),
            )
        // The feature-identical same-artist track is nudged behind the genre-identical, but
        // different-artist, track by the artist-diversity term.
        val result =
            recommend(
                seed,
                index,
                AnalysisIndex(entries),
                metric = RecommendationMetric.ARTIST_BLEND,
            )
        assertThat(result.map { it.id }).containsExactly(1L, 3L, 2L)
    }

    @Test
    fun recommend_pca_ProducesFullResult() {
        val seed = track(1)
        val candidates = (2L..12L).map { id -> track(id) }
        val index = libraryIndex(listOf(seed) + candidates)
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0, 1.0, 1.0, 1.0, 1.0)),
                *(2L..12L)
                    .map { id ->
                        id to
                            AnalysisEntry(
                                id,
                                1,
                                features(
                                    id * 1.0,
                                    id % 3 * 1.0,
                                    id % 5 * 1.0,
                                    (id * 7) % 11 * 1.0,
                                    0.5,
                                ),
                            )
                    }
                    .toTypedArray(),
            )
        val ids = candidates.map { it.id }.toSet()
        val result =
            recommend(
                seed,
                index,
                AnalysisIndex(entries),
                count = 5,
                metric = RecommendationMetric.PCA,
            )
        assertThat(result.map { it.id }).hasSize(6)
        assertThat(result.first().id).isEqualTo(1L)
        assertThat(result.drop(1).map { it.id }.toSet()).isSubsetOf(ids)
    }

    @Test
    fun recommendFromSeeds_RespectsArtistCap() {
        val seed = track(1, listOf("A"), emptyList())
        val a1 = track(2, listOf("A"), emptyList())
        val a2 = track(3, listOf("A"), emptyList())
        val a3 = track(4, listOf("A"), emptyList())
        val b1 = track(5, listOf("B"), emptyList())
        val index = libraryIndex(listOf(seed, a1, a2, a3, b1))
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0)),
                2L to AnalysisEntry(2, 1, features(1.0, 0.1)),
                3L to AnalysisEntry(3, 1, features(1.0, 0.2)),
                4L to AnalysisEntry(4, 1, features(1.0, 0.3)),
                5L to AnalysisEntry(5, 1, features(5.0)),
            )
        // Only two same-artist tracks may be kept even though all of them are closer than b1.
        val result =
            recommendFromSeeds(
                listOf(seed),
                index,
                AnalysisIndex(entries),
                count = 10,
                maxTracksPerArtist = 2,
            )
        assertThat(result.map { it.id }).containsExactly(2L, 3L, 5L)
    }

    @Test
    fun recommend_diversity_PrefersDifferentArtistAndAlbum() {
        val seed = track(1, listOf("A"), listOf("Rock"), "Album X")
        val sameArtist = track(2, listOf("A"), listOf("Rock"), "Album X")
        val differentArtist = track(3, listOf("B"), listOf("Rock"), "Album Y")
        val index = libraryIndex(listOf(seed, sameArtist, differentArtist))
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0)),
                2L to AnalysisEntry(2, 1, features(1.0)),
                3L to AnalysisEntry(3, 1, features(1.0)),
            )
        val result = recommend(seed, index, AnalysisIndex(entries))
        assertThat(result.map { it.id }).containsExactly(1L, 3L, 2L)
    }

    @Test
    fun recommend_history_PenalizesRecentlyPlayedAndSkippedTracks() {
        val seed = track(1)
        val recentlyPlayed = track(2)
        val skipped = track(3)
        val fresh = track(4)
        val index = libraryIndex(listOf(seed, recentlyPlayed, skipped, fresh))
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0)),
                2L to AnalysisEntry(2, 1, features(1.0)),
                3L to AnalysisEntry(3, 1, features(1.0)),
                4L to AnalysisEntry(4, 1, features(1.0)),
            )
        val now = 10_000_000L
        val history =
            ListeningHistory(
                entries =
                    mapOf(
                        2L to
                            org.sunsetware.phocid.data.TrackListeningStats(
                                playCount = 1,
                                lastPlayedAt = now - 1_000L,
                            ),
                        3L to
                            org.sunsetware.phocid.data.TrackListeningStats(
                                skipCount = 5,
                                lastSkippedAt = now - 100_000L,
                            ),
                    )
            )
        val result =
            recommend(seed, index, AnalysisIndex(entries), history = history, now = now)
        assertThat(result.map { it.id }).containsExactly(1L, 4L, 3L, 2L)
    }

    @Test
    fun recommend_dislikedTracksAndBannedArtists_AreExcluded() {
        val seed = track(1)
        val disliked = track(2)
        val banned = track(3, listOf("Banned"), emptyList())
        val included = track(4)
        val index = libraryIndex(listOf(seed, disliked, banned, included))
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0)),
                2L to AnalysisEntry(2, 1, features(1.0)),
                3L to AnalysisEntry(3, 1, features(1.0)),
                4L to AnalysisEntry(4, 1, features(1.0)),
            )
        val history =
            ListeningHistory()
                .setDisliked(2L, true)
                .banArtist("Banned")
        val result =
            recommend(
                seed,
                index,
                AnalysisIndex(entries),
                history = history,
                useNegativeFeedback = true,
            )
        assertThat(result.map { it.id }).containsExactly(1L, 4L)
    }

    @Test
    fun recommend_negativeFeedbackIgnoredWhenDisabled() {
        val seed = track(1)
        val disliked = track(2)
        val banned = track(3, listOf("Banned"), emptyList())
        val index = libraryIndex(listOf(seed, disliked, banned))
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0)),
                2L to AnalysisEntry(2, 1, features(1.0)),
                3L to AnalysisEntry(3, 1, features(1.0)),
            )
        val history =
            ListeningHistory()
                .setDisliked(2L, true)
                .banArtist("Banned")
        val result = recommend(seed, index, AnalysisIndex(entries), history = history)
        assertThat(result.map { it.id }).containsExactlyInAnyOrder(1L, 2L, 3L)
    }

    @Test
    fun recommendationFeedback_IsOptIn() {
        assertThat(Preferences().recommendationFeedbackEnabled).isFalse()
    }

    @Test
    fun recommend_observedTransition_IsPreferred() {
        val seed = track(1)
        val other = track(2)
        val followed = track(3)
        val index = libraryIndex(listOf(seed, other, followed))
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(1.0)),
                2L to AnalysisEntry(2, 1, features(1.0)),
                3L to AnalysisEntry(3, 1, features(1.0)),
            )
        val history =
            ListeningHistory()
                .recordTransition(1L, 3L)
                .recordTransition(1L, 3L)
                .recordTransition(1L, 3L)
        val result = recommend(seed, index, AnalysisIndex(entries), history = history)
        assertThat(result.map { it.id }).containsExactly(1L, 3L, 2L)
    }

    @Test
    fun logisticTraining_FavorsThePredictiveFeature() {
        val samples =
            (0 until 100).map { i ->
                val positive = i % 2 == 0
                doubleArrayOf(
                    1.0,
                    if (positive) 1.0 else 0.0,
                    0.0,
                    0.0,
                    0.0,
                    0.0,
                ) to if (positive) 1.0 else 0.0
            }
        val weights = trainLogisticWeights(samples)!!
        assertThat(weights[1]).isGreaterThan(0.0)
    }
}
