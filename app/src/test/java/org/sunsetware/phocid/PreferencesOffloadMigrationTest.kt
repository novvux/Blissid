package org.sunsetware.phocid

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.cbor.Cbor
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.sunsetware.phocid.data.Preferences

class PreferencesOffloadMigrationTest {
    @Serializable private data class LegacyPreferences(val audioOffloading: Boolean = false)

    @Serializable
    private data class BrokenDefaultPreferences(
        @SerialName("audioOffloadingV2") val audioOffloading: Boolean = true
    )

    @Test
    fun offloadIsOptInByDefault() {
        assertThat(Preferences().audioOffloading).isFalse()
    }

    @Test
    fun oldEnabledOffloadIsResetToDisabled() {
        val old =
            Cbor.encodeToByteArray(LegacyPreferences.serializer(), LegacyPreferences(true))
        val loaded =
            Cbor { ignoreUnknownKeys = true }
                .decodeFromByteArray(Preferences.serializer(), old)
        assertThat(loaded.audioOffloading).isFalse()
    }

    @Test
    fun brokenDefaultOffloadIsResetToDisabled() {
        val broken =
            Cbor.encodeToByteArray(
                BrokenDefaultPreferences.serializer(),
                BrokenDefaultPreferences(true),
            )
        val loaded =
            Cbor { ignoreUnknownKeys = true }
                .decodeFromByteArray(Preferences.serializer(), broken)
        assertThat(loaded.audioOffloading).isFalse()
    }

    @Test
    fun explicitOptInSurvivesNewEncoding() {
        val enabled =
            Cbor { ignoreUnknownKeys = true }
                .decodeFromByteArray(
                    Preferences.serializer(),
                    Cbor.encodeToByteArray(
                        Preferences.serializer(),
                        Preferences(audioOffloading = true),
                    ),
                )
        assertThat(enabled.audioOffloading).isTrue()
    }
}
