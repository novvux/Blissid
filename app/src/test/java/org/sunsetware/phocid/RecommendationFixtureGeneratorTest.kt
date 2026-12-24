// SPDX-License-Identifier: GPL-3.0-or-later
package org.sunsetware.phocid

import com.ibm.icu.text.Collator
import java.io.File
import java.util.Locale
import kotlin.random.Random
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.sunsetware.phocid.data.AnalysisEntry
import org.sunsetware.phocid.data.AnalysisIndex
import org.sunsetware.phocid.data.InvalidTrack
import org.sunsetware.phocid.data.LibraryIndex
import org.sunsetware.phocid.data.ListeningHistory
import org.sunsetware.phocid.data.PortableRecommendations
import org.sunsetware.phocid.data.PortableTrackRecommendation
import org.sunsetware.phocid.data.RecommendationMetric
import org.sunsetware.phocid.data.RecommendationOptions
import org.sunsetware.phocid.data.Track
import org.sunsetware.phocid.data.UnfilteredTrackIndex
import org.sunsetware.phocid.data.buildPortableRecommendations
import org.sunsetware.phocid.data.clusterTracksByMood
import org.sunsetware.phocid.data.integratePortableRecommendations
import org.sunsetware.phocid.data.normalize
import org.sunsetware.phocid.data.recommend
import org.sunsetware.phocid.data.recommendFromSeeds

/**
 * Golden-corpus generator for the Rust port. It is a no-op unless
 * BLISSID_GENERATE_FIXTURES=1, so normal test runs never rewrite fixtures.
 *
 * Run with:
 *   BLISSID_GENERATE_FIXTURES=1 ./gradlew :app:testDebugUnitTest --offline \
 *     --tests org.sunsetware.phocid.RecommendationFixtureGeneratorTest
 */
@RunWith(RobolectricTestRunner::class)
class RecommendationFixtureGeneratorTest {
    private val collator = Collator.getInstance(Locale.ROOT).freeze()
    private val json = Json {
        prettyPrint = true
        encodeDefaults = true
        explicitNulls = true
    }

    @Serializable
    private data class FixtureTrack(
        val id: Long,
        val title: String?,
        val artists: List<String>,
        val album: String?,
        val albumArtists: List<String>,
        val genres: List<String>,
        val durationMs: Long,
        val version: Long,
    )

    @Serializable
    private data class FixtureAnalysis(
        val id: Long,
        val version: Long,
        val features: List<Float>?,
    )

    @Serializable
    private data class FixtureCase(
        val name: String,
        val kind: String,
        val seedId: Long? = null,
        val seedIds: List<Long> = emptyList(),
        val excludeIds: List<Long> = emptyList(),
        val count: Int = 50,
        val metric: String = "EUCLIDEAN",
        val maxTracksPerArtist: Int? = null,
        val useMmr: Boolean = false,
        val useUcb: Boolean = false,
        val useLearnedRanker: Boolean = true,
        val useNegativeFeedback: Boolean = false,
        val nowMs: Long = 0,
        val clusterCount: Int? = null,
        val randomSeed: Int? = null,
        val expectedIds: List<Long> = emptyList(),
        val expectedClusters: List<List<Long>>? = null,
        val expectedPortable: PortableRecommendations? = null,
        val portableInput: PortableRecommendations? = null,
        val expectedIntegratedIds: List<Long>? = null,
        val expectedSkipped: Int? = null,
        val expectedIntegratedEntries: List<FixtureAnalysis>? = null,
    )

    @Serializable
    private data class Fixture(
        val name: String,
        val library: List<FixtureTrack>,
        val analysis: List<FixtureAnalysis>,
        val history: ListeningHistory,
        val cases: List<FixtureCase>,
        val normalized: Map<Long, List<Float>>? = null,
    )

