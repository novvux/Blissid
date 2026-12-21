package org.sunsetware.phocid

import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.sunsetware.phocid.data.AnalysisEntry
import org.sunsetware.phocid.data.AnalysisIndex
import org.sunsetware.phocid.data.DataBackup
import org.sunsetware.phocid.data.DataBackupJson
import org.sunsetware.phocid.data.ListeningHistory
import org.sunsetware.phocid.data.Preferences

@RunWith(RobolectricTestRunner::class)
class DataBackupTest {
    @Test
    fun roundTripKeepsEveryDatabase() {
        val backup =
            DataBackup(
                appSettings = Preferences(charsetName = "UTF-8"),
                userStatistics = ListeningHistory().recordPlay(1L, 1000L),
                recommendationCache =
                    AnalysisIndex(mapOf(1L to AnalysisEntry(1L, 2L, listOf(0.5f, 0.25f)))),
            )

        val decoded =
            DataBackupJson.decodeFromString<DataBackup>(DataBackupJson.encodeToString(backup))

        assertThat(decoded).isEqualTo(backup)
    }

    @Test
    fun omittedDatabasesAreNotWritten() {
        val backup = DataBackup(userStatistics = ListeningHistory().recordSkip(3L, 5L))

        val encoded = DataBackupJson.encodeToString(backup)
        val decoded = DataBackupJson.decodeFromString<DataBackup>(encoded)

        assertThat(encoded).doesNotContain("appSettings").doesNotContain("recommendationCache")
        assertThat(encoded).contains("version")
        assertThat(decoded.appSettings).isNull()
        assertThat(decoded.recommendationCache).isNull()
        assertThat(decoded.userStatistics).isEqualTo(backup.userStatistics)
    }
}
