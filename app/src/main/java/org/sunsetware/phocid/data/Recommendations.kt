package org.sunsetware.phocid.data

import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.sin
import kotlin.math.sqrt
import org.sunsetware.phocid.R

val NORMALIZATION_MIN_TRACKS = 10

enum class RecommendationMetric(val stringId: Int) {
    /** A: Plain Euclidean distance on the normalized feature vector. */
    EUCLIDEAN(R.string.recommendation_metric_euclidean),
    /** A': Cosine distance on the normalized feature vector. */
    COSINE(R.string.recommendation_metric_cosine),
    /**
     * C: PCA via a compact Jacobi eigensolver, then Euclidean distance in the reduced
     * principal-component space. Drops the noisy dimensions of the 23-vector, so two tracks that
     * are close for a good reason stay close instead of being pushed apart by noise.
     */
    PCA(R.string.recommendation_metric_pca),
    /**
     * G: Genre/artist blend. Starts from the cosine distance and adds a genre term plus an
     * artist-diversity term, so a radio session wanders across artists instead of stacking the same
     * one all the way down.
     */
    ARTIST_BLEND(R.string.recommendation_metric_artist_blend),
}

private class RecommendationVector(val values: FloatArray, val normSqrt: Double) {
    companion object {
        fun of(values: FloatArray): RecommendationVector {
            var squaredNorm = 0.0
            for (value in values) {
                val doubleValue = value.toDouble()
                squaredNorm += doubleValue * doubleValue
            }
            return RecommendationVector(values, sqrt(squaredNorm))
        }
    }
}

fun normalize(entries: List<AnalysisEntry>): Map<Long, List<Float>> {
    return normalizeVectors(entries).mapValues { it.value.toList() }
}

private fun normalizeVectors(entries: List<AnalysisEntry>): Map<Long, FloatArray> {
    val analyzed = entries.mapNotNull { entry -> entry.features?.let { entry to it } }
    if (analyzed.isEmpty()) return emptyMap()
    val featureCount = analyzed.maxOf { it.second.size }
    if (featureCount == 0) return emptyMap()
    val means = DoubleArray(featureCount)
    val counts = IntArray(featureCount)
    for ((_, features) in analyzed) {
        for (i in 0 until featureCount) {
            means[i] += features.getOrNull(i)?.toDouble() ?: continue
            counts[i] += 1
        }
    }
    for (i in 0 until featureCount) {
        if (counts[i] != 0) means[i] /= counts[i]
    }
    val squaredDeviations = DoubleArray(featureCount)
    for ((_, features) in analyzed) {
        for (i in 0 until featureCount) {
            val value = features.getOrNull(i)?.toDouble() ?: continue
            val deviation = value - means[i]
            squaredDeviations[i] += deviation * deviation
        }
    }
    val stds =
        DoubleArray(featureCount) { i ->
            if (counts[i] == 0) 0.0 else sqrt(squaredDeviations[i] / counts[i])
        }
    return analyzed.associate { (entry, features) ->
        val normalized =
            FloatArray(featureCount) { i ->
                val value = features.getOrNull(i)?.toDouble() ?: 0.0
                val std = stds[i]
                (if (counts[i] == 0 || std == 0.0) 0.0 else (value - means[i]) / std).toFloat()
            }
        entry.id to normalized
    }
}

/**
 * Finds the tracks most similar to [seed]. The seed itself is always first in the result, followed
 * by up to [count] candidates sorted by distance.
 */