    private fun track(
        id: Long,
        title: String? = "Track $id",
        artists: List<String> = listOf("Artist ${id % 8}"),
        album: String? = "Album ${id / 5}",
        genres: List<String> = listOf("Genre ${id % 3}"),
        durationMs: Long = 180_000 + id * 1_000,
    ): Track =
        InvalidTrack.copy(
            id = id,
            path = "/music/$id.mp3",
            fileName = "$id.mp3",
            title = title,
            artists = artists,
            album = album,
            albumArtists = artists,
            genres = genres,
            duration = durationMs.milliseconds,
            version = 1,
        )

    private fun libraryIndex(tracks: List<Track>): LibraryIndex =
        LibraryIndex(
            UnfilteredTrackIndex(null, tracks.associateBy { it.id }),
            collator,
            emptyList(),
            emptyList(),
        )

    private fun features(vararg values: Double): List<Float> =
        List(20) { index -> values.getOrNull(index)?.toFloat() ?: 0f }

    private fun entry(id: Long): FixtureAnalysis {
        val cluster = ((id - 1) / 10).toDouble()
        val offset = (id % 10) * 0.1
        return FixtureAnalysis(
            id = id,
            version = 1,
            features =
                features(
                    cluster * 5.0 + offset,
                    cluster * 3.0 - (id % 7) * 0.2,
                    id * 0.05,
                    (id % 11) * 0.03,
                    cluster + offset * 0.5,
                ),
        )
    }

    private fun fixtureTrack(track: Track): FixtureTrack =
        FixtureTrack(
            id = track.id,
            title = track.title,
            artists = track.artists,
            album = track.album,
            albumArtists = track.albumArtists,
            genres = track.genres,
            durationMs = track.duration.inWholeMilliseconds,
            version = track.version,
        )

    private fun analysisEntry(entry: AnalysisEntry): FixtureAnalysis =
        FixtureAnalysis(entry.id, entry.version, entry.features)

    private fun history(): ListeningHistory {
        var history = ListeningHistory()
        for (id in 1L..30L) {
            if (id % 3L == 0L) history = history.recordPlay(id, 500_000L + id * 1_000L, completion = 0.7f)
            if (id % 5L == 0L) history = history.recordSkip(id, 400_000L + id * 1_000L)
        }
        for (id in 1L..29L) {
            repeat(if (id % 4L == 0L) 3 else 1) { history = history.recordTransition(id, id + 1L) }
            if (id % 7L == 0L) history = history.recordTransition(id, (id * 3L) % 30L + 1L)
        }
        history = history.setDisliked(7L, true)
        history = history.banArtist("Artist 3")
        return history
    }

    private fun options(name: String): RecommendationOptions =
        when (name) {
            "mmr" -> RecommendationOptions(useMmr = true)
            "ucb" -> RecommendationOptions(useUcb = true)
            "no_learned" -> RecommendationOptions(useLearnedRanker = false)
            "all" -> RecommendationOptions(useMmr = true, useUcb = true, useLearnedRanker = true)
            else -> RecommendationOptions()
        }

    @Test
    fun generateFixtures() {
        if (System.getenv("BLISSID_GENERATE_FIXTURES") != "1") return
        val fixtures = mutableListOf<Fixture>()
        fixtures += mainFixture()
        fixtures += smallLibraryFixture()
        fixtures += degenerateFixture()
        val outDir =
            File(
                System.getenv("BLISSID_FIXTURE_OUT")
                    // By default keep generated fixtures in the app build dir.
                    // Point this at <blissid-engine>/core/blissid-core/tests/fixtures
                    // when refreshing the published library's parity corpus.
                    ?: "build/recommendation-fixtures",
            )
        outDir.mkdirs()
        for (fixture in fixtures) {
            File(outDir, "${fixture.name}.json").writeText(json.encodeToString(fixture))
        }
    }

