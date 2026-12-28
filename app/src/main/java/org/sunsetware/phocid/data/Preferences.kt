package org.sunsetware.phocid.data

import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.Stable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.unit.dp
import com.ibm.icu.text.Collator
import com.ibm.icu.text.RuleBasedCollator
import java.util.Locale
import java.util.UUID
import kotlin.math.PI
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.Transient
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import org.sunsetware.phocid.R
import org.sunsetware.phocid.globals.SystemLocale
import org.sunsetware.phocid.service.NotificationButton
import org.sunsetware.phocid.ui.theme.GRAY
import org.sunsetware.phocid.ui.theme.Oklch
import org.sunsetware.phocid.ui.theme.hashColor
import org.sunsetware.phocid.ui.theme.toOklch
import org.sunsetware.phocid.ui.views.library.LibraryScreenCollectionType
import org.sunsetware.phocid.ui.views.library.LibraryScreenTabInfo
import org.sunsetware.phocid.ui.views.library.LibraryScreenTabType
import org.sunsetware.phocid.ui.views.library.LibraryTrackClickAction
import org.sunsetware.phocid.ui.views.player.PlayerScreenLayoutType
import org.sunsetware.phocid.utils.UUIDSerializer

/**
 * Changes to this class should not change types of existing members, and new members must have a
 * default value, or else the user will have their preferences wiped after an app update.
 */
