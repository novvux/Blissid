package org.sunsetware.phocid

import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.sunsetware.phocid.data.MoodPlaylists
import org.sunsetware.phocid.data.RealizedPlaylist
import org.sunsetware.phocid.data.SpecialPlaylist
import org.sunsetware.phocid.data.isDailyPlaylist

@RunWith(RobolectricTestRunner::class)
class MoodPlaylistsTest {
    @Test
    fun dailyPlaylistsIncludeDailyMixAndMoods() {
        assertThat(SpecialPlaylist.DAILY_MIX.isDailyPlaylist).isTrue()
        for (mood in MoodPlaylists) {
            assertThat(mood.isDailyPlaylist).isTrue()
        }
        assertThat(SpecialPlaylist.FAVORITES.isDailyPlaylist).isFalse()
        assertThat(SpecialPlaylist.RECENT.isDailyPlaylist).isFalse()
        assertThat((null as SpecialPlaylist?).isDailyPlaylist).isFalse()
    }

    @Test
    fun moodDisplayNamePrefersTheGeneratedLabel() {
        val playlist =
            RealizedPlaylist(
                specialType = SpecialPlaylist.MOOD_1,
                customName = "Mood: Rock · Jazz",
                lastModified = 0,
            )

        assertThat(playlist.displayName).isEqualTo("Mood: Rock · Jazz")
    }
}