fun recommend(
    seed: Track,
    libraryIndex: LibraryIndex,
    analysisIndex: AnalysisIndex,
    excludeIds: Set<Long> = emptySet(),
    count: Int = 50,
    metric: RecommendationMetric = RecommendationMetric.EUCLIDEAN,
    history: ListeningHistory = ListeningHistory(),
    now: Long = System.currentTimeMillis(),
    useNegativeFeedback: Boolean = false,
): List<Track> {
    if (analysisIndex.entries[seed.id]?.features == null) return emptyList()
    val candidates =
        libraryIndex.tracks.values.filter { track ->
            track.id != seed.id &&
                track.id !in excludeIds &&
                analysisIndex.entries[track.id]?.features != null &&
                isRecommendable(track, history, useNegativeFeedback)
        }
    if (candidates.isEmpty()) return emptyList()
    val space = analyzeSpace(analysisIndex, libraryIndex, metric)
    val seedEntry = analysisIndex.entries.getValue(seed.id)
    val seedVector = space.vectorFor(seed.id, checkNotNull(seedEntry.features))
    val rankingWeights =
        learnRankingWeights(
            history,
            libraryIndex,
            analysisIndex,
            space,
            metric,
            useNegativeFeedback,
        )
    val scored = candidates.map { track ->
        val features = checkNotNull(analysisIndex.entries.getValue(track.id).features)
        val candidateVector = space.vectorFor(track.id, features)
        val stats = history.entries[track.id]
        val trackDistance = distance(metric, seed, track, seedVector, candidateVector)
        ScoredTrack(
            track = track,
            distance = trackDistance,
            transitionScore = transitionAffinity(history, seed.id, track.id),
            learnedScore =
                rankingWeights?.let {
                    rankScore(it, rankingFeatures(seed, track, trackDistance, stats))
                } ?: 0.0,
            albumKey = track.albumKey,
            listeningStats = stats,
        )
    }
    return listOf(seed) +
        rerankDiverse(
            scored = scored,
            count = count,
            maxTracksPerArtist = null,
            contextTracks = listOf(seed),
            now = now,
            useNegativeFeedback = useNegativeFeedback,
        )
}

/**
 * Builds a "daily mix" out of [seeds] (e.g. the liked tracks). Each candidate is scored by its
 * distance to the nearest seed and at most [maxTracksPerArtist] tracks per artist are kept, so the
 * mix never collapses onto one artist even with the plain metrics.
 */
fun recommendFromSeeds(
    seeds: List<Track>,
    libraryIndex: LibraryIndex,
    analysisIndex: AnalysisIndex,
    count: Int = 50,
    metric: RecommendationMetric = RecommendationMetric.EUCLIDEAN,
    maxTracksPerArtist: Int = 5,
    history: ListeningHistory = ListeningHistory(),
    now: Long = System.currentTimeMillis(),
    useNegativeFeedback: Boolean = false,
): List<Track> {
    if (seeds.isEmpty()) return emptyList()
    val validSeeds = seeds.filter { analysisIndex.entries[it.id]?.features != null }
    if (validSeeds.isEmpty()) return emptyList()
    val seedIds = validSeeds.map { it.id }.toSet()
    val candidates =
        libraryIndex.tracks.values.filter { track ->
            track.id !in seedIds &&
                analysisIndex.entries[track.id]?.features != null &&
                isRecommendable(track, history, useNegativeFeedback)
        }
    if (candidates.isEmpty()) return emptyList()
    val space = analyzeSpace(analysisIndex, libraryIndex, metric)
    val seedVectors = validSeeds.map { seed ->
        val features = checkNotNull(analysisIndex.entries.getValue(seed.id).features)
        space.vectorFor(seed.id, features)
    }
    val rankingWeights =
        learnRankingWeights(
            history,
            libraryIndex,
            analysisIndex,
            space,
            metric,
            useNegativeFeedback,
        )
    val scored = candidates.map { candidate ->
        val features = checkNotNull(analysisIndex.entries.getValue(candidate.id).features)
        val candidateVector = space.vectorFor(candidate.id, features)
        val stats = history.entries[candidate.id]
        var best = Double.MAX_VALUE
        var bestSeed: Track? = null
        var transition = 0.0
        for (i in validSeeds.indices) {
            val d =
                distance(
                    metric,
                    validSeeds[i],
                    candidate,
                    seedVectors[i],
                    candidateVector,
                )
            if (d < best) {
                best = d
                bestSeed = validSeeds[i]
            }
            transition =
                maxOf(transition, transitionAffinity(history, validSeeds[i].id, candidate.id))
        }
        ScoredTrack(
            track = candidate,
            distance = best,
            transitionScore = transition,
            learnedScore =
                if (rankingWeights != null && bestSeed != null) {
                    rankScore(rankingWeights, rankingFeatures(bestSeed, candidate, best, stats))
                } else {
                    0.0
                },
            albumKey = candidate.albumKey,
            listeningStats = stats,
        )
    }
    return rerankDiverse(
        scored = scored,
        count = count,
        maxTracksPerArtist = maxTracksPerArtist,
        contextTracks = validSeeds,
        now = now,
        useNegativeFeedback = useNegativeFeedback,
    )
}