@Immutable
@Serializable
data class Preferences(
    // Interface
    val darkTheme: DarkThemePreference = DarkThemePreference.SYSTEM,
    val themeColorSource: ThemeColorSource = ThemeColorSource.MATERIAL_YOU,
    val customThemeColor: CustomThemeColor = CustomThemeColor(50, 0),
    val coloredGlobalTheme: Boolean = true,
    val pureBackgroundColor: Boolean = false,
    val artworkColorPreference: ArtworkColorPreference = ArtworkColorPreference.MUTED_FIRST,
    val shapePreference: ShapePreference = ShapePreference.SQUARE,
    val densityMultiplier: Float = 1f,
    val swipeThresholdMultiplier: Float = 1f,
    val notificationButtonOrderAndVisibility: List<Pair<NotificationButton, Boolean>> =
        NotificationButton.entries.map {
            it to (it == NotificationButton.REPEAT || it == NotificationButton.SHUFFLE)
        },
    val highResArtworkPreference: HighResArtworkPreference = HighResArtworkPreference.PLAYER_ONLY,
    val alwaysShowHintOnScroll: Boolean = false,
    val conjunctionSymbol: String = "",
    // Recommendations
    val radioMetric: RecommendationMetric = RecommendationMetric.EUCLIDEAN,
    val radioCount: Int = 100,
    val radioPreferDifferentArtists: Boolean = false,
    /** Experimental ranking stages; off until they prove a quality gain. */
    val recommendationMmrEnabled: Boolean = false,
    val recommendationUcbEnabled: Boolean = false,
    val recommendationMoodPlaylistsEnabled: Boolean = false,
    /**
     * Whether "not interested" tracks and banned artists are excluded from recommendations. Off by
     * default: a local library usually contains only music the user already likes.
     */
    val recommendationFeedbackEnabled: Boolean = false,
    val dailyMixEnabled: Boolean = true,
    val dailyMixRestockToken: Int = 0,
    /** Whether the user has allowed bliss-rs to analyze audio files for recommendations. */
    val blissAnalysisEnabled: Boolean = false,
    /** Whether the user has already answered the first-run bliss-rs analysis prompt. */
    val blissAnalysisPromptShown: Boolean = false,
    // Statistics
    /**
     * Whether playback statistics (plays, skips, listening time and transitions) are collected.
     * Disabling this also switches off recommendation features that consume the statistics.
     */
    val statisticsEnabled: Boolean = true,
    /** Whether the statistics-backed "Recently played" playlist is shown. */
    val recentPlaylistEnabled: Boolean = true,
    /** Maximum number of tracks in the "Recently played" playlist. */
    val recentPlaylistTrackCount: Int = 100,
    // Home screen
    val tabOrderAndVisibility: List<Pair<LibraryScreenTabType, Boolean>> =
        LibraryScreenTabType.entries.map { it to true },
    val scrollableTabs: Boolean = true,
    val tabStyle: TabStylePreference = TabStylePreference.TEXT_ONLY,
    val folderTabRoot: String? = null,
    val coloredCards: Boolean = true,
    val libraryTrackClickAction: LibraryTrackClickAction = LibraryTrackClickAction.PLAY_ALL,
    val sortingLocaleLanguageTag: String? = null,
    // Now playing
    val playerScreenLayout: PlayerScreenLayoutType = PlayerScreenLayoutType.DEFAULT,
    val playerArtworkShape: PlayerArtworkShapePreference = PlayerArtworkShapePreference.SQUARE,
    val artworkTransition: ArtworkTransitionPreference = ArtworkTransitionPreference.SLIDE,
    val artworkMotion: ArtworkMotionPreference = ArtworkMotionPreference.NONE,
    val vinylRotationRpm: Int = 8,
    /** Use artwork color as theme color */
    val coloredPlayer: Boolean = true,
    val colorfulPlayerBackground: Boolean = true,
    val swipeToRemoveFromQueue: Boolean = false,
    val lyricsDisplay: LyricsDisplayPreference = LyricsDisplayPreference.DEFAULT,
    val lyricsSizeMultiplier: Float = 1f,
    // Playback
    val playOnOutputDeviceConnection: Boolean = false,
    val pauseOnFocusLoss: Boolean = true,
    val autoplay: Boolean = true,
    val reshuffleOnRepeat: Boolean = false,
    val defaultShuffleModeTrack: DefaultShuffleMode = DefaultShuffleMode.KEEP_CURRENT,
    val defaultShuffleModeList: DefaultShuffleMode = DefaultShuffleMode.KEEP_CURRENT,
    val previousButtonRestartsCurrentTrack: PreviousButtonRestartsCurrentTrack =
        PreviousButtonRestartsCurrentTrack.AFTER_3_SECONDS,
    /** Length of the overlap between consecutive tracks; 0 disables crossfading. */
    val crossfadeDurationSeconds: Int = 0,
    /** Whether crossfades also match tempo and beat phase between the two tracks. */
    val crossfadeBeatMatching: Boolean = false,
    // Some device HALs advertise Opus offload but fail at runtime (AudioTrack write error),
    // which used to make media3 retry forever. Playback now detects those failures and falls
    // back to PCM for the rest of the session, so offload can be on by default. The V3 key
    // resets the value once for installs that picked up older broken defaults.
    @SerialName("audioOffloadingV3") val audioOffloading: Boolean = true,
    // Indexing
    val advancedMetadataExtraction: Boolean = false,
    val disableArtworkColorExtraction: Boolean = false,
    val alwaysRescanMediaStore: Boolean = false,
    /** Whether the user has already answered the first-run "scan library now" prompt. */
    val libraryScanPromptShown: Boolean = false,
    /** Whether a scan has completed at least once since the app was installed. */
    val libraryScanCompleted: Boolean = false,
    val scanProgressTimeoutSeconds: Int = 1,
    val artistMetadataSeparators: List<String> = listOf("&", ";", ",", "+", "/", " feat.", " ft."),
    val artistMetadataSeparatorExceptions: List<String> = emptyList(),
    val genreMetadataSeparators: List<String> = listOf("&", ";", ",", "+", "/"),
    val genreMetadataSeparatorExceptions: List<String> =
        listOf("R&B", "Rhythm & Blues", "D&B", "Drum & Bass"),
    val blacklist: List<String> = emptyList(),
    val whitelist: List<String> = emptyList(),
    // Miscellaneous
    val charsetName: String? = null,
    val treatEmbeddedLyricsAsLrc: Boolean = true,
    val playlistIoSettings: PlaylistIoSettings = PlaylistIoSettings(),
    val playlistIoSyncLocation: String? = null,
    val playlistIoSyncSettings: PlaylistIoSettings =
        PlaylistIoSettings(ignoreLocation = false, removeInvalid = false, exportRelative = true),
    val playlistIoSyncMappings: Map<@Serializable(with = UUIDSerializer::class) UUID, String> =
        emptyMap(),
    // Widget
    val widgetArtworkBackground: Boolean = true,
    val widgetAccentBackground: Boolean = true,
    val widgetDarkTheme: DarkThemePreference = DarkThemePreference.SYSTEM,
    val widgetLayout: WidgetLayout = WidgetLayout.SMALL,
    val widgetArtworkResolutionLimit: Int = 700,
    // Hidden
    val tabSettings: Map<LibraryScreenTabType, LibraryScreenTabInfo> =
        LibraryScreenTabType.entries.associateWith { LibraryScreenTabInfo(it) },
    val collectionViewSorting: Map<LibraryScreenCollectionType, Pair<String, Boolean>> =
        LibraryScreenCollectionType.entries.associateWith {
            Pair(it.sortingOptions.keys.first(), true)
        },
) {
    fun upgrade(): Preferences {
        val newTabSettings =
            tabSettings.filterKeys { LibraryScreenTabType.entries.contains(it) } +
                LibraryScreenTabType.entries.toSet().minus(tabSettings.keys).associateWith {
                    LibraryScreenTabInfo(it)
                }
        val newTabOrderAndVisibility =
            tabOrderAndVisibility
                .filter { LibraryScreenTabType.entries.contains(it.first) }
                .distinctBy { it.first } +
                LibraryScreenTabType.entries
                    .toSet()
                    .minus(tabOrderAndVisibility.map { it.first }.toSet())
                    .map { it to false }
        val newCollectionViewSorting =
            collectionViewSorting.filterKeys { LibraryScreenCollectionType.entries.contains(it) } +
                LibraryScreenCollectionType.entries
                    .toSet()
                    .minus(collectionViewSorting.keys)
                    .associateWith { Pair(it.sortingOptions.keys.first(), true) }
        val newNotificationButtonOrderAndVisibility =
            notificationButtonOrderAndVisibility
                .filter { NotificationButton.entries.contains(it.first) }
                .distinctBy { it.first } +
                NotificationButton.entries
                    .toSet()
                    .minus(notificationButtonOrderAndVisibility.map { it.first }.toSet())
                    .map { it to false }
        return copy(
            tabSettings = newTabSettings,
            tabOrderAndVisibility = newTabOrderAndVisibility,
            collectionViewSorting = newCollectionViewSorting,
            notificationButtonOrderAndVisibility = newNotificationButtonOrderAndVisibility,
        )
    }

    // Derived values are lazy: every copy() of this class would otherwise recompile regexes and
    // create two ICU collators, even when the changed preference is unrelated.
    @Transient
    val blacklistRegexes by lazy {
        blacklist.mapNotNull {
            try {
                Regex(it, RegexOption.IGNORE_CASE)
            } catch (_: Exception) {
                null
            }
        }
    }

    @Transient
    val whitelistRegexes by lazy {
        whitelist.mapNotNull {
            try {
                Regex(it, RegexOption.IGNORE_CASE)
            } catch (_: Exception) {
                null
            }
        }
    }

    @Transient
    val tabs by lazy {
        tabOrderAndVisibility
            .filter { it.second }
            .mapNotNull { tabSettings[it.first] }
            .takeIf { it.isNotEmpty() } ?: listOf(tabSettings[LibraryScreenTabType.TRACKS]!!)
    }

    @Transient
    val notificationButtons by lazy {
        notificationButtonOrderAndVisibility.filter { it.second }.map { it.first }
    }

    @Transient
    val sortingLocale by lazy { sortingLocaleLanguageTag?.let { Locale.forLanguageTag(it) } }

    @Transient
    val sortCollator by lazy {
        (if (sortingLocale != null) Collator.getInstance(sortingLocale)
            else Collator.getInstance(SystemLocale))
            .apply {
                this.strength = Collator.PRIMARY
                (this as RuleBasedCollator).numericCollation = true
            }
            .freeze() as RuleBasedCollator
    }

    @Transient
    val searchCollator by lazy {
        (if (sortingLocale != null) Collator.getInstance(sortingLocale)
            else Collator.getInstance(SystemLocale))
            .apply { this.strength = Collator.PRIMARY }
            .freeze() as RuleBasedCollator
    }
}

