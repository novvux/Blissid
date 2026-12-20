package org.sunsetware.phocid

import java.io.File
import kotlinx.serialization.Serializable
import kotlinx.serialization.cbor.Cbor
import org.assertj.core.api.Assertions.assertThat
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.sunsetware.phocid.data.loadCbor
import org.sunsetware.phocid.data.saveCbor

@RunWith(RobolectricTestRunner::class)
class SaveManagerTest {
    private val context
        get() = RuntimeEnvironment.getApplication()
    private val fileName = "save-manager-test.cbor"
    private val file
        get() = File(context.filesDir, fileName)
    private val backup
        get() = File(context.filesDir, "$fileName.bak")
    private val temp
        get() = File(context.filesDir, "$fileName.tmp")

    @Serializable private data class Payload(val value: Int)

    @Before
    fun clean() {
        file.delete()
        backup.delete()
        temp.delete()
    }

    private fun readBackup(): Payload {
        return Cbor.decodeFromByteArray(Payload.serializer(), backup.readBytes())
    }

    @Test
    fun saveIsAtomicAndKeepsThePreviousGenerationAsBackup() {
        assertThat(saveCbor(context, fileName, false, Payload(1))).isTrue()
        assertThat(file.exists()).isTrue()
        assertThat(temp.exists()).isFalse()

        assertThat(saveCbor(context, fileName, false, Payload(2))).isTrue()
        assertThat(loadCbor<Payload>(context, fileName, false)).isEqualTo(Payload(2))
        assertThat(readBackup()).isEqualTo(Payload(1))
        assertThat(temp.exists()).isFalse()
    }

    @Test
    fun corruptedFileFallsBackToBackup() {
        saveCbor(context, fileName, false, Payload(1))
        saveCbor(context, fileName, false, Payload(2))
        file.writeText("not cbor")

        assertThat(loadCbor<Payload>(context, fileName, false)).isEqualTo(Payload(1))
    }

    @Test
    fun missingFileFallsBackToBackup() {
        saveCbor(context, fileName, false, Payload(1))
        saveCbor(context, fileName, false, Payload(2))
        file.delete()

        assertThat(loadCbor<Payload>(context, fileName, false)).isEqualTo(Payload(1))
    }
}
