package com.blissid.blissid_companion

import android.content.ContentUris
import android.content.ContentValues
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.Closeable
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class MainActivity : FlutterActivity() {
    companion object {
        private const val REQUEST_TREE = 1001
        private const val REQUEST_FILE = 1002
        private const val REQUEST_CREATE = 1003
        private const val REQUEST_FILES = 1004
    }

    private val io = Executors.newFixedThreadPool(2)
    private var pendingTreeResult: MethodChannel.Result? = null
    private var pendingFileResult: MethodChannel.Result? = null
    private var pendingCreateResult: MethodChannel.Result? = null
    private var pendingFilesResult: MethodChannel.Result? = null
    private val sessions = ConcurrentHashMap<Int, Closeable>()
    private val nextSessionId = AtomicInteger(1)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.novvux.blissid.companion/saf")
            .setMethodCallHandler { call, result -> handleSaf(call, result) }
    }

    private fun takeReadPermission(uri: Uri, flags: Int) {
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                flags and Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        } catch (_: SecurityException) {
        }
    }

    private fun takeWritePermission(uri: Uri, flags: Int) {
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION),
            )
        } catch (_: SecurityException) {
        }
    }

    @Deprecated("FlutterActivity does not expose Activity Result APIs")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val uri = data?.data
        when (requestCode) {
            REQUEST_TREE -> {
                val pending = pendingTreeResult
                pendingTreeResult = null
                if (resultCode == RESULT_OK && uri != null) {
                    takeWritePermission(uri, data?.flags ?: 0)
                    pending?.success(uri.toString())
                } else {
                    pending?.success(null)
                }
            }
            REQUEST_FILE -> {
                val pending = pendingFileResult
                pendingFileResult = null
                if (resultCode == RESULT_OK && uri != null) {
                    takeReadPermission(uri, data?.flags ?: 0)
                    pending?.success(uri.toString())
                } else {
                    pending?.success(null)
                }
            }
            REQUEST_FILES -> {
                val pending = pendingFilesResult
                pendingFilesResult = null
                if (resultCode == RESULT_OK && data != null) {
                    val uris = mutableListOf<Uri>()
                    val clip = data.clipData
                    if (clip != null) {
                        for (i in 0 until clip.itemCount) uris.add(clip.getItemAt(i).uri)
                    } else {
                        data.data?.let { uris.add(it) }
                    }
                    for (uri in uris) takeReadPermission(uri, data.flags)
                    pending?.success(uris.map { it.toString() })
                } else {
                    pending?.success(emptyList<String>())
                }
            }
            REQUEST_CREATE -> {
                val pending = pendingCreateResult
                pendingCreateResult = null
                if (resultCode == RESULT_OK && uri != null) {
                    takeWritePermission(uri, data?.flags ?: 0)
                    pending?.success(uri.toString())
                } else {
                    pending?.success(null)
                }
            }
        }
    }

    private fun tree(uri: String): DocumentFile {
        val parsed = Uri.parse(uri)
        return DocumentFile.fromTreeUri(this, parsed)
            ?: throw IllegalArgumentException("Not a SAF tree URI: $uri")
    }

    private fun resolveSafPath(
        treeUri: String,
        relative: String,
        create: Boolean,
        directory: Boolean = false,
    ): DocumentFile {
        if (relative.startsWith("/") || relative.contains("..")) {
            throw SecurityException("Unsafe SAF path: $relative")
        }
        var current = tree(treeUri)
        val parts = relative.split('/').filter { it.isNotEmpty() }
        for ((index, part) in parts.withIndex()) {
            val last = index == parts.size - 1
            var child = current.findFile(part)
            if (child == null) {
                if (!create) throw FileNotFoundException("Missing SAF path: $relative")
                child =
                    if (last && !directory) {
                        current.createFile("application/octet-stream", part)
                    } else {
                        current.createDirectory(part)
                    }
            }
            current = child ?: throw IllegalStateException("Cannot create SAF path: $relative")
        }
        return current
    }

    private fun listSafTree(
        treeUri: String,
        maxEntries: Int = 200_000,
        maxDepth: Int = 12,
    ): List<Map<String, Any>> {
        val out = mutableListOf<Map<String, Any>>()
        fun walk(directory: DocumentFile, prefix: String, depth: Int) {
            if (depth > maxDepth || out.size >= maxEntries) return
            for (child in directory.listFiles()) {
                if (out.size >= maxEntries) return
                val name = child.name ?: continue
                val relative = if (prefix.isEmpty()) name else "$prefix/$name"
                if (child.isDirectory) {
                    walk(child, relative, depth + 1)
                } else if (child.isFile && !relative.endsWith(".blissid-part")) {
                    out.add(
                        mapOf(
                            "path" to relative,
                            "size" to child.length(),
                            "modifiedMs" to child.lastModified(),
                        ),
                    )
                }
            }
        }
        walk(tree(treeUri), "", 0)
        out.sortBy { it["path"] as String }
        return out
    }

    private fun newSession(value: Closeable): Int {
        val id = nextSessionId.getAndIncrement()
        sessions[id] = value
        return id
    }

    private fun handleSaf(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pickDirectory" -> {
                if (pendingTreeResult != null) {
                    result.error("busy", "A directory picker is already open", null)
                    return
                }
                pendingTreeResult = result
                startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), REQUEST_TREE)
            }
            "pickFile" -> {
                if (pendingFileResult != null) {
                    result.error("busy", "A file picker is already open", null)
                    return
                }
                pendingFileResult = result
                val mimeTypes = call.argument<List<String>>("mimeTypes") ?: listOf("*/*")
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = if (mimeTypes.size == 1) mimeTypes.first() else "*/*"
                    putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes.toTypedArray())
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                startActivityForResult(intent, REQUEST_FILE)
            }
            "pickFiles" -> {
                if (pendingFilesResult != null) {
                    result.error("busy", "A file picker is already open", null)
                    return
                }
                pendingFilesResult = result
                val mimeTypes = call.argument<List<String>>("mimeTypes") ?: listOf("*/*")
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                    type = if (mimeTypes.size == 1) mimeTypes.first() else "*/*"
                    putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes.toTypedArray())
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                startActivityForResult(intent, REQUEST_FILES)
            }
            "createFile" -> {
                if (pendingCreateResult != null) {
                    result.error("busy", "A file creator is already open", null)
                    return
                }
                pendingCreateResult = result
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = call.argument<String>("mimeType") ?: "application/octet-stream"
                    putExtra(Intent.EXTRA_TITLE, call.argument<String>("suggestedName") ?: "blissid.json")
                    addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                startActivityForResult(intent, REQUEST_CREATE)
            }
            "readUri" -> offload(result) {
                val uri = Uri.parse(call.argument<String>("uri")!!)
                contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    ?: throw IllegalStateException("Cannot read $uri")
            }
            "writeUri" -> offload(result) {
                val uri = Uri.parse(call.argument<String>("uri")!!)
                val bytes = call.argument<ByteArray>("bytes")!!
                contentResolver.openOutputStream(uri, "wt")?.use { it.write(bytes) }
                    ?: throw IllegalStateException("Cannot write $uri")
                null
            }
            "listTree" -> offload(result) {
                listSafTree(call.argument<String>("treeUri")!!)
            }
            "statPath" -> offload(result) {
                val treeUri = call.argument<String>("treeUri")!!
                val path = call.argument<String>("path")!!
                try {
                    val doc = resolveSafPath(treeUri, path, false)
                    mapOf(
                        "path" to path,
                        "size" to doc.length(),
                        "modifiedMs" to doc.lastModified(),
                    )
                } catch (_: FileNotFoundException) {
                    null
                }
            }
            "mkdirPath" -> offload(result) {
                resolveSafPath(
                    call.argument<String>("treeUri")!!,
                    call.argument<String>("path")!!,
                    true,
                    directory = true,
                )
                null
            }
            "deletePath" -> offload(result) {
                val doc = resolveSafPath(
                    call.argument<String>("treeUri")!!,
                    call.argument<String>("path")!!,
                    false,
                )
                if (!doc.delete()) throw IllegalStateException("SAF delete failed")
                null
            }
            "renamePath" -> offload(result) {
                val treeUri = call.argument<String>("treeUri")!!
                val from = call.argument<String>("from")!!
                val to = call.argument<String>("to")!!
                val source = resolveSafPath(treeUri, from, false)
                val targetParentPath = to.substringBeforeLast('/', "")
                val targetName = to.substringAfterLast('/')
                val targetParent =
                    if (targetParentPath.isEmpty()) {
                        tree(treeUri)
                    } else {
                        resolveSafPath(treeUri, targetParentPath, true, directory = true)
                    }
                val existing = targetParent.findFile(targetName)
                if (existing != null && !existing.delete()) {
                    throw IllegalStateException("Cannot replace target")
                }
                val sameParent = from.substringBeforeLast('/', "") == targetParentPath
                if (sameParent) {
                    if (!source.renameTo(targetName)) {
                        throw IllegalStateException("SAF rename failed")
                    }
                } else {
                    val target = targetParent.createFile("application/octet-stream", targetName)
                        ?: throw IllegalStateException("Cannot create target")
                    contentResolver.openInputStream(source.uri)?.use { input ->
                        contentResolver.openOutputStream(target.uri, "wt")?.use { output ->
                            input.copyTo(output)
                        } ?: throw IllegalStateException("Cannot write target")
                    } ?: throw IllegalStateException("Cannot read source")
                    if (!source.delete()) throw IllegalStateException("Cannot remove source")
                }
                null
            }
            "openReadSession" -> offload(result) {
                val treeUri = call.argument<String>("treeUri")!!
                val path = call.argument<String>("path")!!
                var toSkip = (call.argument<Int>("start") ?: 0).toLong()
                val doc = resolveSafPath(treeUri, path, false)
                val stream = contentResolver.openInputStream(doc.uri)
                    ?: throw IllegalStateException("Cannot open $path")
                while (toSkip > 0) {
                    val skipped = stream.skip(toSkip)
                    if (skipped > 0) {
                        toSkip -= skipped
                    } else {
                        if (stream.read() < 0) break
                        toSkip -= 1
                    }
                }
                newSession(stream)
            }
            "readChunk" -> offload(result) {
                val id = call.argument<Int>("sessionId")!!
                val maxBytes = call.argument<Int>("maxBytes") ?: (4 * 1024 * 1024)
                val stream = sessions[id] as? java.io.InputStream
                    ?: throw IllegalStateException("Unknown read session $id")
                val buffer = ByteArray(maxBytes)
                val read = stream.read(buffer)
                if (read < 0) null else buffer.copyOf(read)
            }
            "closeReadSession" -> offload(result) {
                sessions.remove(call.argument<Int>("sessionId"))?.close()
                null
            }
            "openWriteSession" -> offload(result) {
                val treeUri = call.argument<String>("treeUri")!!
                val path = call.argument<String>("path")!!
                val offset = call.argument<Int>("offset") ?: 0
                val doc = resolveSafPath(treeUri, path, true)
                if (offset > 0 && doc.length() != offset.toLong()) {
                    throw IllegalStateException(
                        "Partial SAF file has ${doc.length()} bytes, expected $offset",
                    )
                }
                val stream = contentResolver.openOutputStream(
                    doc.uri,
                    if (offset > 0) "wa" else "wt",
                ) ?: throw IllegalStateException("Cannot write $path")
                newSession(stream)
            }
            "writeChunk" -> offload(result) {
                val id = call.argument<Int>("sessionId")!!
                val bytes = call.argument<ByteArray>("bytes")!!
                val stream = sessions[id] as? java.io.OutputStream
                    ?: throw IllegalStateException("Unknown write session $id")
                stream.write(bytes)
                null
            }
            "closeWriteSession" -> offload(result) {
                val session = sessions.remove(call.argument<Int>("sessionId"))
                if (session is java.io.OutputStream) {
                    session.flush()
                }
                session?.close()
                null
            }
            "abortWriteSession" -> offload(result) {
                sessions.remove(call.argument<Int>("sessionId"))?.close()
                null
            }
            "list" -> offload(result) {
                val uri = call.argument<String>("treeUri")!!
                tree(uri).listFiles().filter { it.isFile }.map { it.name ?: "" }.sorted()
            }
            "exists" -> offload(result) {
                val uri = call.argument<String>("treeUri")!!
                val name = call.argument<String>("name")!!
                tree(uri).findFile(name) != null
            }
            "read" -> offload(result) {
                val uri = call.argument<String>("treeUri")!!
                val name = call.argument<String>("name")!!
                val doc = tree(uri).findFile(name)
                    ?: throw IllegalArgumentException("Missing SAF file: $name")
                contentResolver.openInputStream(doc.uri)?.use { it.readBytes() }
                    ?: throw IllegalStateException("Cannot open $name")
            }
            "write" -> offload(result) {
                val uri = call.argument<String>("treeUri")!!
                val name = call.argument<String>("name")!!
                val bytes = call.argument<ByteArray>("bytes")!!
                val parent = tree(uri)
                val doc = parent.findFile(name)
                    ?: parent.createFile("application/octet-stream", name)
                    ?: throw IllegalStateException("Cannot create $name")
                contentResolver.openOutputStream(doc.uri, "wt")?.use { it.write(bytes) }
                    ?: throw IllegalStateException("Cannot write $name")
                null
            }
            "rename" -> offload(result) {
                val uri = call.argument<String>("treeUri")!!
                val from = call.argument<String>("from")!!
                val to = call.argument<String>("to")!!
                val doc = tree(uri).findFile(from)
                    ?: throw IllegalArgumentException("Missing SAF file: $from")
                if (!doc.renameTo(to)) throw IllegalStateException("SAF rename failed")
                null
            }
            "delete" -> offload(result) {
                val uri = call.argument<String>("treeUri")!!
                val name = call.argument<String>("name")!!
                val doc = tree(uri).findFile(name)
                if (doc != null && !doc.delete()) {
                    throw IllegalStateException("SAF delete failed")
                }
                null
            }
            "storageInfo" -> offload(result) {
                val apkBytes = File(applicationInfo.sourceDir).length()
                val engineDir = File(noBackupFilesDir, "youtubedl-android")
                val engineBytes = dirSize(engineDir)
                val externalMusic = File(getExternalFilesDir(null), "Music")
                val libraryBytes = dirSize(externalMusic)
                mapOf(
                    "apkBytes" to apkBytes,
                    "engineBytes" to engineBytes,
                    "libraryBytes" to libraryBytes,
                    "appMusicPath" to externalMusic.absolutePath,
                )
            }
            else -> result.notImplemented()
        }
    }

    private fun dirSize(dir: File): Long {
        if (!dir.exists()) return 0L
        var total = 0L
        val seen = HashSet<String>()
        val stack = ArrayDeque<File>()
        stack.add(dir)
        while (stack.isNotEmpty()) {
            val current = stack.removeLast()
            val children = current.listFiles() ?: continue
            for (child in children) {
                val canonical = try {
                    child.canonicalPath
                } catch (_: Exception) {
                    child.absolutePath
                }
                if (!seen.add(canonical)) continue
                if (child.isDirectory) stack.add(child)
                else if (child.isFile) total += child.length()
            }
        }
        return total
    }

    private fun offload(result: MethodChannel.Result, block: () -> Any?) {
        io.execute {
            try {
                val value = block()
                runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                runOnUiThread { result.error("io_error", e.message, null) }
            }
        }
    }

    override fun onDestroy() {
        for (session in sessions.values) {
            try {
                session.close()
            } catch (_: Exception) {
            }
        }
        sessions.clear()
        io.shutdown()
        super.onDestroy()
    }
}
