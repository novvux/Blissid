package org.sunsetware.phocid

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.cbor.Cbor
import org.assertj.core.api.Assertions.*
import org.junit.Test
import org.sunsetware.phocid.data.ListeningHistory
import org.sunsetware.phocid.data.Preferences
import org.sunsetware.phocid.data.effectiveListeningHistory
import org.sunsetware.phocid.data.effectiveRecommendationFeedbackEnabled

@OptIn(ExperimentalSerializationApi::class)
class ListeningHistoryTest {
    @Test
    fun recordPlayAndSkip_UpdateStatsAndRevision() {
        val history =
            ListeningHistory()
                .recordPlay(10L, 1000L)
                .recordPlay(10L, 2000L, completion = 0.5f)
                .recordSkip(20L, 3000L)
        assertThat(history.revision).isEqualTo(3L)
        assertThat(history.entries[10L]!!.playCount).isEqualTo(2)
        assertThat(history.entries[10L]!!.lastPlayedAt).isEqualTo(2000L)
        assertThat(history.entries[10L]!!.completionSum).isEqualTo(1.5f)
        assertThat(history.entries[10L]!!.averageCompletion).isEqualTo(0.75f)
        assertThat(history.entries[20L]!!.skipCount).isEqualTo(1)
        assertThat(history.entries[20L]!!.lastSkippedAt).isEqualTo(3000L)
    }

    @Test
    fun transitionsIgnoreSelfLoopsAndCountRepeats() {
        val history =
            ListeningHistory()
                .recordTransition(1L, 2L)
                .recordTransition(1L, 2L)
                .recordTransition(2L, 1L)
                .recordTransition(3L, 3L)
        assertThat(history.transitions[1L]).containsEntry(2L, 2)
        assertThat(history.transitions[2L]).containsEntry(1L, 1)
        assertThat(history.transitions).doesNotContainKey(3L)
        assertThat(history.revision).isEqualTo(3L)
    }

    @Test
    fun dislikesAndArtistBansAreRecorded() {
        val history =
            ListeningHistory()
                .setDisliked(7L, true)
                .banArtist("Artist")
                .banArtist("Artist")
                .unbanArtist("Artist")
        assertThat(history.entries[7L]!!.disliked).isTrue()
        assertThat(history.bannedArtists).isEmpty()
        assertThat(history.revision).isEqualTo(3L)
    }

    @Test
    fun statisticsPreference_GatesHistoryUsage() {
        val defaults = Preferences()
        assertThat(defaults.statisticsEnabled).isTrue()
        assertThat(defaults.recentPlaylistEnabled).isTrue()
        val history = ListeningHistory().recordPlay(1L, 1000L)
        assertThat(defaults.effectiveListeningHistory(history)).isSameAs(history)

        val disabled = Preferences(statisticsEnabled = false)
        assertThat(disabled.effectiveListeningHistory(history)).isEqualTo(ListeningHistory())
        assertThat(disabled.effectiveRecommendationFeedbackEnabled).isFalse()

        val feedbackOn = Preferences(recommendationFeedbackEnabled = true)
        assertThat(feedbackOn.effectiveRecommendationFeedbackEnabled).isTrue()
        val feedbackWithoutStats = feedbackOn.copy(statisticsEnabled = false)
        assertThat(feedbackWithoutStats.effectiveRecommendationFeedbackEnabled).isFalse()
    }

    @Test
    fun listeningHistory_CborRoundTrip() {
        val history =
            ListeningHistory()
                .recordPlay(42L, 1234L, completion = 0.4f)
                .recordSkip(7L, 5678L)
                .recordTransition(42L, 7L)
                .setDisliked(9L, true)
                .banArtist("Artist")
        val decoded =
            Cbor.decodeFromByteArray(
                ListeningHistory.serializer(),
                Cbor.encodeToByteArray(ListeningHistory.serializer(), history),
            )
        assertThat(decoded).isEqualTo(history)
    }
}