// --- Shared scoring --------------------------------------------------------

/**
 * Precomputes everything that only depends on the whole library (normalization and, for the C
 * metric, the PCA projection) so it can be shared between [recommend] and [recommendFromSeeds].
 */
private data class RecommendationSpace(
    private val normalized: Map<Long, RecommendationVector>?,
    private val pcaProjection: Map<Long, RecommendationVector>?,
    private val metric: RecommendationMetric,
) {
    /**
     * The vector used for distance computation for the track with id [id]: the normalized vector,
     * or for the C metric its projection onto the principal components, falling back to the raw
     * features when normalization isn't available.
     */
    fun vectorFor(id: Long, rawFeatures: List<Float>): RecommendationVector {
        if (metric == RecommendationMetric.PCA) {
            return pcaProjection?.get(id)
                ?: normalized?.get(id)
                ?: RecommendationVector.of(rawFeatures.toFloatArray())
        }
        return normalized?.get(id) ?: RecommendationVector.of(rawFeatures.toFloatArray())
    }
}

private fun analyzeSpace(
    analysisIndex: AnalysisIndex,
    libraryIndex: LibraryIndex,
    metric: RecommendationMetric,
): RecommendationSpace {
    return RecommendationSpaceCache.get(analysisIndex, libraryIndex, metric)
}

/**
 * Normalization and PCA only depend on the analyzed library, not on the seed track. Cache them for
 * the current immutable analysis/library snapshots so repeated radio clicks and Daily mix rebuilds
 * do not recompute the whole space every time.
 */
private object RecommendationSpaceCache {
    private var cachedAnalysisIndex: AnalysisIndex? = null
    private var cachedLibraryIndex: LibraryIndex? = null
    private var cachedNormalizedRaw: Map<Long, FloatArray>? = null
    private var cachedNormalized: Map<Long, RecommendationVector>? = null
    private var cachedPca: Map<Long, RecommendationVector>? = null
    private var pcaComputed = false

    @Synchronized
    fun get(
        analysisIndex: AnalysisIndex,
        libraryIndex: LibraryIndex,
        metric: RecommendationMetric,
    ): RecommendationSpace {
        if (cachedAnalysisIndex !== analysisIndex || cachedLibraryIndex !== libraryIndex) {
            val analyzed =
                analysisIndex.entries.values.filter { entry ->
                    entry.features != null && libraryIndex.tracks.containsKey(entry.id)
                }
            val normalizedRaw =
                if (analyzed.size >= NORMALIZATION_MIN_TRACKS) normalizeVectors(analyzed) else null
            cachedNormalizedRaw = normalizedRaw
            cachedNormalized = normalizedRaw?.mapValues { (_, values) ->
                RecommendationVector.of(values)
            }
            cachedPca = null
            pcaComputed = false
            cachedAnalysisIndex = analysisIndex
            cachedLibraryIndex = libraryIndex
        }
        if (metric == RecommendationMetric.PCA && !pcaComputed) {
            cachedPca =
                cachedNormalizedRaw
                    ?.let { pcaProject(it, PCA_COMPONENT_COUNT) }
                    ?.mapValues { (_, values) -> RecommendationVector.of(values) }
            pcaComputed = true
        }
        return RecommendationSpace(
            cachedNormalized,
            if (metric == RecommendationMetric.PCA) cachedPca else null,
            metric,
        )
    }
}

private data class ScoredTrack(
    val track: Track,
    val distance: Double,
    val transitionScore: Double,
    val learnedScore: Double,
    val albumKey: AlbumKey?,
    val listeningStats: TrackListeningStats?,
)

