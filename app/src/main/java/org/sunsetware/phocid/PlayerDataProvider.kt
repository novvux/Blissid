package org.sunsetware.phocid

import android.app.ActivityManager
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.Process
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * Allowlist for the documents exposed by [PlayerDataProvider].
 *
 * Only the CBOR documents the player persists in its private files directory, and their
 * temporary/backup/corrupted siblings, are reachable. Everything else (Coil's image cache, the
 * analysis PCM cache, arbitrary private paths) stays private.
 */
internal object PlayerDataFiles {
    val baseNames =
        setOf(
            PREFERENCES_FILE_NAME,
            PLAYLISTS_FILE_NAME,
            TRACK_INDEX_FILE_NAME,
            TRACK_SCAN_CHECKPOINT_FILE_NAME,
            PLAYER_STATE_FILE_NAME,
            UI_STATE_FILE_NAME,
            ANALYSIS_INDEX_FILE_NAME,
            ANALYSIS_JOURNAL_FILE_NAME,
            LISTENING_HISTORY_FILE_NAME,
        )
    val suffixes = listOf("", ".tmp", ".bak", ".corrupt")

    fun isAllowed(name: String?): Boolean {
        if (name.isNullOrEmpty()) return false
        if (name.contains('/') || name.contains('\\') || name.contains("..")) return false
        if (baseNames.contains(name)) return true
        return suffixes.any { suffix ->
            suffix.isNotEmpty() &&
                name.endsWith(suffix) &&
                baseNames.contains(name.removeSuffix(suffix))
        }
    }

    fun existingFiles(directory: File): List<String> =
        directory.listFiles()?.filter { it.isFile && isAllowed(it.name) }?.map { it.name }?.sorted()
            ?: emptyList()
}

/**
 * Signature-protected access to the player's private data files.
 *
 * Reads are always allowed to a holder of the signature permission. Writes, renames and deletes are
 * refused while the main player process is alive, because its SaveManagers could overwrite external
 * changes.
 *
 * This runs in the separate `:bridge` process (see the manifest), so the main process can be
 * detected with [ActivityManager]. Only the known document names and their .tmp/.bak/.corrupt
 * siblings are exposed. The Coil image cache and the analysis PCM cache are not reachable.
 */
class PlayerDataProvider : ContentProvider() {
    private fun filesDir(context: Context): File = context.filesDir

    /**
     * Whether the main player process (not this `:bridge` process) is alive.
     *
     * Unprivileged apps only see their own processes in [ActivityManager.runningAppProcesses],
     * which is exactly what is needed here. Any failure is treated as "running" so writes stay
     * blocked when detection is impossible.
     */
    private fun mainProcessRunning(context: Context): Boolean {
        val manager = context.getSystemService(ActivityManager::class.java) ?: return true
        val processes = manager.runningAppProcesses ?: return true
        val myPid = Process.myPid()
        // If our own process is missing, the list cannot be trusted.
        if (processes.none { it.pid == myPid }) return true
        return processes.any { it.pid != myPid && it.processName == context.packageName }
    }

    private fun requireWritable(context: Context) {
        if (mainProcessRunning(context)) {
            throw IllegalStateException(
                "Blissid is running; stop it before writing through the bridge",
            )
        }
    }

    override fun onCreate(): Boolean = true

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? = null

    override fun getType(uri: Uri): String = "application/octet-stream"

    override fun insert(uri: Uri, values: ContentValues?): Uri? =
        throw UnsupportedOperationException("insert is not supported")

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("use call('delete')")

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException("use call('rename')")

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val context = context ?: throw FileNotFoundException("No context")
        val name = uri.lastPathSegment
        if (!PlayerDataFiles.isAllowed(name)) {
            throw FileNotFoundException("Not an exposed player file: $name")
        }
        val file = File(filesDir(context), name!!)
        val flags =
            when (mode) {
                "r" -> ParcelFileDescriptor.MODE_READ_ONLY
                "w",
                "wt" -> {
                    requireWritable(context)
                    ParcelFileDescriptor.MODE_WRITE_ONLY or
                        ParcelFileDescriptor.MODE_CREATE or
                        ParcelFileDescriptor.MODE_TRUNCATE
                }
                "wa" -> {
                    requireWritable(context)
                    ParcelFileDescriptor.MODE_WRITE_ONLY or
                        ParcelFileDescriptor.MODE_CREATE or
                        ParcelFileDescriptor.MODE_APPEND
                }
                else -> throw IllegalArgumentException("Unsupported mode: $mode")
            }
        return ParcelFileDescriptor.open(file, flags)
    }

    @Synchronized
    override fun call(method: String, arg: String?, extras: Bundle?): Bundle? {
        val context = context ?: return null
        return when (method) {
            "playerRunning" -> Bundle().apply { putBoolean("running", mainProcessRunning(context)) }
            "list" ->
                Bundle().apply {
                    putStringArrayList(
                        "files",
                        ArrayList(PlayerDataFiles.existingFiles(filesDir(context))),
                    )
                }
            "exists" -> {
                if (!PlayerDataFiles.isAllowed(arg)) {
                    throw SecurityException("Not an exposed player file")
                }
                Bundle().apply { putBoolean("exists", File(filesDir(context), arg!!).isFile) }
            }
            "rename" -> {
                val from = extras?.getString("from")
                val to = extras?.getString("to")
                if (!PlayerDataFiles.isAllowed(from) || !PlayerDataFiles.isAllowed(to)) {
                    throw SecurityException("Not an exposed player file")
                }
                requireWritable(context)
                val source = File(filesDir(context), from!!)
                val target = File(filesDir(context), to!!)
                if (!source.isFile) throw FileNotFoundException("Missing: $from")
                try {
                    Files.move(
                        source.toPath(),
                        target.toPath(),
                        StandardCopyOption.REPLACE_EXISTING,
                    )
                } catch (ex: IOException) {
                    throw IllegalStateException("Rename failed: $from -> $to", ex)
                }
                null
            }
            "delete" -> {
                if (!PlayerDataFiles.isAllowed(arg)) {
                    throw SecurityException("Not an exposed player file")
                }
                requireWritable(context)
                val file = File(filesDir(context), arg!!)
                if (file.exists() && !file.delete()) throw IllegalStateException("Delete failed")
                null
            }
            else -> null
        }
    }
}