@Serializable
enum class TabStylePreference(val stringId: Int) {
    TEXT_AND_ICON(R.string.preferences_tab_style_text_and_icon),
    TEXT_ONLY(R.string.preferences_tab_style_text_only),
    ICON_ONLY(R.string.preferences_tab_style_icon_only),
}

@Serializable
enum class DarkThemePreference(val stringId: Int, val boolean: Boolean?) {
    SYSTEM(R.string.preferences_dark_theme_system, null),
    DARK(R.string.preferences_dark_theme_dark, true),
    LIGHT(R.string.preferences_dark_theme_light, false),
}

@Serializable
enum class ThemeColorSource(val stringId: Int) {
    DEFAULT(R.string.preferences_theme_color_source_default),
    MATERIAL_YOU(R.string.preferences_theme_color_source_material_you),
    CUSTOM(R.string.preferences_theme_color_source_custom),
}

@Serializable
data class CustomThemeColor(val chromaPercentage: Int, val hueDegrees: Int) {
    fun toColor(lightness: Float): Color {
        return Oklch(lightness, chromaPercentage / 100f * 0.4f, hueDegrees / 180f * PI.toFloat())
            .toColor()
    }
}

@Serializable
enum class ArtworkColorPreference(val stringId: Int) {
    VIBRANT_FIRST(R.string.preferences_artwork_color_vibrant_first),
    MUTED_FIRST(R.string.preferences_artwork_color_muted_first),
    MUTED_ONLY(R.string.preferences_artwork_color_muted_only),
}

