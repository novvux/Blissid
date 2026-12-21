package org.sunsetware.phocid

import kotlin.time.Duration.Companion.milliseconds
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.sunsetware.phocid.data.AnalysisEntry
import org.sunsetware.phocid.data.AnalysisIndex
import org.sunsetware.phocid.data.PortableRecommendations
import org.sunsetware.phocid.data.PortableTrackRecommendation
import org.sunsetware.phocid.data.Track
import org.sunsetware.phocid.data.buildPortableRecommendations
import org.sunsetware.phocid.data.integratePortableRecommendations

@RunWith(RobolectricTestRunner::class)
class PortableRecommendationsTest {
    @Test
    fun exportOnlyIncludesAnalyzedTracksWithNames() {
        val tracks = listOf(track(1, "First"), track(2, "Second"))
        val index =
            AnalysisIndex(
                mapOf(
                    1L to AnalysisEntry(1L, 1L, listOf(0.1f, 0.2f)),
                    2L to AnalysisEntry(2L, 1L, null),
                ),
            )

        val portable = buildPortableRecommendations(index, tracks)

        assertThat(portable.tracks).hasSize(1)
        assertThat(portable.tracks.single().title).isEqualTo("First")
        assertThat(portable.tracks.single().features).containsExactly(0.1f, 0.2f)
    }

    @Test
    fun integrationMatchesByNameAndOmitsMissingTracks() {
        val tracks = listOf(track(7, "Existing"))
        val portable =
            PortableRecommendations(
                tracks =
                    listOf(
                        PortableTrackRecommendation(
                            "Existing",
                            listOf("Artist"),
                            "Album",
                            1_000,
                            listOf(1f, 2f),
                        ),
                        PortableTrackRecommendation(
                            "Missing",
                            listOf("Artist"),
                            null,
                            1_000,
                            listOf(3f, 4f),
                        ),
                    ),
            )

        val result = integratePortableRecommendations(portable, AnalysisIndex(), tracks)

        assertThat(result.integrated).isEqualTo(1)
        assertThat(result.skipped).isEqualTo(1)
        assertThat(result.analysisIndex.entries[7L]?.features).containsExactly(1f, 2f)
    }

    @Test
    fun integrationUsesArtistAndDurationToDisambiguate() {
        val tracks =
            listOf(
                track(1, "Intro", listOf("First"), 10_000),
                track(2, "Intro", listOf("Second"), 60_000),
            )
        val portable =
            PortableRecommendations(
                tracks =
                    listOf(
                        PortableTrackRecommendation(
                            "Intro",
                            listOf("Second"),
                            null,
                            60_000,
                            listOf(5f),
                        ),
                    ),
            )

        val result = integratePortableRecommendations(portable, AnalysisIndex(), tracks)

        assertThat(result.integrated).isEqualTo(1)
        assertThat(result.analysisIndex.entries.keys).containsExactly(2L)
    }

    private fun track(
        id: Long,
        title: String,
        artists: List<String> = listOf("Artist"),
        durationMs: Long = 1_000,
    ): Track {
        return Track(
            id = id,
            path = "/music/$id.mp3",
            fileName = "$id.mp3",
            dateAdded = 0,
            version = 1,
            title = title,
            artists = artists,
            album = "Album",
            albumArtists = artists,
            genres = listOf("Genre"),
            year = 2020,
            trackNumber = id.toInt(),
            discNumber = 1,
            duration = durationMs.milliseconds,
            size = 1,
            format = "mp3",
            sampleRate = 44_100,
            bitRate = 320,
            bitDepth = 16,
            hasArtwork = false,
            vibrantColor = null,
            mutedColor = null,
            unsyncedLyrics = null,
            comment = null,
        )
    }
}