    private fun mainFixture(): Fixture {
        val tracks =
            (1L..30L).map { id ->
                track(
                    id,
                    artists = listOf("Artist ${id % 8}"),
                    album = "Album ${id / 5}",
                    genres = listOf("Genre ${id % 3}", if (id % 2L == 0L) "Even" else "Odd"),
                )
            } +
                track(100, title = "Intro", artists = listOf("Same"), album = "Same Album") +
                track(101, title = "Intro", artists = listOf("Same"), album = "Same Album")
        val index = libraryIndex(tracks)
        val entries = (1L..30L).associate { it to entry(it) }
        val analysisIndex = AnalysisIndex(entries.mapValues { (id, value) -> AnalysisEntry(id, value.version, value.features) })
        val history = history()
        val now = 1_000_000L
        val cases = mutableListOf<FixtureCase>()

        for (metric in RecommendationMetric.entries) {
            for (optionName in listOf("default", "mmr", "ucb", "no_learned", "all")) {
                for (negative in listOf(false, true)) {
                    val options = options(optionName)
                    val name = "recommend_${metric.name.lowercase()}_${optionName}_neg$negative"
                    val result =
                        recommend(
                            seed = tracks.first(),
                            libraryIndex = index,
                            analysisIndex = analysisIndex,
                            excludeIds = setOf(2L, 3L),
                            count = 12,
                            metric = metric,
                            history = history,
                            now = now,
                            useNegativeFeedback = negative,
                            options = options,
                        )
                    cases +=
                        FixtureCase(
                            name = name,
                            kind = "recommend",
                            seedId = 1,
                            excludeIds = listOf(2, 3),
                            count = 12,
                            metric = metric.name,
                            useMmr = options.useMmr,
                            useUcb = options.useUcb,
                            useLearnedRanker = options.useLearnedRanker,
                            useNegativeFeedback = negative,
                            nowMs = now,
                            expectedIds = result.map { it.id },
                        )
                    val seedsName = "seeds_${metric.name.lowercase()}_${optionName}_neg$negative"
                    val seeds =
                        recommendFromSeeds(
                            seeds = tracks.take(3),
                            libraryIndex = index,
                            analysisIndex = analysisIndex,
                            count = 15,
                            metric = metric,
                            maxTracksPerArtist = 3,
                            history = history,
                            now = now,
                            useNegativeFeedback = negative,
                            options = options,
                        )
                    cases +=
                        FixtureCase(
                            name = seedsName,
                            kind = "recommendFromSeeds",
                            seedIds = listOf(1, 2, 3),
                            count = 15,
                            metric = metric.name,
                            maxTracksPerArtist = 3,
                            useMmr = options.useMmr,
                            useUcb = options.useUcb,
                            useLearnedRanker = options.useLearnedRanker,
                            useNegativeFeedback = negative,
                            nowMs = now,
                            expectedIds = seeds.map { it.id },
                        )
                }
            }
        }

        val moods =
            clusterTracksByMood(
                index.tracks.values,
                analysisIndex,
                4,
                Random(1234),
            )
        cases +=
            FixtureCase(
                name = "cluster_moods",
                kind = "cluster",
                clusterCount = 4,
                randomSeed = 1234,
                expectedClusters = moods.map { mood -> mood.map { it.id } },
            )

        val portable = buildPortableRecommendations(analysisIndex, tracks)
        cases +=
            FixtureCase(
                name = "portable_export",
                kind = "portableExport",
                expectedPortable = portable,
            )

        val portableInput =
            PortableRecommendations(
                tracks =
                    portable.tracks.take(5) +
                        PortableTrackRecommendation(
                            title = "Track 12",
                            artists = listOf("Artist 4"),
                            album = "Album 2",
                            durationMs = 192_000,
                            features = listOf(9f, 8f, 7f),
                        ) +
                        PortableTrackRecommendation(
                            title = "Intro",
                            artists = listOf("Same"),
                            album = "Same Album",
                            durationMs = 280_000,
                            features = listOf(1f, 2f),
                        ) +
                        PortableTrackRecommendation(
                            title = "Missing",
                            artists = listOf("Nobody"),
                            album = null,
                            durationMs = 1_000,
                            features = listOf(3f, 4f),
                        ),
            )
        val integration =
            integratePortableRecommendations(
                portableInput,
                AnalysisIndex(),
                tracks,
            )
        cases +=
            FixtureCase(
                name = "portable_integrate",
                kind = "portableIntegrate",
                portableInput = portableInput,
                expectedIntegratedIds = integration.analysisIndex.entries.keys.sorted(),
                expectedSkipped = integration.skipped,
                expectedIntegratedEntries =
                    integration.analysisIndex.entries.values.sortedBy { it.id }.map(::analysisEntry),
            )

        return Fixture(
            name = "main",
            library = tracks.map(::fixtureTrack),
            analysis = analysisIndex.entries.values.map(::analysisEntry),
            history = history,
            cases = cases,
            normalized = normalize(analysisIndex.entries.values.toList()),
        )
    }