@Serializable
enum class ShapePreference(val stringId: Int, val artworkShape: Shape, val cardShape: Shape) {
    SQUARE(R.string.preferences_shape_square, RoundedCornerShape(0.dp), RoundedCornerShape(0.dp)),
    ROUNDED_SQUARE(
        R.string.preferences_shape_rounded_square,
        RoundedCornerShape(8.dp),
        RoundedCornerShape(12.dp),
    ),
    CIRCLE(R.string.preferences_shape_circle, CircleShape, RoundedCornerShape(12.dp)),
}

/** Shape of the fullscreen player artwork, separate from the library/card shape. */
@Serializable
enum class PlayerArtworkShapePreference(val stringId: Int, val shape: Shape) {
    SQUARE(R.string.preferences_player_artwork_shape_square, RoundedCornerShape(0.dp)),
    CIRCLE(R.string.preferences_player_artwork_shape_circle, CircleShape),
}

@Serializable
enum class ArtworkTransitionPreference(val stringId: Int) {
    SLIDE(R.string.preferences_artwork_transition_slide),
    FADE(R.string.preferences_artwork_transition_fade),
    SLIDE_FADE(R.string.preferences_artwork_transition_slide_fade),
    ZOOM_FADE(R.string.preferences_artwork_transition_zoom_fade),
    BLUR_FADE(R.string.preferences_artwork_transition_blur_fade),
    NONE(R.string.preferences_artwork_transition_none),
}

@Serializable(with = ArtworkMotionPreferenceSerializer::class)
enum class ArtworkMotionPreference(val stringId: Int) {
    NONE(R.string.preferences_artwork_motion_none),
    VINYL(R.string.preferences_artwork_motion_vinyl),
    BEAT_PULSE(R.string.preferences_artwork_motion_beat_pulse),
}

