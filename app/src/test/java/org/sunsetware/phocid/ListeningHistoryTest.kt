package org.sunsetware.phocid

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.cbor.Cbor
import org.assertj.core.api.Assertions.*
import org.junit.Test
import org.sunsetware.phocid.data.ListeningHistory

@OptIn(ExperimentalSerializationApi::class)
class ListeningHistoryTest {
    @Test
    fun recordPlayAndSkip_UpdateStatsAndRevision() {
        val history =
            ListeningHistory()
                .recordPlay(10L, 1000L)
                .recordPlay(10L, 2000L)
                .recordSkip(20L, 3000L)
        assertThat(history.revision).isEqualTo(3L)
        assertThat(history.entries[10L]!!.playCount).isEqualTo(2)
        assertThat(history.entries[10L]!!.lastPlayedAt).isEqualTo(2000L)
        assertThat(history.entries[20L]!!.skipCount).isEqualTo(1)
        assertThat(history.entries[20L]!!.lastSkippedAt).isEqualTo(3000L)
    }

    @Test
    fun listeningHistory_CborRoundTrip() {
        val history = ListeningHistory().recordPlay(42L, 1234L).recordSkip(7L, 5678L)
        val decoded =
            Cbor.decodeFromByteArray(
                ListeningHistory.serializer(),
                Cbor.encodeToByteArray(ListeningHistory.serializer(), history),
            )
        assertThat(decoded).isEqualTo(history)
    }
}
