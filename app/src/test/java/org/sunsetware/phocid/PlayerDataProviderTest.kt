package org.sunsetware.phocid

import android.app.ActivityManager
import android.content.Context
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.Process
import java.io.File
import java.io.FileNotFoundException
import org.assertj.core.api.Assertions.assertThat
import org.assertj.core.api.Assertions.assertThatThrownBy
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

@RunWith(RobolectricTestRunner::class)
class PlayerDataProviderTest {
    private lateinit var context: Context
    private lateinit var provider: PlayerDataProvider

    private fun uri(name: String): Uri = Uri.parse("content://com.novvux.blissid.provider/files/$name")

    @Before
    fun setUp() {
        context = RuntimeEnvironment.getApplication()
        context.filesDir.listFiles()?.forEach { it.delete() }
        provider =
            Robolectric.setupContentProvider(
                PlayerDataProvider::class.java,
                "com.novvux.blissid.provider",
            )
        setProcesses()
    }

    /** Seeds ActivityManager with this bridge process plus any extra processes. */
    private fun setProcesses(vararg processNames: String) {
        val manager = context.getSystemService(ActivityManager::class.java)
        val myPid = Process.myPid()
        val processes =
            mutableListOf(
                ActivityManager.RunningAppProcessInfo().apply {
                    this.processName = "${context.packageName}:bridge"
                    this.pid = myPid
                },
            )
        processNames.forEachIndexed { index, name ->
            processes +=
                ActivityManager.RunningAppProcessInfo().apply {
                    this.processName = name
                    this.pid = myPid + 1 + index
                }
        }
        shadowOf(manager).setProcesses(processes)
    }

    private fun seed(name: String, contents: String = name) {
        File(context.filesDir, name).writeText(contents)
    }

    @Test
    fun listReturnsOnlyExposedFiles() {
        seed("preferences")
        seed("playlists.bak")
        seed("analysisIndex.journal.tmp")
        seed("image_cache")
        seed("analysis")
        seed("notAPlayerFile")
        seed("preferences.tmp.bak")

        val files = provider.call("list", null, null)?.getStringArrayList("files")

        assertThat(files)
            .containsExactly("analysisIndex.journal.tmp", "playlists.bak", "preferences")
    }

    @Test
    fun existsReportsSeededFiles() {
        seed("trackIndex")

        assertThat(provider.call("exists", "trackIndex", null)?.getBoolean("exists")).isTrue()
        assertThat(provider.call("exists", "trackIndex.bak", null)?.getBoolean("exists")).isFalse()
    }

    @Test
    fun existsRejectsUnknownNames() {
        assertThatThrownBy { provider.call("exists", "../preferences", null) }
            .isInstanceOf(SecurityException::class.java)
    }

    @Test
    fun openFileReadsAllowedFiles() {
        seed("uiState", "cbor-bytes")

        val bytes =
            ParcelFileDescriptor.AutoCloseInputStream(provider.openFile(uri("uiState"), "r")).use {
                it.readBytes()
            }

        assertThat(String(bytes)).isEqualTo("cbor-bytes")
    }

    @Test
    fun openFileRejectsUnknownNames() {
        assertThatThrownBy { provider.openFile(uri("image_cache"), "r") }
            .isInstanceOf(FileNotFoundException::class.java)
    }

    @Test
    fun writeIsRefusedWhileMainProcessRuns() {
        setProcesses(context.packageName)

        for (mode in listOf("w", "wt", "wa")) {
            assertThatThrownBy { provider.openFile(uri("preferences"), mode) }
                .describedAs(mode)
                .isInstanceOf(IllegalStateException::class.java)
        }
        assertThat(File(context.filesDir, "preferences").exists()).isFalse()
    }

    @Test
    fun writeIsAllowedWhenMainProcessIsNotRunning() {
        val descriptor = provider.openFile(uri("preferences"), "w")
        ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use { it.write("new".toByteArray()) }

        assertThat(File(context.filesDir, "preferences").readText()).isEqualTo("new")
    }

    @Test
    fun appendKeepsExistingContents() {
        seed("playlists", "old")

        val descriptor = provider.openFile(uri("playlists"), "wa")
        ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use {
            it.write("-new".toByteArray())
        }

        assertThat(File(context.filesDir, "playlists").readText()).isEqualTo("old-new")
    }

    @Test
    fun playerRunningFollowsActivityManager() {
        setProcesses()
        assertThat(provider.call("playerRunning", null, null)?.getBoolean("running")).isFalse()

        setProcesses(context.packageName)
        assertThat(provider.call("playerRunning", null, null)?.getBoolean("running")).isTrue()
    }

    @Test
    fun playerRunningFailsClosedWhenProcessListIsUnavailable() {
        shadowOf(context.getSystemService(ActivityManager::class.java)).setProcesses(emptyList())

        assertThat(provider.call("playerRunning", null, null)?.getBoolean("running")).isTrue()
    }

    @Test
    fun renameAndDeleteRequireStoppedPlayer() {
        seed("playerState")
        setProcesses(context.packageName)
        val extras =
            Bundle().apply {
                putString("from", "playerState")
                putString("to", "playerState.bak")
            }

        assertThatThrownBy { provider.call("rename", null, extras) }
            .isInstanceOf(IllegalStateException::class.java)
        assertThatThrownBy { provider.call("delete", "playerState", null) }
            .isInstanceOf(IllegalStateException::class.java)
        assertThat(File(context.filesDir, "playerState").exists()).isTrue()
    }

    @Test
    fun renameAndDeleteWorkWhenStopped() {
        seed("playerState", "state")
        val extras =
            Bundle().apply {
                putString("from", "playerState")
                putString("to", "playerState.bak")
            }

        provider.call("rename", null, extras)
        assertThat(File(context.filesDir, "playerState").exists()).isFalse()
        assertThat(File(context.filesDir, "playerState.bak").readText()).isEqualTo("state")

        provider.call("delete", "playerState.bak", null)
        assertThat(File(context.filesDir, "playerState.bak").exists()).isFalse()
    }
}