private fun distance(
    metric: RecommendationMetric,
    seed: Track,
    candidate: Track,
    seedVector: RecommendationVector,
    candidateVector: RecommendationVector,
): Double {
    return when (metric) {
        RecommendationMetric.EUCLIDEAN ->
            euclideanDistance(seedVector.values, candidateVector.values)
        RecommendationMetric.COSINE -> cosineDistance(seedVector, candidateVector)
        RecommendationMetric.PCA -> euclideanDistance(seedVector.values, candidateVector.values)
        RecommendationMetric.ARTIST_BLEND ->
            artistBlendedDistance(seed, candidate, cosineDistance(seedVector, candidateVector))
    }
}

private fun euclideanDistance(a: FloatArray, b: FloatArray): Double {
    var sum = 0.0
    for (i in 0 until minOf(a.size, b.size)) {
        val deviation = (a[i] - b[i]).toDouble()
        sum += deviation * deviation
    }
    return sqrt(sum)
}

private fun cosineDistance(a: RecommendationVector, b: RecommendationVector): Double {
    val aValues = a.values
    val bValues = b.values
    val length = minOf(aValues.size, bValues.size)
    var dot = 0.0
    if (aValues.size == bValues.size) {
        for (i in 0 until length) {
            dot += aValues[i].toDouble() * bValues[i].toDouble()
        }
        val magnitude = a.normSqrt * b.normSqrt
        if (magnitude == 0.0) return Double.MAX_VALUE
        val similarity = dot / magnitude
        return 1.0 - similarity.coerceIn(-1.0, 1.0)
    }
    var normA = 0.0
    var normB = 0.0
    for (i in 0 until length) {
        val x = aValues[i].toDouble()
        val y = bValues[i].toDouble()
        dot += x * y
        normA += x * x
        normB += y * y
    }
    val magnitude = sqrt(normA) * sqrt(normB)
    if (magnitude == 0.0) return Double.MAX_VALUE
    val similarity = dot / magnitude
    return 1.0 - similarity.coerceIn(-1.0, 1.0)
}

// --- C: PCA via a Jacobi eigensolver ---------------------------------------

private const val PCA_COMPONENT_COUNT = 6
private const val PCA_JACOBI_SWEEPS = 40
private const val PCA_CONVERGENCE = 1e-12

/**
 * Projects the normalized feature vectors onto their top [componentCount] principal components
 * using a compact Jacobi eigensolver (~40 lines). Keys are track ids; values are the coordinates in
 * the reduced space. The noisier tail of the feature vector is dropped entirely.
 */
private fun pcaProject(
    normalized: Map<Long, FloatArray>,
    componentCount: Int,
): Map<Long, FloatArray>? {
    if (normalized.isEmpty()) return null
    val dim = normalized.values.first().size
    val count = normalized.size

    val covariance = Array(dim) { DoubleArray(dim) }
    val means = DoubleArray(dim)
    normalized.values.forEach { vector ->
        for (i in 0 until dim) means[i] += vector.getOrElse(i) { 0f }.toDouble()
    }
    for (i in 0 until dim) means[i] /= count
    normalized.values.forEach { vector ->
        val centered = DoubleArray(dim) { i -> vector.getOrElse(i) { 0f }.toDouble() - means[i] }
        for (i in 0 until dim) {
            for (j in 0 until dim) covariance[i][j] += centered[i] * centered[j]
        }
    }
    for (i in 0 until dim) for (j in 0 until dim) covariance[i][j] /= count

    // Jacobi rotation sweeps. Afterwards the diagonal of the covariance holds the eigenvalues and
    // the columns of v hold the corresponding eigenvectors.
    val v = Array(dim) { i -> DoubleArray(dim) { j -> if (i == j) 1.0 else 0.0 } }
    for (sweep in 0 until PCA_JACOBI_SWEEPS) {
        var p = -1
        var q = -1
        var maxOff = 0.0
        for (i in 0 until dim) {
            for (j in i + 1 until dim) {
                val a = abs(covariance[i][j])
                if (a > maxOff) {
                    maxOff = a
                    p = i
                    q = j
                }
            }
        }
        if (p < 0 || maxOff < PCA_CONVERGENCE) break
        val phi = 0.5 * atan2(2 * covariance[p][q], covariance[q][q] - covariance[p][p])
        val c = cos(phi)
        val s = sin(phi)
        val app = covariance[p][p]
        val aqq = covariance[q][q]
        val apq = covariance[p][q]
        for (k in 0 until dim) {
            val akp = covariance[k][p]
            val akq = covariance[k][q]
            covariance[k][p] = c * akp - s * akq
            covariance[k][q] = s * akp + c * akq
        }
        covariance[p][p] = c * c * app - 2 * s * c * apq + s * s * aqq
        covariance[q][q] = s * s * app + 2 * s * c * apq + c * c * aqq
        covariance[p][q] = 0.0
        covariance[q][p] = 0.0
        for (k in 0 until dim) {
            covariance[p][k] = covariance[k][p]
            covariance[q][k] = covariance[k][q]
            val vkp = v[k][p]
            val vkq = v[k][q]
            v[k][p] = c * vkp - s * vkq
            v[k][q] = s * vkp + c * vkq
        }
    }

    val selected =
        (0 until dim).sortedByDescending { covariance[it][it] }.take(minOf(componentCount, dim))
    return normalized.mapValues { (_, vector) ->
        FloatArray(selected.size) { componentIndex ->
            val k = selected[componentIndex]
            var projection = 0.0
            for (i in 0 until dim) {
                projection += (vector.getOrElse(i) { 0f }.toDouble() - means[i]) * v[i][k]
            }
            projection.toFloat()
        }
    }
}

