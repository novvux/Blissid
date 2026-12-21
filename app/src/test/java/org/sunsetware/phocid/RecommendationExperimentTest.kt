package org.sunsetware.phocid

import com.ibm.icu.text.Collator
import java.util.Locale
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.log2
import kotlin.math.sin
import kotlin.random.Random
import kotlin.time.Duration.Companion.milliseconds
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.sunsetware.phocid.data.AnalysisEntry
import org.sunsetware.phocid.data.AnalysisIndex
import org.sunsetware.phocid.data.InvalidTrack
import org.sunsetware.phocid.data.LibraryIndex
import org.sunsetware.phocid.data.ListeningHistory
import org.sunsetware.phocid.data.RecommendationMetric
import org.sunsetware.phocid.data.RecommendationOptions
import org.sunsetware.phocid.data.Track
import org.sunsetware.phocid.data.UnfilteredTrackIndex
import org.sunsetware.phocid.data.recommend

/**
 * Deterministic synthetic ground truth for comparing the ranking stages. No real library, clock or
 * listening history is involved, so the numbers are reproducible on every run.
 */
@RunWith(RobolectricTestRunner::class)
class RecommendationExperimentTest {
    private val collator = Collator.getInstance(Locale.ROOT).freeze()

    private data class Event(val fromId: Long, val toId: Long, val time: Long)

    private data class Configuration(
        val name: String,
        val metric: RecommendationMetric = RecommendationMetric.EUCLIDEAN,
        val options: RecommendationOptions = RecommendationOptions(),
    )

    private data class ExperimentMetrics(
        var count: Int = 0,
        var recall: Double = 0.0,
        var reciprocalRank: Double = 0.0,
        var ndcg: Double = 0.0,
        var artistDiversity: Double = 0.0,
        var clusterDiversity: Double = 0.0,
    ) {
        fun add(rank: Int, artists: Int, clusters: Int) {
            count++
            if (rank in 1..TOP_K) {
                recall += 1.0
                ndcg += 1.0 / log2(rank + 1.0)
            }
            if (rank > 0) reciprocalRank += 1.0 / rank
            artistDiversity += artists.toDouble()
            clusterDiversity += clusters.toDouble()
        }

        fun average(): ExperimentMetrics {
            if (count == 0) return this
            return copy(
                recall = recall / count,
                reciprocalRank = reciprocalRank / count,
                ndcg = ndcg / count,
                artistDiversity = artistDiversity / count,
                clusterDiversity = clusterDiversity / count,
            )
        }

        fun merge(other: ExperimentMetrics): ExperimentMetrics {
            return ExperimentMetrics(
                count = count + other.count,
                recall = recall + other.recall,
                reciprocalRank = reciprocalRank + other.reciprocalRank,
                ndcg = ndcg + other.ndcg,
                artistDiversity = artistDiversity + other.artistDiversity,
                clusterDiversity = clusterDiversity + other.clusterDiversity,
            )
        }
    }

    @Test
    fun compareRankingStagesOnSyntheticGroundTruth() {
        val configurations =
            listOf(
                Configuration(
                    "content only",
                    options =
                        RecommendationOptions(
                            useMmr = false,
                            useUcb = false,
                            useLearnedRanker = false,
                        ),
                ),
                Configuration(
                    "+ MMR",
                    options =
                        RecommendationOptions(
                            useMmr = true,
                            useUcb = false,
                            useLearnedRanker = false,
                        ),
                ),
                Configuration(
                    "+ UCB",
                    options =
                        RecommendationOptions(
                            useMmr = false,
                            useUcb = true,
                            useLearnedRanker = false,
                        ),
                ),
                Configuration(
                    "+ learned",
                    options =
                        RecommendationOptions(
                            useMmr = false,
                            useUcb = false,
                            useLearnedRanker = true,
                        ),
                ),
                Configuration(
                    "all",
                    options =
                        RecommendationOptions(
                            useMmr = true,
                            useUcb = true,
                            useLearnedRanker = true,
                        ),
                ),
            )

        val averages = evaluateSeeds(configurations)
        printMetrics(averages)

        // Sanity checks only: this synthetic set is not a claim about real-world superiority.
        // Every stage must beat random next-track prediction, and MMR must not reduce artist
        // diversity.
        val randomRecall = TOP_K.toDouble() / (TRACKS_PER_CLUSTER * CLUSTER_COUNT - 1)
        assertThat(averages.getValue("content only").recall).isGreaterThan(randomRecall)
        assertThat(averages.getValue("+ MMR").artistDiversity)
            .isGreaterThanOrEqualTo(averages.getValue("content only").artistDiversity)
    }

    @Test
    fun compareMetricsOnSyntheticGroundTruth() {
        val configurations =
            RecommendationMetric.entries.map { metric ->
                Configuration(metric.name.lowercase(), metric = metric)
            }

        val averages = evaluateSeeds(configurations)
        printMetrics(averages)

        val randomRecall = TOP_K.toDouble() / (TRACKS_PER_CLUSTER * CLUSTER_COUNT - 1)
        for ((name, value) in averages) {
            assertThat(value.recall).describedAs("metric $name").isGreaterThan(randomRecall)
        }
    }

