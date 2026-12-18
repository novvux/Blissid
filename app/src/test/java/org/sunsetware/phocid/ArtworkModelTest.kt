package org.sunsetware.phocid

import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.sunsetware.phocid.data.ArtworkType
import org.sunsetware.phocid.data.InvalidTrack
import org.sunsetware.phocid.data.canReuseArtworkMetadata
import org.sunsetware.phocid.data.toArtworkModel

@RunWith(RobolectricTestRunner::class)
class ArtworkModelTest {
    @Test
    fun legacyIndexedTrackWithArtworkFallsBackToMediaStore() {
        val track =
            InvalidTrack.copy(
                id = 42,
                path = "/music/song.mp3",
                hasArtwork = true,
                artworkType = ArtworkType.NONE,
            )

        val model = track.toArtworkModel()

        assertThat(model).isNotNull()
        assertThat(model!!.type).isEqualTo(ArtworkType.MEDIA_STORE)
        assertThat(model.source).isEqualTo(track.uri.toString())
        assertThat(model.id).isEqualTo(42)
        assertThat(model.path).isEqualTo("/music/song.mp3")
    }

    @Test
    fun trackWithoutArtworkHasNoModel() {
        val track =
            InvalidTrack.copy(
                hasArtwork = false,
                artworkType = ArtworkType.NONE,
            )

        assertThat(track.toArtworkModel()).isNull()
    }

    @Test
    fun explicitExternalArtworkKeepsItsSource() {
        val track =
            InvalidTrack.copy(
                id = 7,
                hasArtwork = true,
                artworkType = ArtworkType.EXTERNAL,
                artworkSourcePath = "/music/cover.jpg",
            )

        val model = track.toArtworkModel()

        assertThat(model).isNotNull()
        assertThat(model!!.type).isEqualTo(ArtworkType.EXTERNAL)
        assertThat(model.source).isEqualTo("/music/cover.jpg")
    }

    @Test
    fun legacyArtworkMetadataIsNotReusedButLegacyNoArtworkIs() {
        assertThat(
                InvalidTrack.copy(hasArtwork = true, artworkType = ArtworkType.NONE)
                    .canReuseArtworkMetadata(),
            )
            .isFalse()
        assertThat(
                InvalidTrack.copy(hasArtwork = false, artworkType = ArtworkType.NONE)
                    .canReuseArtworkMetadata(),
            )
            .isTrue()
        assertThat(
                InvalidTrack.copy(hasArtwork = true, artworkType = ArtworkType.EXTERNAL)
                    .canReuseArtworkMetadata(),
            )
            .isTrue()
    }
}