// --- G: Genre/artist blend --------------------------------------------------

private const val ARTIST_BLEND_SHARED_ARTIST_WEIGHT = 0.75
private const val ARTIST_BLEND_SHARED_GENRE_WEIGHT = 0.25

/**
 * Nudges [baseDistance]: sharing a genre pulls the pair slightly closer, while sharing an artist
 * pushes it apart, so a radio session wanders across artists instead of stacking the same one all
 * the way down.
 */
private fun artistBlendedDistance(seed: Track, candidate: Track, baseDistance: Double): Double {
    val sharedArtists = seed.artists.count { it in candidate.artists }
    val sharedGenres = seed.genres.count { it in candidate.genres }
    return baseDistance + sharedArtists * ARTIST_BLEND_SHARED_ARTIST_WEIGHT -
        sharedGenres * ARTIST_BLEND_SHARED_GENRE_WEIGHT
}

// --- Diversity reranking and personalization ---------------------------------

private const val DIVERSITY_ARTIST_PENALTY = 0.75
private const val DIVERSITY_ALBUM_PENALTY = 0.35
private const val DIVERSITY_GENRE_PENALTY = 0.1
private const val DIVERSITY_MAX_SHARED_GENRES = 3
private const val RECENT_PLAY_COOLDOWN_MILLIS = 6 * 60 * 60 * 1000L
private const val RECENT_PLAY_PENALTY = 0.8
private const val SKIP_RATE_PENALTY = 0.5
private const val PLAY_COUNT_BONUS = 0.04
private const val COMPLETION_LOW_PENALTY = 0.6
private const val COMPLETION_HIGH_BONUS = 0.8
private const val DISLIKE_PENALTY = 5.0
private const val TRANSITION_SCORE_WEIGHT = 0.5

// Learned ranker: a tiny logistic model over similarity/metadata/popularity features. It is
// trained from observed transitions (positive) and sampled non-transitions (negative), and only
// contributes a small nudge so sparse history can't overwhelm the content-based ranking.
private const val LEARNED_SCORE_WEIGHT = 0.1
private const val RANKING_FEATURE_COUNT = 6
private const val RANKING_ITERATIONS = 200
private const val RANKING_LEARNING_RATE = 0.1
private const val RANKING_L2 = 1e-3
private const val MIN_RANKING_POSITIVES = 15
private const val MAX_RANKING_POSITIVES = 300
private const val RANKING_NEGATIVES_PER_POSITIVE = 2

/** Explicit feedback wins over similarity: never recommend disliked tracks or banned artists. */
private fun isRecommendable(
    track: Track,
    history: ListeningHistory,
    useNegativeFeedback: Boolean,
): Boolean {
    if (!useNegativeFeedback) return true
    if (history.entries[track.id]?.disliked == true) return false
    return track.artists.none { it in history.bannedArtists }
}

