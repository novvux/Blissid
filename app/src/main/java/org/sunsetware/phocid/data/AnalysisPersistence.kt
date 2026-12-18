@file:OptIn(ExperimentalSerializationApi::class)

package org.sunsetware.phocid.data

import android.content.Context
import android.util.Log
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.File
import java.io.FileOutputStream
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.cbor.Cbor
import kotlinx.serialization.decodeFromByteArray
import kotlinx.serialization.encodeToByteArray
import org.sunsetware.phocid.ANALYSIS_INDEX_FILE_NAME
import org.sunsetware.phocid.ANALYSIS_JOURNAL_FILE_NAME

private const val ANALYSIS_JOURNAL_MAGIC = 0x414E4A4C
private const val ANALYSIS_JOURNAL_VERSION = 1
private const val ANALYSIS_JOURNAL_MAX_RECORD_SIZE = 16 * 1024 * 1024

private val analysisJournalCbor = Cbor { ignoreUnknownKeys = true }
private val analysisEntryListSerializer = ListSerializer(AnalysisEntry.serializer())

fun analysisJournalFile(context: Context): File = File(context.filesDir, ANALYSIS_JOURNAL_FILE_NAME)

/**
 * Reads the append-only analysis journal. Each record contains a batch of entries; a process death
 * can only truncate the last record, and all previous records remain usable. Entries are returned
 * in the order they were appended, with later records overriding earlier ones.
 */
fun loadAnalysisJournal(context: Context): Map<Long, AnalysisEntry> {
    val file = analysisJournalFile(context)
    if (!file.isFile) return emptyMap()
    val entries = HashMap<Long, AnalysisEntry>()
    try {
        BufferedInputStream(file.inputStream()).use { buffered ->
            DataInputStream(buffered).use { input ->
                val magic =
                    try {
                        input.readInt()
                    } catch (_: EOFException) {
                        return emptyMap()
                    }
                if (magic != ANALYSIS_JOURNAL_MAGIC) return emptyMap()
                val version =
                    try {
                        input.readInt()
                    } catch (_: EOFException) {
                        return emptyMap()
                    }
                if (version != ANALYSIS_JOURNAL_VERSION) return emptyMap()
                while (true) {
                    val size =
                        try {
                            input.readInt()
                        } catch (_: EOFException) {
                            break
                        }
                    if (size <= 0 || size > ANALYSIS_JOURNAL_MAX_RECORD_SIZE) break
                    val bytes = ByteArray(size)
                    try {
                        input.readFully(bytes)
                    } catch (_: EOFException) {
                        break
                    }
                    val batch =
                        try {
                            analysisJournalCbor.decodeFromByteArray(
                                analysisEntryListSerializer,
                                bytes,
                            )
                        } catch (ex: Exception) {
                            Log.e("Phocid", "Can't read analysis journal record", ex)
                            break
                        }
                    for (entry in batch) entries[entry.id] = entry
                }
            }
        }
    } catch (ex: Exception) {
        Log.e("Phocid", "Can't load analysis journal", ex)
    }
    return entries
}

/** Appends completed analysis batches so progress survives the process being killed. */
class AnalysisJournalWriter private constructor(private val output: DataOutputStream) :
    AutoCloseable {
    private var closed = false

    @Synchronized
    fun append(entries: Collection<AnalysisEntry>) {
        if (closed || entries.isEmpty()) return
        try {
            val bytes =
                analysisJournalCbor.encodeToByteArray(
                    analysisEntryListSerializer,
                    entries.toList(),
                )
            output.writeInt(bytes.size)
            output.write(bytes)
            output.flush()
        } catch (ex: Exception) {
            Log.e("Phocid", "Can't append to analysis journal", ex)
            runCatching { close() }
        }
    }

    @Synchronized
    override fun close() {
        if (closed) return
        closed = true
        runCatching { output.close() }
    }

    companion object {
        fun open(context: Context): AnalysisJournalWriter? {
            val file = analysisJournalFile(context)
            return try {
                val isNew = !file.exists() || file.length() == 0L
                val output = DataOutputStream(BufferedOutputStream(FileOutputStream(file, true)))
                if (isNew) {
                    output.writeInt(ANALYSIS_JOURNAL_MAGIC)
                    output.writeInt(ANALYSIS_JOURNAL_VERSION)
                    output.flush()
                }
                AnalysisJournalWriter(output)
            } catch (ex: Exception) {
                Log.e("Phocid", "Can't open analysis journal", ex)
                null
            }
        }
    }
}

/**
 * Replaces the persisted snapshot with [index] and removes the journal. The journal is only deleted
 * after the snapshot has been written, so a crash in between merely replays idempotent entries on
 * the next launch.
 */
fun compactAnalysisIndex(context: Context, index: AnalysisIndex): Boolean {
    val saved = saveCbor<AnalysisIndex>(context, ANALYSIS_INDEX_FILE_NAME, false, index)
    if (saved) {
        val journal = analysisJournalFile(context)
        if (journal.exists() && !journal.delete()) {
            Log.w("Phocid", "Can't remove analysis journal after snapshot")
        }
    }
    return saved
}