    private fun evaluateSeeds(configurations: List<Configuration>): Map<String, ExperimentMetrics> {
        val totals = configurations.associate { it.name to ExperimentMetrics() }.toMutableMap()
        for (seed in 1..DATASET_SEED_COUNT) {
            val partial = evaluate(buildDataset(seed), configurations)
            for ((name, value) in partial) {
                totals[name] = totals.getValue(name).merge(value)
            }
        }
        return totals.mapValues { it.value.average() }
    }

    private fun evaluate(
        dataset: Dataset,
        configurations: List<Configuration>,
    ): Map<String, ExperimentMetrics> {
        val metrics = configurations.associate { it.name to ExperimentMetrics() }
        var history = ListeningHistory()
        for ((index, event) in dataset.events.withIndex()) {
            if (index >= MIN_TRAINING_EVENTS) {
                for (configuration in configurations) {
                    val result =
                        recommend(
                            seed = dataset.tracks.getValue(event.fromId),
                            libraryIndex = dataset.libraryIndex,
                            analysisIndex = dataset.analysisIndex,
                            count = TOP_K,
                            metric = configuration.metric,
                            history = history,
                            now = event.time,
                            options = configuration.options,
                        )
                    val recommendations = result.drop(1)
                    val rank = recommendations.indexOfFirst { it.id == event.toId } + 1
                    metrics
                        .getValue(configuration.name)
                        .add(
                            rank,
                            recommendations.map { it.artists.firstOrNull() }.distinct().size,
                            recommendations.map { dataset.clusterOf(it.id) }.distinct().size,
                        )
                }
            }
            history =
                history
                    .recordPlay(event.toId, event.time, completion = 0.8f)
                    .recordTransition(event.fromId, event.toId)
            if (index % 6 == 0) history = history.recordSkip(event.fromId, event.time)
        }
        return metrics
    }

    private fun printMetrics(averages: Map<String, ExperimentMetrics>) {
        for ((name, value) in averages) {
            println(
                "%-14s recall@%d=%.3f mrr=%.3f ndcg=%.3f artists=%.2f clusters=%.2f"
                    .format(
                        name,
                        TOP_K,
                        value.recall,
                        value.reciprocalRank,
                        value.ndcg,
                        value.artistDiversity,
                        value.clusterDiversity,
                    ),
            )
        }
    }

    private data class Dataset(
        val tracks: Map<Long, Track>,
        val libraryIndex: LibraryIndex,
        val analysisIndex: AnalysisIndex,
        val events: List<Event>,
    ) {
        fun clusterOf(id: Long): Int = ((id - 1) / TRACKS_PER_CLUSTER).toInt()
    }

    private fun buildDataset(seed: Int): Dataset {
        val random = Random(seed)
        val tracks =
            (0 until CLUSTER_COUNT * TRACKS_PER_CLUSTER).map { i ->
                val id = 1L + i
                val cluster = i / TRACKS_PER_CLUSTER
                val artist = "Artist ${i % 8}"
                InvalidTrack.copy(
                    id = id,
                    title = "Track $id",
                    artists = listOf(artist),
                    albumArtists = listOf(artist),
                    album = "Album ${i / 5}",
                    genres = listOf("Genre $cluster"),
                    duration = (180_000 + id * 1_000).milliseconds,
                )
            }
        val tracksById = tracks.associateBy { it.id }
        val libraryIndex =
            LibraryIndex(
                UnfilteredTrackIndex(null, tracksById),
                collator,
                emptyList(),
                emptyList(),
            )
        val analysisIndex =
            AnalysisIndex(
                tracks.associate { track ->
                    val cluster = ((track.id - 1) / TRACKS_PER_CLUSTER).toInt()
                    val offset = ((track.id - 1) % TRACKS_PER_CLUSTER) * 0.08 - 0.4
                    track.id to AnalysisEntry(track.id, 1, featuresFor(cluster, offset))
                },
            )
        val byCluster = tracks.groupBy { ((it.id - 1) / TRACKS_PER_CLUSTER).toInt() }

        var current = byCluster.getValue(0).first().id
        var time = 0L
        val events = mutableListOf<Event>()
        repeat(EVENT_COUNT) {
            val currentCluster = ((current - 1) / TRACKS_PER_CLUSTER).toInt()
            val roll = random.nextDouble()
            val nextCluster =
                when {
                    roll < 0.55 -> currentCluster
                    roll < 0.8 ->
                        (currentCluster + if (random.nextBoolean()) 1 else -1).coerceIn(
                            0,
                            CLUSTER_COUNT - 1,
                        )
                    else -> random.nextInt(CLUSTER_COUNT)
                }
            val pool = byCluster.getValue(nextCluster).filter { it.id != current }
            val next = pool[random.nextInt(pool.size)].id
            time += random.nextLong(60_000L, 300_000L)
            events += Event(current, next, time)
            current = next
        }
        return Dataset(tracksById, libraryIndex, analysisIndex, events)
    }

    private fun featuresFor(cluster: Int, offset: Double): List<Float> {
        val angle = cluster * PI / 2
        val x = cos(angle) * 6 + offset
        val y = sin(angle) * 6 + offset
        return List(20) { i ->
            when (i) {
                0 -> x.toFloat()
                1 -> y.toFloat()
                2 -> cluster.toFloat()
                else -> 0f
            }
        }
    }

    private companion object {
        const val TOP_K = 10
        const val CLUSTER_COUNT = 4
        const val TRACKS_PER_CLUSTER = 10
        const val EVENT_COUNT = 160
        const val MIN_TRAINING_EVENTS = 20
        const val DATASET_SEED_COUNT = 5
    }
}
