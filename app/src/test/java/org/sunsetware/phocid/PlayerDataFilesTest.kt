package org.sunsetware.phocid

import org.assertj.core.api.Assertions.assertThat
import org.junit.Test

class PlayerDataFilesTest {
    @Test
    fun acceptsKnownDocumentsAndTheirSiblings() {
        for (name in PlayerDataFiles.baseNames) {
            assertThat(PlayerDataFiles.isAllowed(name)).describedAs(name).isTrue()
            for (suffix in listOf(".tmp", ".bak", ".corrupt")) {
                assertThat(PlayerDataFiles.isAllowed(name + suffix))
                    .describedAs(name + suffix)
                    .isTrue()
            }
        }
    }

    @Test
    fun rejectsTraversalEmptyAndUnknownNames() {
        val rejected =
            listOf(
                null,
                "",
                ".",
                "..",
                "../preferences",
                "preferences/../playlists",
                "preferences/playlists",
                "preferences\\playlists",
                "/data/data/com.novvux.blissid/files/preferences",
                "image_cache",
                "analysis",
                "unknown",
                "Preferences",
                "preferences ",
                "preferences.tmp.bak",
                "preferences.corrupt.tmp",
            )
        for (name in rejected) {
            assertThat(PlayerDataFiles.isAllowed(name)).describedAs("$name").isFalse()
        }
    }
}