/** How strongly [toId] tends to follow [fromId], normalized to 0..1 per source track. */
private fun transitionAffinity(history: ListeningHistory, fromId: Long, toId: Long): Double {
    val outgoing = history.transitions[fromId] ?: return 0.0
    val count = outgoing[toId] ?: return 0.0
    val max = outgoing.values.maxOrNull()?.coerceAtLeast(1) ?: 1
    return count.toDouble() / max
}

/** Feature vector for a (seed, candidate) pair, consumed by the learned ranker. */
private fun rankingFeatures(
    seed: Track,
    candidate: Track,
    distance: Double,
    stats: TrackListeningStats?,
): DoubleArray {
    val similarity = if (distance.isFinite()) 1.0 / (1.0 + distance) else 0.0
    val sharedArtists = seed.artists.count { it in candidate.artists }
    val sharedGenres = seed.genres.count { it in candidate.genres }
    val plays = stats?.playCount ?: 0
    val skips = stats?.skipCount ?: 0
    return doubleArrayOf(
        1.0,
        similarity,
        if (sharedArtists > 0) 1.0 else 0.0,
        minOf(sharedGenres, 3) / 3.0,
        minOf(plays, 10) / 10.0,
        skips.toDouble() / (plays + skips + 1),
    )
}

private fun rankScore(weights: DoubleArray, features: DoubleArray): Double {
    var score = 0.0
    for (i in 0 until minOf(weights.size, features.size)) score += weights[i] * features[i]
    return score
}

/** Trains a tiny L2-regularized logistic model. Exposed for unit tests. */
internal fun trainLogisticWeights(samples: List<Pair<DoubleArray, Double>>): DoubleArray? {
    if (samples.size < 2) return null
    val featureCount = samples.first().first.size
    if (featureCount != RANKING_FEATURE_COUNT) return null
    if (samples.any { it.first.size != featureCount }) return null
    val weights = DoubleArray(featureCount)
    repeat(RANKING_ITERATIONS) {
        val gradients = DoubleArray(featureCount)
        for ((features, label) in samples) {
            val probability = 1.0 / (1.0 + exp(-rankScore(weights, features)))
            val error = label - probability
            for (i in 0 until featureCount) gradients[i] += error * features[i]
        }
        for (i in 0 until featureCount) {
            weights[i] +=
                RANKING_LEARNING_RATE * (gradients[i] / samples.size - RANKING_L2 * weights[i])
        }
    }
    return weights.takeIf { weights -> weights.all { it.isFinite() && abs(it) < 20.0 } }
}

private fun learnRankingWeights(
    history: ListeningHistory,
    libraryIndex: LibraryIndex,
    analysisIndex: AnalysisIndex,
    space: RecommendationSpace,
    metric: RecommendationMetric,
    useNegativeFeedback: Boolean,
): DoubleArray? {
    val tracks = libraryIndex.tracks
    val positives = ArrayList<Pair<Long, Long>>()
    for ((from, edges) in history.transitions) {
        if (tracks[from] == null) continue
        for ((to, count) in edges) {
            if (tracks[to] == null) continue
            repeat(minOf(count, 3)) { positives.add(from to to) }
            if (positives.size >= MAX_RANKING_POSITIVES) break
        }
        if (positives.size >= MAX_RANKING_POSITIVES) break
    }
    if (positives.size < MIN_RANKING_POSITIVES) return null

    val candidates = tracks.values.toList()
    val samples = ArrayList<Pair<DoubleArray, Double>>(positives.size * 3)
    for ((fromId, toId) in positives) {
        val from = tracks[fromId] ?: continue
        val to = tracks[toId] ?: continue
        val fromFeatures = analysisIndex.entries[fromId]?.features ?: continue
        val toFeatures = analysisIndex.entries[toId]?.features ?: continue
        val fromVector = space.vectorFor(fromId, fromFeatures)
        val toVector = space.vectorFor(toId, toFeatures)
        samples.add(
            rankingFeatures(
                from,
                to,
                distance(metric, from, to, fromVector, toVector),
                history.entries[toId],
            ) to 1.0
        )

        val outgoing = history.transitions[fromId].orEmpty()
        val random = kotlin.random.Random((fromId * 31 + toId).toInt())
        var added = 0
        var attempts = 0
        while (added < RANKING_NEGATIVES_PER_POSITIVE && attempts < 20) {
            attempts++
            val negative = candidates[random.nextInt(candidates.size)]
            if (
                negative.id == fromId ||
                    negative.id in outgoing ||
                    !isRecommendable(negative, history, useNegativeFeedback)
            ) {
                continue
            }
            val negativeFeatures = analysisIndex.entries[negative.id]?.features ?: continue
            val negativeVector = space.vectorFor(negative.id, negativeFeatures)
            samples.add(
                rankingFeatures(
                    from,
                    negative,
                    distance(metric, from, negative, fromVector, negativeVector),
                    history.entries[negative.id],
                ) to 0.0
            )
            added++
        }
    }
    return trainLogisticWeights(samples)
}