/** Maps removed motion values (e.g. the old KEN_BURNS option) to [ArtworkMotionPreference.NONE]. */
object ArtworkMotionPreferenceSerializer : KSerializer<ArtworkMotionPreference> {
    override val descriptor =
        PrimitiveSerialDescriptor("ArtworkMotionPreference", PrimitiveKind.STRING)

    override fun serialize(encoder: Encoder, value: ArtworkMotionPreference) {
        encoder.encodeString(value.name)
    }

    override fun deserialize(decoder: Decoder): ArtworkMotionPreference {
        val name = decoder.decodeString()
        return ArtworkMotionPreference.entries.firstOrNull { it.name == name }
            ?: ArtworkMotionPreference.NONE
    }
}

@Stable
fun Track.getArtworkColor(preference: ArtworkColorPreference): Color {
    return if (this === InvalidTrack) GRAY
    else
        when (preference) {
            ArtworkColorPreference.VIBRANT_FIRST ->
                vibrantColor ?: mutedColor ?: if (hasArtwork) GRAY else fileName.hashColor()
            ArtworkColorPreference.MUTED_FIRST ->
                mutedColor ?: vibrantColor ?: if (hasArtwork) GRAY else fileName.hashColor()
            ArtworkColorPreference.MUTED_ONLY ->
                mutedColor
                    ?: vibrantColor?.toOklch()?.copy(c = 0.05f)?.toColor()
                    ?: if (hasArtwork) GRAY else fileName.hashColor()
        }
}

@Serializable
enum class HighResArtworkPreference(
    val stringId: Int,
    val player: Boolean,
    val library: Boolean,
    val small: Boolean,
) {
    NEVER(R.string.preferences_high_res_artwork_never, false, false, false),
    PLAYER_ONLY(R.string.preferences_high_res_artwork_player_only, true, false, false),
    LARGE_ONLY(R.string.preferences_high_res_artwork_large_only, true, true, false),
    ALWAYS(R.string.preferences_high_res_artwork_always, true, true, true),
}

@Serializable
enum class LyricsDisplayPreference(val stringId: Int) {
    DISABLED(R.string.preferences_lyrics_display_disabled),
    DEFAULT(R.string.preferences_lyrics_display_default),
    TWO_LINES(R.string.preferences_lyrics_display_two_lines),
}

@Serializable
enum class DefaultShuffleMode(val stringId: Int) {
    KEEP_CURRENT(R.string.preferences_default_shuffle_mode_keep_current),
    OFF(R.string.preferences_default_shuffle_mode_off),
    ON(R.string.preferences_default_shuffle_mode_on),
}

@Serializable
enum class PreviousButtonRestartsCurrentTrack(val seconds: Int?) {
    AFTER_3_SECONDS(3),
    AFTER_10_SECONDS(10),
    AFTER_30_SECONDS(30),
    NEVER(null);

    val maxSeekToPreviousPositionMs: Long
        get() = seconds?.let { it * 1_000L } ?: Long.MAX_VALUE
}

@Serializable
enum class WidgetLayout(val stringId: Int, val previewId: Int, val standaloneArtwork: Boolean) {
    SMALL(R.string.preferences_widget_layout_small, R.drawable.widget_preview_small, false),
    MEDIUM(R.string.preferences_widget_layout_medium, R.drawable.widget_preview_medium, false),
    LARGE(R.string.preferences_widget_layout_large, R.drawable.widget_preview_large, false),
    EXTRA_LARGE(
        R.string.preferences_widget_layout_extra_large,
        R.drawable.widget_preview_extra_large,
        false,
    ),
    SIDE_ARTWORK(
        R.string.preferences_widget_layout_side_artwork,
        R.drawable.widget_preview_side_artwork,
        true,
    ),
    SIDE_ARTWORK_LARGE(
        R.string.preferences_widget_layout_side_artwork_large,
        R.drawable.widget_preview_side_artwork_large,
        true,
    ),
}