    private fun smallLibraryFixture(): Fixture {
        // Fewer than NORMALIZATION_MIN_TRACKS analyzed tracks: raw vectors are used.
        val tracks = (1L..6L).map { track(it) }
        val index = libraryIndex(tracks)
        val entries =
            mapOf(
                1L to AnalysisEntry(1, 1, features(0.0)),
                2L to AnalysisEntry(2, 1, features(1.0)),
                3L to AnalysisEntry(3, 1, features(2.0)),
                4L to AnalysisEntry(4, 1, features(0.0, 1.0)),
                5L to AnalysisEntry(5, 1, features(0.0, 0.0, 2.0)),
            )
        val analysisIndex = AnalysisIndex(entries)
        val cases =
            RecommendationMetric.entries.map { metric ->
                val result =
                    recommend(
                        seed = tracks.first(),
                        libraryIndex = index,
                        analysisIndex = analysisIndex,
                        count = 10,
                        metric = metric,
                        now = 0,
                    )
                FixtureCase(
                    name = "small_${metric.name.lowercase()}",
                    kind = "recommend",
                    seedId = 1,
                    count = 10,
                    metric = metric.name,
                    expectedIds = result.map { it.id },
                )
            } +
                FixtureCase(
                    name = "small_cluster",
                    kind = "cluster",
                    clusterCount = 3,
                    randomSeed = 99,
                    expectedClusters =
                        clusterTracksByMood(tracks, analysisIndex, 3, Random(99)).map { mood ->
                            mood.map { it.id }
                        },
                )
        return Fixture(
            name = "small_library",
            library = tracks.map(::fixtureTrack),
            analysis = entries.values.map(::analysisEntry),
            history = ListeningHistory(),
            cases = cases,
        )
    }

    private fun degenerateFixture(): Fixture {
        val tracks = (1L..12L).map { track(it) }
        val index = libraryIndex(tracks)
        val entries =
            buildMap {
                // Constant features: zero standard deviation.
                for (id in 1L..8L) put(id, AnalysisEntry(id, 1, features(5.0, 5.0)))
                // Empty feature vectors.
                put(9L, AnalysisEntry(9, 1, emptyList()))
                put(10L, AnalysisEntry(10, 1, emptyList()))
                // Missing entries for 11 and 12.
            }
        val analysisIndex = AnalysisIndex(entries)
        val history = ListeningHistory().recordPlay(1, 1_000, 0.5f).recordSkip(2, 2_000)
        val cases =
            RecommendationMetric.entries.map { metric ->
                val result =
                    recommend(
                        seed = tracks.first(),
                        libraryIndex = index,
                        analysisIndex = analysisIndex,
                        count = 20,
                        metric = metric,
                        history = history,
                        now = 10_000,
                    )
                FixtureCase(
                    name = "degenerate_${metric.name.lowercase()}",
                    kind = "recommend",
                    seedId = 1,
                    count = 20,
                    metric = metric.name,
                    nowMs = 10_000,
                    expectedIds = result.map { it.id },
                )
            }
        return Fixture(
            name = "degenerate",
            library = tracks.map(::fixtureTrack),
            analysis = entries.values.map(::analysisEntry),
            history = history,
            cases = cases,
        )
    }
}
