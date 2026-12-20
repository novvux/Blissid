@file:OptIn(ExperimentalSerializationApi::class)

package org.sunsetware.phocid.data

import android.content.Context
import android.util.Log
import java.io.File
import kotlin.reflect.KType
import kotlin.reflect.typeOf
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.cancellable
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.flow.withIndex
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.cbor.Cbor
import kotlinx.serialization.serializer

/** The initial value in flow will not be saved. */
class SaveManager<T : Any>(
    kType: KType,
    context: Context,
    coroutineScope: CoroutineScope,
    flow: Flow<T>,
    fileName: String,
    isCache: Boolean,
    private val saveInterval: Duration = 1.seconds,
) : AutoCloseable {
    private val job = coroutineScope.launch {
        withContext(Dispatchers.IO) {
            var lastSavedVersion = 0
            flow
                .withIndex()
                .conflate()
                .onEach { (version, value) ->
                    if (lastSavedVersion < version) {
                        if (saveCbor(kType, context, fileName, isCache, value)) {
                            lastSavedVersion = version
                        }
                    }
                    delay(saveInterval)
                }
                .cancellable()
                .collect()
        }
    }

    override fun close() {
        job.cancel()
    }
}

inline fun <reified T : Any> SaveManager(
    context: Context,
    coroutineScope: CoroutineScope,
    flow: Flow<T>,
    fileName: String,
    isCache: Boolean,
    saveInterval: Duration = 1.seconds,
): SaveManager<T> {
    return SaveManager(typeOf<T>(), context, coroutineScope, flow, fileName, isCache, saveInterval)
}

fun loadCbor(type: KType, context: Context, fileName: String, isCache: Boolean): Any? {
    val directory = if (isCache) context.cacheDir else context.filesDir
    val file = File(directory, fileName)
    val backupFile = File(directory, "$fileName.bak")
    val cbor = Cbor { ignoreUnknownKeys = true }
    return try {
        cbor.decodeFromByteArray(Cbor.serializersModule.serializer(type), file.readBytes())
    } catch (ex: Exception) {
        // A failed save can leave only the backup behind, so try it for missing files too.
        Log.e("loadCbor", "Can't load $fileName, loading backup", ex)
        try {
            cbor.decodeFromByteArray(
                Cbor.serializersModule.serializer(type),
                backupFile.readBytes(),
            )
        } catch (ex2: Exception) {
            Log.e("loadCbor", "$fileName's backup is corrupted", ex2)
            null
        }
    }
}

inline fun <reified T : Any> loadCbor(context: Context, fileName: String, isCache: Boolean): T? {
    return loadCbor(typeOf<T>(), context, fileName, isCache) as T?
}

fun saveCbor(
    type: KType,
    context: Context,
    fileName: String,
    isCache: Boolean,
    value: Any,
): Boolean {
    val directory = if (isCache) context.cacheDir else context.filesDir
    val file = File(directory, fileName)
    val backupFile = File(directory, "$fileName.bak")
    val tempFile = File(directory, "$fileName.tmp")
    return try {
        tempFile.writeBytes(Cbor.encodeToByteArray(Cbor.serializersModule.serializer(type), value))
        if (file.exists()) {
            // Renaming is atomic and avoids copying the whole (potentially large) file.
            backupFile.delete()
            if (!file.renameTo(backupFile)) {
                file.copyTo(backupFile, true)
                file.delete()
            }
        }
        if (!tempFile.renameTo(file)) {
            tempFile.copyTo(file, true)
            tempFile.delete()
        }
        true
    } catch (ex: Exception) {
        Log.e("saveCbor", "Can't save $fileName", ex)
        false
    }
}

inline fun <reified T : Any> saveCbor(
    context: Context,
    fileName: String,
    isCache: Boolean,
    value: T,
): Boolean {
    return saveCbor(typeOf<T>(), context, fileName, isCache, value)
}
