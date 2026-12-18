package org.sunsetware.phocid

import java.io.File
import org.assertj.core.api.Assertions.assertThat
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.sunsetware.phocid.data.AnalysisEntry
import org.sunsetware.phocid.data.AnalysisIndex
import org.sunsetware.phocid.data.AnalysisJournalWriter
import org.sunsetware.phocid.data.analysisJournalFile
import org.sunsetware.phocid.data.compactAnalysisIndex
import org.sunsetware.phocid.data.loadAnalysisJournal
import org.sunsetware.phocid.data.loadCbor

@RunWith(RobolectricTestRunner::class)
class AnalysisPersistenceTest {
    private val context
        get() = RuntimeEnvironment.getApplication()

    @Before
    @After
    fun clearPersistence() {
        analysisJournalFile(context).delete()
        File(context.filesDir, ANALYSIS_INDEX_FILE_NAME).delete()
        File(context.filesDir, "$ANALYSIS_INDEX_FILE_NAME.bak").delete()
    }

    @Test
    fun journal_roundTripAndTruncatedTailRecoversEarlierBatches() {
        val writer = requireNotNull(AnalysisJournalWriter.open(context))
        writer.append(listOf(entry(1, listOf(1f, 2f))))
        writer.append(listOf(entry(2, null, failed = true)))
        writer.close()

        // A process death can leave a partial final record behind.
        analysisJournalFile(context).appendBytes(byteArrayOf(0, 0, 0, 32, 1, 2, 3))

        val loaded = loadAnalysisJournal(context)
        assertThat(loaded.keys).containsExactlyInAnyOrder(1L, 2L)
        assertThat(loaded.getValue(1L).features).containsExactly(1f, 2f)
        assertThat(loaded.getValue(2L).failed).isTrue()
    }

    @Test
    fun laterJournalRecordOverridesEarlierEntryForSameTrack() {
        val writer = requireNotNull(AnalysisJournalWriter.open(context))
        writer.append(listOf(entry(1, null, failed = true)))
        writer.append(listOf(entry(1, listOf(3f, 4f))))
        writer.close()

        val loaded = loadAnalysisJournal(context)
        assertThat(loaded.getValue(1L).features).containsExactly(3f, 4f)
        assertThat(loaded.getValue(1L).failed).isFalse()
    }

    @Test
    fun compact_writesSnapshotAndRemovesJournal() {
        val writer = requireNotNull(AnalysisJournalWriter.open(context))
        writer.append(listOf(entry(1, listOf(1f, 2f)), entry(2, listOf(3f, 4f))))
        writer.close()
        val merged = AnalysisIndex(entries = loadAnalysisJournal(context))

        assertThat(compactAnalysisIndex(context, merged)).isTrue()
        assertThat(analysisJournalFile(context).exists()).isFalse()
        val saved = loadCbor<AnalysisIndex>(context, ANALYSIS_INDEX_FILE_NAME, false)
        assertThat(saved).isEqualTo(merged)
    }

    private fun entry(
        id: Long,
        features: List<Float>?,
        failed: Boolean = false,
    ) = AnalysisEntry(id = id, version = 1L, features = features, failed = failed)
}
