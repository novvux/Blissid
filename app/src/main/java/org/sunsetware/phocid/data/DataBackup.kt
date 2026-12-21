package org.sunsetware.phocid.data

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * A portable snapshot of the databases that can be backed up from the Data preferences screen. A
 * database is null when it is not part of the backup.
 */
@Serializable
data class DataBackup(
    val version: Int = DATA_BACKUP_VERSION,
    val appSettings: Preferences? = null,
    val userStatistics: ListeningHistory? = null,
    val recommendationCache: AnalysisIndex? = null,
)

const val DATA_BACKUP_VERSION = 1

/**
 * Keeps the backup format stable and compact: null databases are omitted while the version is
 * always written.
 */
@OptIn(ExperimentalSerializationApi::class)
val DataBackupJson = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
    encodeDefaults = true
}
