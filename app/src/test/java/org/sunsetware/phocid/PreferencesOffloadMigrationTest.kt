package org.sunsetware.phocid

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.cbor.Cbor
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.sunsetware.phocid.data.Preferences

class PreferencesOffloadMigrationTest {
    private val cbor = Cbor { ignoreUnknownKeys = true }

    @Serializable private data class LegacyPreferences(val audioOffloading: Boolean = true)

    @Serializable
    private data class LegacyV2Preferences(
        @SerialName("audioOffloadingV2") val audioOffloading: Boolean = true,
    )

    private fun decode(bytes: ByteArray): Preferences =
        cbor.decodeFromByteArray(Preferences.serializer(), bytes)

    @Test
    fun offloadIsEnabledByDefault() {
        assertThat(Preferences().audioOffloading).isTrue()
    }

    @Test
    fun legacyOptInKeyIsIgnored() {
        // Non-default so it is actually written: the old key must not override the new default.
        val old = Cbor.encodeToByteArray(LegacyPreferences.serializer(), LegacyPreferences(false))
        assertThat(decode(old).audioOffloading).isTrue()
    }

    @Test
    fun legacyV2KeyIsIgnored() {
        val broken =
            Cbor.encodeToByteArray(
                LegacyV2Preferences.serializer(),
                LegacyV2Preferences(false),
            )
        assertThat(decode(broken).audioOffloading).isTrue()
    }

    @Test
    fun explicitOptOutSurvivesNewEncoding() {
        val disabled =
            Cbor.encodeToByteArray(
                Preferences.serializer(),
                Preferences(audioOffloading = false),
            )
        assertThat(decode(disabled).audioOffloading).isFalse()
    }
}