private class DiversityMetadata(
    val artistIds: IntArray,
    val albumId: Int,
    val genreIds: IntArray,
)

private fun rerankDiverse(
    scored: List<ScoredTrack>,
    count: Int,
    maxTracksPerArtist: Int?,
    contextTracks: List<Track>,
    now: Long,
    useNegativeFeedback: Boolean,
): List<Track> {
    if (count <= 0 || scored.isEmpty()) return emptyList()
    fun baseScore(track: ScoredTrack): Double =
        -track.distance +
            TRANSITION_SCORE_WEIGHT * track.transitionScore +
            LEARNED_SCORE_WEIGHT * track.learnedScore
    val sorted = scored.sortedByDescending { baseScore(it) }
    val finiteScores =
        sorted.map { abs(baseScore(it)) }.filter { it.isFinite() }.sorted()
    val median = if (finiteScores.isEmpty()) 0.0 else finiteScores[finiteScores.size / 2]
    val penaltyScale = (abs(median) * 0.5).coerceAtLeast(1e-6)

    // Resolve artist/album/genre strings to compact integer IDs once instead of hashing strings
    // inside the selection loop. This keeps reranking free of per-candidate allocations.
    val artistIds = HashMap<String, Int>()
    val albumIds = HashMap<AlbumKey, Int>()
    val genreIds = HashMap<String, Int>()
    fun artistId(name: String): Int = artistIds.getOrPut(name) { artistIds.size }
    fun albumId(key: AlbumKey?): Int =
        if (key == null) -1 else albumIds.getOrPut(key) { albumIds.size }
    fun genreId(name: String): Int = genreIds.getOrPut(name) { genreIds.size }

    val contextMetadata = contextTracks.map { track ->
        DiversityMetadata(
            artistIds = track.artists.map(::artistId).toIntArray(),
            albumId = albumId(track.albumKey),
            genreIds = track.genres.map(::genreId).toIntArray(),
        )
    }

    val candidateCount = sorted.size
    val totalArtistReferences = sorted.sumOf { it.track.artists.size }
    val totalGenreReferences = sorted.sumOf { it.track.genres.size }
    val artistOffsets = IntArray(candidateCount + 1)
    val genreOffsets = IntArray(candidateCount + 1)
    val artistFlat = IntArray(totalArtistReferences)
    val genreFlat = IntArray(totalGenreReferences)
    val candidateAlbumIds = IntArray(candidateCount) { -1 }
    val personalizationBonuses =
        DoubleArray(candidateCount) { index ->
            personalizationPenalty(sorted[index].listeningStats, now, useNegativeFeedback)
        }

    var artistPosition = 0
    var genrePosition = 0
    for (index in 0 until candidateCount) {
        val track = sorted[index].track
        artistOffsets[index] = artistPosition
        for (artist in track.artists) {
            artistFlat[artistPosition++] = artistId(artist)
        }
        genreOffsets[index] = genrePosition
        for (genre in track.genres) {
            genreFlat[genrePosition++] = genreId(genre)
        }
        candidateAlbumIds[index] = albumId(sorted[index].albumKey)
    }
    artistOffsets[candidateCount] = artistPosition
    genreOffsets[candidateCount] = genrePosition

    val selected = BooleanArray(candidateCount)
    val selectedTracks = ArrayList<Track>(count)
    val selectedArtist = BooleanArray(artistIds.size)
    val selectedAlbum = BooleanArray(albumIds.size)
    val selectedGenreCounts = IntArray(genreIds.size)
    val artistCounts = IntArray(artistIds.size)

    fun addContextMetadata(metadata: DiversityMetadata, countArtist: Boolean) {
        for (id in metadata.artistIds) {
            selectedArtist[id] = true
            if (countArtist) artistCounts[id]++
        }
        if (metadata.albumId >= 0) selectedAlbum[metadata.albumId] = true
        for (id in metadata.genreIds) selectedGenreCounts[id]++
    }
    for (metadata in contextMetadata) addContextMetadata(metadata, countArtist = false)

    while (selectedTracks.size < count) {
        var bestIndex = -1
        var bestScore = Double.NEGATIVE_INFINITY
        for (index in 0 until candidateCount) {
            if (selected[index]) continue

            val artistStart = artistOffsets[index]
            val artistEnd = artistOffsets[index + 1]
            if (maxTracksPerArtist != null) {
                var reachedCap = false
                for (position in artistStart until artistEnd) {
                    if (artistCounts[artistFlat[position]] >= maxTracksPerArtist) {
                        reachedCap = true
                        break
                    }
                }
                if (reachedCap) continue
            }

            var penalty = 0.0
            for (position in artistStart until artistEnd) {
                if (selectedArtist[artistFlat[position]]) {
                    penalty += DIVERSITY_ARTIST_PENALTY
                    break
                }
            }
            val album = candidateAlbumIds[index]
            if (album >= 0 && selectedAlbum[album]) penalty += DIVERSITY_ALBUM_PENALTY
            val genreStart = genreOffsets[index]
            val genreEnd = genreOffsets[index + 1]
            if (genreStart < genreEnd) {
                var shared = 0
                for (position in genreStart until genreEnd) {
                    shared += selectedGenreCounts[genreFlat[position]]
                }
                if (shared > DIVERSITY_MAX_SHARED_GENRES) {
                    shared = DIVERSITY_MAX_SHARED_GENRES
                }
                if (shared > 0) penalty += shared * DIVERSITY_GENRE_PENALTY
            }
            val score =
                baseScore(sorted[index]) -
                    penaltyScale * (penalty + personalizationBonuses[index])
            if (bestIndex == -1 || score > bestScore) {
                bestIndex = index
                bestScore = score
            }
        }
        if (bestIndex == -1) break
        selected[bestIndex] = true
        val track = sorted[bestIndex].track
        selectedTracks.add(track)
        for (position in artistOffsets[bestIndex] until artistOffsets[bestIndex + 1]) {
            val id = artistFlat[position]
            selectedArtist[id] = true
            artistCounts[id]++
        }
        val album = candidateAlbumIds[bestIndex]
        if (album >= 0) selectedAlbum[album] = true
        for (position in genreOffsets[bestIndex] until genreOffsets[bestIndex + 1]) {
            selectedGenreCounts[genreFlat[position]]++
        }
    }
    return selectedTracks
}

private fun personalizationPenalty(
    stats: TrackListeningStats?,
    now: Long,
    useNegativeFeedback: Boolean,
): Double {
    if (stats == null) return 0.0
    var penalty = 0.0
    if (
        stats.lastPlayedAt > 0 &&
            now >= stats.lastPlayedAt &&
            now - stats.lastPlayedAt < RECENT_PLAY_COOLDOWN_MILLIS
    ) {
        penalty += RECENT_PLAY_PENALTY
    }
    if (stats.skipCount > 0) {
        val attempts = stats.playCount + stats.skipCount
        penalty += stats.skipCount.toDouble() / attempts.coerceAtLeast(1) * SKIP_RATE_PENALTY
    }
    if (stats.playCount > 0) {
        val completion = stats.averageCompletion.toDouble()
        if (completion < 0.5) penalty += (0.5 - completion) * COMPLETION_LOW_PENALTY
        else if (completion > 0.8) penalty -= (completion - 0.8) * COMPLETION_HIGH_BONUS
    }
    if (useNegativeFeedback && stats.disliked) penalty += DISLIKE_PENALTY
    penalty -= minOf(stats.playCount, 10) * PLAY_COUNT_BONUS
    return penalty
}
