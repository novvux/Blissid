@file:OptIn(
    ExperimentalMaterial3Api::class,
    ExperimentalPermissionsApi::class,
    ExperimentalSerializationApi::class,
)

package org.sunsetware.phocid.ui.views.preferences

import android.Manifest
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.Help
import androidx.compose.material.icons.automirrored.filled.Label
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material.icons.automirrored.filled.Undo
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.AdsClick
import androidx.compose.material.icons.filled.Album
import androidx.compose.material.icons.filled.AllInbox
import androidx.compose.material.icons.filled.Attribution
import androidx.compose.material.icons.filled.Balance
import androidx.compose.material.icons.filled.BarChart
import androidx.compose.material.icons.filled.BatterySaver
import androidx.compose.material.icons.filled.Block
import androidx.compose.material.icons.filled.BugReport
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ClearAll
import androidx.compose.material.icons.filled.Colorize
import androidx.compose.material.icons.filled.Commit
import androidx.compose.material.icons.filled.CompareArrows
import androidx.compose.material.icons.filled.Contrast
import androidx.compose.material.icons.filled.DarkMode
import androidx.compose.material.icons.filled.Dashboard
import androidx.compose.material.icons.filled.DashboardCustomize
import androidx.compose.material.icons.filled.DataObject
import androidx.compose.material.icons.filled.Diversity1
import androidx.compose.material.icons.filled.DoNotTouch
import androidx.compose.material.icons.filled.DocumentScanner
import androidx.compose.material.icons.filled.FolderSpecial
import androidx.compose.material.icons.filled.FormatColorFill
import androidx.compose.material.icons.filled.FormatColorReset
import androidx.compose.material.icons.filled.Functions
import androidx.compose.material.icons.filled.Gradient
import androidx.compose.material.icons.filled.GraphicEq
import androidx.compose.material.icons.filled.Hd
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.HourglassFull
import androidx.compose.material.icons.filled.ImportExport
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Link
import androidx.compose.material.icons.filled.MotionPhotosAuto
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.Palette
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PermMedia
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.PlayCircleOutline
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.RoundedCorner
import androidx.compose.material.icons.filled.SafetyDivider
import androidx.compose.material.icons.filled.Save
import androidx.compose.material.icons.filled.ShapeLine
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material.icons.filled.ShuffleOn
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material.icons.filled.SortByAlpha
import androidx.compose.material.icons.filled.SpaceDashboard
import androidx.compose.material.icons.filled.Storage
import androidx.compose.material.icons.filled.Subtitles
import androidx.compose.material.icons.filled.Swipe
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.Tab
import androidx.compose.material.icons.filled.TableRows
import androidx.compose.material.icons.filled.Timer
import androidx.compose.material.icons.filled.UploadFile
import androidx.compose.material.icons.filled.ZoomIn
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.google.accompanist.permissions.ExperimentalPermissionsApi
import com.google.accompanist.permissions.PermissionState
import com.google.accompanist.permissions.isGranted
import com.google.accompanist.permissions.rememberPermissionState
import com.ibm.icu.number.Notation
import com.ibm.icu.number.NumberFormatter
import com.ibm.icu.number.Precision
import com.ibm.icu.text.Collator
import com.ibm.icu.text.ListFormatter
import com.ibm.icu.text.SimpleDateFormat
import com.ibm.icu.util.MeasureUnit
import java.io.File
import java.nio.charset.Charset
import java.time.LocalDateTime
import java.util.Locale
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.json.encodeToStream
import org.apache.commons.io.FilenameUtils
import org.sunsetware.phocid.BuildConfig
import org.sunsetware.phocid.MainViewModel
import org.sunsetware.phocid.R
import org.sunsetware.phocid.TopLevelScreen
import org.sunsetware.phocid.UiManager
import org.sunsetware.phocid.data.AnalysisIndex
import org.sunsetware.phocid.data.ArtworkColorPreference
import org.sunsetware.phocid.data.ArtworkMotionPreference
import org.sunsetware.phocid.data.ArtworkTransitionPreference
import org.sunsetware.phocid.data.DarkThemePreference
import org.sunsetware.phocid.data.DataBackup
import org.sunsetware.phocid.data.DataJson
import org.sunsetware.phocid.data.DefaultShuffleMode
import org.sunsetware.phocid.data.HighResArtworkPreference
import org.sunsetware.phocid.data.LibraryIndex
import org.sunsetware.phocid.data.ListeningHistory
import org.sunsetware.phocid.data.LyricsDisplayPreference
import org.sunsetware.phocid.data.PlayerArtworkShapePreference
import org.sunsetware.phocid.data.PlayerManager
import org.sunsetware.phocid.data.PortableRecommendations
import org.sunsetware.phocid.data.Preferences
import org.sunsetware.phocid.data.PreviousButtonRestartsCurrentTrack
import org.sunsetware.phocid.data.RecommendationMetric
import org.sunsetware.phocid.data.ShapePreference
import org.sunsetware.phocid.data.TabStylePreference
import org.sunsetware.phocid.data.buildPortableRecommendations
import org.sunsetware.phocid.data.compactAnalysisIndex
import org.sunsetware.phocid.data.integratePortableRecommendations
import org.sunsetware.phocid.globals.GlobalData
import org.sunsetware.phocid.globals.Strings
import org.sunsetware.phocid.globals.format
import org.sunsetware.phocid.ui.components.Scrollbar
import org.sunsetware.phocid.ui.components.UtilityListHeader
import org.sunsetware.phocid.ui.components.UtilityListItem
import org.sunsetware.phocid.ui.components.UtilityListItemWithCustomSubtitle
import org.sunsetware.phocid.ui.components.UtilitySwitchListItem
import org.sunsetware.phocid.ui.components.negativePadding
import org.sunsetware.phocid.ui.theme.Typography
import org.sunsetware.phocid.ui.views.library.LibraryTrackClickAction
import org.sunsetware.phocid.ui.views.player.PlayerScreenLayoutType
import org.sunsetware.phocid.ui.views.playlist.PlaylistIoScreen
import org.sunsetware.phocid.ui.views.playlist.PlaylistIoSettingsDialog
import org.sunsetware.phocid.utils.combine
import org.sunsetware.phocid.utils.icuFormat
import org.sunsetware.phocid.utils.roundToIntOrZero

private const val DISABLED_ALPHA = 0.5f

@Stable
object PreferencesScreen : TopLevelScreen() {
    private val lazyListState = LazyListState()
    private val pages =
        listOf(
            Interface,
            HomeScreen,
            NowPlaying,
            Playback,
            Recommendations,
            Indexing,
            Statistics,
            Data,
            About,
        )

    @Composable
    override fun Compose(viewModel: MainViewModel) {
        Scaffold(
            topBar = {
                key(MaterialTheme.colorScheme) {
                    TopAppBar(
                        title = { Text(Strings[R.string.preferences]) },
                        navigationIcon = {
                            IconButton(onClick = { viewModel.uiManager.back() }) {
                                Icon(
                                    Icons.AutoMirrored.Filled.ArrowBack,
                                    Strings[R.string.commons_back],
                                )
                            }
                        },
                    )
                }
            },
        ) { scaffoldPadding ->
            Surface(
                modifier = Modifier.fillMaxSize().padding(scaffoldPadding),
                color = MaterialTheme.colorScheme.background,
            ) {
                Scrollbar(lazyListState, { null }, false) {
                    LazyColumn(state = lazyListState) {
                        items(pages) { page ->
                            UtilityListItemWithCustomSubtitle(
                                title = Strings[page.stringId],
                                lead = { LeadIcon(page.icon) },
                                subtitle = {
                                    ExamplesSubtitle(
                                        page.items
                                            .filter {
                                                it !is Item.ConditionalClickable &&
                                                    it !is Item.Header
                                            }
                                            .map { it.title() },
                                    )
                                },
                                modifier =
                                    Modifier.clickable {
                                        viewModel.uiManager.openTopLevelScreen(
                                            PreferencesSubscreen(page),
                                        )
                                    },
                            )
                        }
                    }
                }
            }
        }
    }
}

@Stable
private class PreferencesSubscreen(private val page: Page) : TopLevelScreen() {
    private val lazyListState = LazyListState()

    @Composable
    override fun Compose(viewModel: MainViewModel) {
        val context = LocalContext.current
        val coroutineScope = rememberCoroutineScope()
        val preferences by viewModel.preferences.collectAsStateWithLifecycle()
        val listeningHistory by viewModel.listeningHistory.collectAsStateWithLifecycle()
        val libraryIndex by viewModel.libraryIndex.collectAsStateWithLifecycle()
        val analysisIndex by viewModel.analysisIndex.collectAsStateWithLifecycle()
        val filteredTrackCount by
            remember(viewModel, coroutineScope) {
                    viewModel.unfilteredTrackIndex.combine(
                        coroutineScope,
                        viewModel.libraryIndex,
                    ) { unfiltered, filtered ->
                        unfiltered.tracks.size - filtered.tracks.size
                    }
                }
                .collectAsStateWithLifecycle()
        val logcatDumpPath = remember {
            context.getExternalFilesDir(null)?.let { FilenameUtils.concat(it.path, "logcat.txt") }
        }
        val imagesPermissionState =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                rememberPermissionState(Manifest.permission.READ_MEDIA_IMAGES)
            } else null
        val partialImagesPermissionState =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                rememberPermissionState(Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            } else {
                null
            }
        val preferencesScreenContext =
            PreferencesScreenContext(
                context,
                coroutineScope,
                viewModel.uiManager,
                viewModel.playerManager,
                preferences,
                viewModel::updatePreferences,
                { force -> viewModel.scanLibrary(force) },
                filteredTrackCount,
                logcatDumpPath,
                imagesPermissionState,
                partialImagesPermissionState,
                listeningHistory,
                libraryIndex,
                analysisIndex,
            )

        Scaffold(
            topBar = {
                key(MaterialTheme.colorScheme) {
                    TopAppBar(
                        title = { Text(Strings[page.stringId]) },
                        navigationIcon = {
                            IconButton(onClick = { viewModel.uiManager.back() }) {
                                Icon(
                                    Icons.AutoMirrored.Filled.ArrowBack,
                                    Strings[R.string.commons_back],
                                )
                            }
                        },
                    )
                }
            },
        ) { scaffoldPadding ->
            Surface(
                modifier = Modifier.fillMaxSize().padding(scaffoldPadding),
                color = MaterialTheme.colorScheme.background,
            ) {
                Scrollbar(lazyListState, { null }, false) {
                    LazyColumn(state = lazyListState) {
                        items(page.items) { item ->
                            when (item) {
                                is Item.Header -> UtilityListHeader(item.title())
                                is Item.NonInteractive -> {
                                    val enabled = with(item) { preferencesScreenContext.enabled() }
                                    UtilityListItem(
                                        title = item.title(),
                                        subtitle =
                                            with(item) { preferencesScreenContext.subtitle() },
                                        lead = { LeadIcon(item.icon) },
                                        modifier =
                                            Modifier.alpha(if (enabled) 1f else DISABLED_ALPHA),
                                    )
                                }
                                is Item.Actions -> {
                                    UtilityListItem(
                                        title = item.title(),
                                        subtitle =
                                            with(item) { preferencesScreenContext.subtitle() },
                                        lead = { LeadIcon(item.icon) },
                                        actions = {
                                            Row(
                                                modifier = Modifier.negativePadding(end = 12.dp),
                                            ) {
                                                for (action in item.actions) {
                                                    IconButton(
                                                        onClick = {
                                                            with(action) {
                                                                preferencesScreenContext.onClick()
                                                            }
                                                        },
                                                    ) {
                                                        Icon(action.icon, action.title())
                                                    }
                                                }
                                            }
                                        },
                                    )
                                }
                                is Item.Clickable<*> -> {
                                    if (with(item) { preferencesScreenContext.visibility() }) {
                                        val enabled =
                                            with(item) { preferencesScreenContext.enabled() }
                                        UtilityListItem(
                                            title = item.title(),
                                            subtitle =
                                                with(item) {
                                                    preferencesScreenContext.subtitle(
                                                        value(preferences),
                                                    )
                                                },
                                            lead = { LeadIcon(item.icon) },
                                            actions = {
                                                if (item.action != null) {
                                                    IconButton(
                                                        onClick = {
                                                            with(item.action) {
                                                                preferencesScreenContext.third()
                                                            }
                                                        },
                                                        modifier =
                                                            Modifier.negativePadding(end = 12.dp),
                                                    ) {
                                                        Icon(
                                                            item.action.second,
                                                            item.action.first(),
                                                        )
                                                    }
                                                }
                                            },
                                            modifier =
                                                Modifier.alpha(if (enabled) 1f else DISABLED_ALPHA)
                                                    .clickable(enabled = enabled) {
                                                        with(item) {
                                                            preferencesScreenContext.onClick()
                                                        }
                                                    },
                                        )
                                    }
                                }
                                is Item.ConditionalClickable -> {
                                    if (with(item) { preferencesScreenContext.visibility() }) {
                                        UtilityListItem(
                                            title = item.title(),
                                            subtitle =
                                                with(item) { preferencesScreenContext.subtitle() },
                                            lead = { LeadIcon(item.icon) },
                                            modifier =
                                                Modifier.clickable {
                                                    with(item) {
                                                        preferencesScreenContext.onClick()
                                                    }
                                                },
                                        )
                                    }
                                }
                                is Item.Toggle -> {
                                    val enabled = with(item) { preferencesScreenContext.enabled() }
                                    UtilitySwitchListItem(
                                        title = item.title(),
                                        subtitle =
                                            with(item) {
                                                preferencesScreenContext.subtitle(
                                                    value(preferences),
                                                )
                                            },
                                        lead = { LeadIcon(item.icon) },
                                        checked = item.value(preferences),
                                        enabled = enabled,
                                        modifier =
                                            Modifier.alpha(if (enabled) 1f else DISABLED_ALPHA),
                                        onCheckedChange = { checked ->
                                            viewModel.updatePreferences {
                                                item.onSetValue(it, checked)
                                            }
                                        },
                                    )
                                }
                                is Item.InlineSlider -> {
                                    if (with(item) { preferencesScreenContext.visibility() }) {
                                        val enabled =
                                            with(item) { preferencesScreenContext.enabled() }
                                        val textAlpha = if (enabled) 1f else DISABLED_ALPHA
                                        val current = item.value(preferences)
                                        // Edited locally while dragging; persisted on release so a
                                        // drag doesn't rewrite the preferences file every frame.
                                        var draft by
                                            remember(item, current) {
                                                mutableFloatStateOf(current)
                                            }
                                        Column(
                                            modifier =
                                                Modifier.fillMaxWidth()
                                                    .padding(horizontal = 24.dp, vertical = 8.dp),
                                        ) {
                                            Row(
                                                modifier = Modifier.alpha(textAlpha),
                                                verticalAlignment = Alignment.CenterVertically,
                                            ) {
                                                LeadIcon(item.icon)
                                                Text(
                                                    text = item.title(),
                                                    style = Typography.bodyLarge,
                                                    modifier = Modifier.weight(1f),
                                                )
                                                Text(
                                                    text = item.numberFormatter(draft),
                                                    style = Typography.bodyMedium,
                                                    color =
                                                        MaterialTheme.colorScheme.onSurfaceVariant,
                                                )
                                            }
                                            Slider(
                                                value = draft,
                                                onValueChange = {
                                                    draft = it.roundToInt().toFloat()
                                                },
                                                onValueChangeFinished = {
                                                    viewModel.updatePreferences {
                                                        item.onSetValue(it, draft)
                                                    }
                                                },
                                                modifier =
                                                    Modifier.padding(start = 56.dp).semantics {
                                                        contentDescription = item.title()
                                                    },
                                                valueRange = item.min..item.max,
                                                steps = item.steps,
                                                enabled = enabled,
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun LeadIcon(icon: ImageVector) {
    Box(modifier = Modifier.padding(end = 16.dp).size(40.dp), contentAlignment = Alignment.Center) {
        Icon(icon, null)
    }
}

@Composable
private fun ExamplesSubtitle(examples: List<String>) {
    Layout(
        content = {
            Text(
                text = examples[0],
                style = Typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                overflow = TextOverflow.Ellipsis,
                maxLines = 1,
            )
            Text(
                text = Strings[R.string.preferences_example_ellipsis],
                style = Typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            examples.take(3).forEachIndexed { index, item ->
                Text(
                    text = item,
                    style = Typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (index < min(examples.size, 3) - 1) {
                    Text(
                        text = Strings[R.string.preferences_example_separator],
                        style = Typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        },
    ) { measurables, constraints ->
        val lineHeight = Typography.bodySmall.lineHeight.roundToPx()
        val measureConstraints = Constraints(minHeight = lineHeight, maxHeight = lineHeight)
        val truncatedFirstItem =
            measurables[0].measure(
                Constraints(
                    maxWidth = constraints.maxWidth,
                    minHeight = lineHeight,
                    maxHeight = lineHeight,
                ),
            )
        val ellipsis = measurables[1].measure(measureConstraints)
        val items =
            measurables.drop(1).chunked(2).mapIndexed { index, pair ->
                if (index == 0) null to pair[1] else pair[0] to pair[1]
            }
        var x = 0
        var truncated = examples.size > 3

        layout(constraints.maxWidth, lineHeight) {
            for ((separator, item) in items) {
                val separatorPlaceable = separator?.measure(measureConstraints)
                val itemPlaceable = item.measure(measureConstraints)
                val separatorWidth = separatorPlaceable?.measuredWidth ?: 0
                if (
                    separatorWidth + itemPlaceable.measuredWidth <=
                        constraints.maxWidth - (ellipsis.measuredWidth) - x
                ) {
                    separatorPlaceable?.placeRelative(x, 0)
                    itemPlaceable.placeRelative(x + separatorWidth, 0)
                    x += separatorWidth + itemPlaceable.measuredWidth
                } else {
                    truncated = true
                    break
                }
            }

            if (truncated) {
                if (x == 0) {
                    truncatedFirstItem.placeRelative(0, 0)
                } else {
                    ellipsis.placeRelative(x, 0)
                }
            }
        }
    }
}

private val Interface =
    Page(
        R.string.preferences_interface,
        Icons.Filled.Dashboard,
        listOf(
            Item.SingleChoice(
                title = { Strings[R.string.preferences_dark_theme] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.DarkMode,
                options = DarkThemePreference.entries,
                value = { it.darkTheme },
                onSetValue = { preferences, new -> preferences.copy(darkTheme = new) },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_theme_color] },
                subtitle = { Strings[it.stringId] },
                icon = Icons.Filled.Palette,
                value = { it.themeColorSource },
                onClick = { uiManager.openDialog(PreferencesThemeColorDialog()) },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_pure_background_color] },
                subtitle = { null },
                icon = Icons.Filled.Contrast,
                value = { it.pureBackgroundColor },
                onSetValue = { preferences, new -> preferences.copy(pureBackgroundColor = new) },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_artwork_color] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.Colorize,
                options = ArtworkColorPreference.entries,
                value = { it.artworkColorPreference },
                onSetValue = { preferences, new -> preferences.copy(artworkColorPreference = new) },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_shape] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.RoundedCorner,
                options = ShapePreference.entries,
                value = { it.shapePreference },
                onSetValue = { preferences, new -> preferences.copy(shapePreference = new) },
            ),
            Item.Slider(
                title = { Strings[R.string.preferences_ui_scaling] },
                numberFormatter = { Strings[R.string.preferences_multiplier_number].icuFormat(it) },
                icon = Icons.Filled.ZoomIn,
                value = { it.densityMultiplier },
                default = 1f,
                min = 0.5f,
                max = 2f,
                steps = 200 - 50 - 1,
                onSetValue = { preferences, new -> preferences.copy(densityMultiplier = new) },
            ),
            Item.Slider(
                title = { Strings[R.string.preferences_swipe_threshold] },
                numberFormatter = { Strings[R.string.preferences_multiplier_number].icuFormat(it) },
                icon = Icons.Filled.Swipe,
                value = { it.swipeThresholdMultiplier },
                default = 1f,
                min = 0.1f,
                max = 10f,
                steps = 100 - 1 - 1,
                onSetValue = { preferences, new ->
                    preferences.copy(swipeThresholdMultiplier = new)
                },
            ),
            Item.OrderAndVisibility(
                title = { Strings[R.string.preferences_notification_buttons] },
                subtitle = { preferences ->
                    preferences.notificationButtons
                        .takeIf { it.isNotEmpty() }
                        ?.let { buttons ->
                            ListFormatter.getInstance().format(buttons.map { Strings[it.stringId] })
                        } ?: Strings[R.string.preferences_notification_buttons_none]
                },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.Notifications,
                value = { it.notificationButtonOrderAndVisibility },
                onSetValue = { preferences, new ->
                    preferences.copy(notificationButtonOrderAndVisibility = new)
                },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_high_res_artwork] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.Hd,
                options = HighResArtworkPreference.entries,
                value = { it.highResArtworkPreference },
                onSetValue = { preferences, new ->
                    preferences.copy(highResArtworkPreference = new)
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_always_show_hint_on_scroll] },
                subtitle = { null },
                icon = Icons.AutoMirrored.Filled.Label,
                value = { it.alwaysShowHintOnScroll },
                onSetValue = { preferences, new -> preferences.copy(alwaysShowHintOnScroll = new) },
            ),
            Item.TextInput(
                title = { Strings[R.string.preferences_conjunction_symbol] },
                subtitle = { Strings[R.string.preferences_conjunction_symbol_subtitle] },
                icon = Icons.Filled.SafetyDivider,
                value = { it.conjunctionSymbol },
                placeholder = { Strings[R.string.symbol_conjunction] },
                allowEmpty = true,
                updatePreferences = { preferences, value ->
                    preferences.copy(conjunctionSymbol = value)
                },
            ),
        ),
    )

private val HomeScreen =
    Page(
        R.string.preferences_home_screen,
        Icons.Filled.Home,
        listOf(
            Item.OrderAndVisibility(
                title = { Strings[R.string.preferences_tabs] },
                subtitle = { preferences ->
                    preferences.tabs.let { buttons ->
                        ListFormatter.getInstance()
                            .format(buttons.map { Strings[it.type.stringId] })
                    }
                },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.DashboardCustomize,
                value = { it.tabOrderAndVisibility },
                onSetValue = { preferences, new -> preferences.copy(tabOrderAndVisibility = new) },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_scrollable_tabs] },
                subtitle = { null },
                icon = Icons.Filled.Swipe,
                value = { it.scrollableTabs },
                onSetValue = { preferences, new -> preferences.copy(scrollableTabs = new) },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_tab_style] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.Tab,
                options = TabStylePreference.entries,
                value = { it.tabStyle },
                onSetValue = { preferences, new -> preferences.copy(tabStyle = new) },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_folder_tab_root] },
                subtitle = { it?.let { "/$it" } ?: Strings[R.string.commons_automatic] },
                icon = Icons.Filled.FolderSpecial,
                value = { it.folderTabRoot },
                onClick = {
                    uiManager.openDialog(
                        PreferencesFolderPickerDialog(
                            unfiltered = false,
                            initialPath = preferences.folderTabRoot,
                            onConfirmOrDismiss = { path ->
                                if (path != null) {
                                    updatePreferences { it.copy(folderTabRoot = path) }
                                }
                            },
                        ),
                    )
                },
                action =
                    Triple(
                        { Strings[R.string.commons_reset] },
                        Icons.AutoMirrored.Filled.Undo,
                        { updatePreferences { it.copy(folderTabRoot = null) } },
                    ),
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_colored_cards] },
                subtitle = { null },
                icon = Icons.Filled.FormatColorFill,
                value = { it.coloredCards },
                onSetValue = { preferences, new -> preferences.copy(coloredCards = new) },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_library_track_click_action] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.AdsClick,
                options = LibraryTrackClickAction.entries,
                value = { it.libraryTrackClickAction },
                onSetValue = { preferences, new ->
                    preferences.copy(libraryTrackClickAction = new)
                },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_sorting_language] },
                itemName = {
                    if (it == null) Strings[R.string.preferences_sorting_language_system]
                    else "${it.displayName} (${it.toLanguageTag()})"
                },
                icon = Icons.Filled.SortByAlpha,
                options =
                    listOf(null) +
                        Collator.getAvailableLocales()
                            .sortedBy { it.toLanguageTag() }
                            .filter { it.language != "zh" || it.country.isEmpty() },
                value = { it.sortingLocale },
                onSetValue = { preferences, new ->
                    preferences.copy(sortingLocaleLanguageTag = new?.toLanguageTag())
                },
            ),
        ),
    )

private val NowPlaying =
    Page(
        R.string.preferences_now_playing,
        Icons.Filled.PlayCircleOutline,
        listOf(
            Item.SingleChoice(
                title = { Strings[R.string.preferences_player_screen_layout] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.SpaceDashboard,
                options = PlayerScreenLayoutType.entries,
                value = { it.playerScreenLayout },
                onSetValue = { preferences, new -> preferences.copy(playerScreenLayout = new) },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_player_artwork_shape] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.ShapeLine,
                options = PlayerArtworkShapePreference.entries,
                value = { it.playerArtworkShape },
                onSetValue = { preferences, new -> preferences.copy(playerArtworkShape = new) },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_artwork_transition] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.Swipe,
                options = ArtworkTransitionPreference.entries,
                value = { it.artworkTransition },
                onSetValue = { preferences, new -> preferences.copy(artworkTransition = new) },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_artwork_motion] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.MotionPhotosAuto,
                options = ArtworkMotionPreference.entries,
                value = { it.artworkMotion },
                onSetValue = { preferences, new -> preferences.copy(artworkMotion = new) },
            ),
            Item.InlineSlider(
                title = { Strings[R.string.preferences_artwork_vinyl_speed] },
                icon = Icons.Filled.Album,
                numberFormatter = {
                    Strings[R.string.preferences_artwork_vinyl_speed_rpm].icuFormat(it.roundToInt())
                },
                value = { it.vinylRotationRpm.toFloat() },
                min = 2f,
                max = 24f,
                steps = 21,
                enabled = { preferences.artworkMotion == ArtworkMotionPreference.VINYL },
                onSetValue = { preferences, new ->
                    preferences.copy(vinylRotationRpm = new.roundToInt())
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_colored_player] },
                subtitle = { Strings[R.string.preferences_colored_player_subtitle] },
                icon = Icons.Filled.FormatColorFill,
                value = { it.coloredPlayer },
                onSetValue = { preferences, new -> preferences.copy(coloredPlayer = new) },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_colorful_player_background] },
                subtitle = { null },
                icon = Icons.Filled.Gradient,
                value = { it.colorfulPlayerBackground },
                onSetValue = { preferences, new ->
                    preferences.copy(colorfulPlayerBackground = new)
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_swipe_to_remove_from_queue] },
                subtitle = { null },
                icon = Icons.Filled.ClearAll,
                value = { it.swipeToRemoveFromQueue },
                onSetValue = { preferences, new -> preferences.copy(swipeToRemoveFromQueue = new) },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_lyrics_display] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.Subtitles,
                options = LyricsDisplayPreference.entries,
                value = { it.lyricsDisplay },
                onSetValue = { preferences, new -> preferences.copy(lyricsDisplay = new) },
            ),
            Item.Slider(
                title = { Strings[R.string.preferences_lyrics_scaling] },
                numberFormatter = { Strings[R.string.preferences_multiplier_number].icuFormat(it) },
                icon = Icons.Filled.ZoomIn,
                value = { it.lyricsSizeMultiplier },
                default = 1f,
                min = 0.5f,
                max = 4f,
                steps = 400 - 50 - 1,
                onSetValue = { preferences, new -> preferences.copy(lyricsSizeMultiplier = new) },
            ),
        ),
    )

private val Playback =
    Page(
        R.string.preferences_playback,
        Icons.AutoMirrored.Filled.VolumeUp,
        listOf(
            Item.Toggle(
                title = { Strings[R.string.preferences_play_on_output_device_connection] },
                subtitle = { null },
                icon = Icons.Filled.PlayArrow,
                value = { it.playOnOutputDeviceConnection },
                onSetValue = { preferences, new ->
                    preferences.copy(playOnOutputDeviceConnection = new)
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_pause_on_focus_loss] },
                subtitle = { null },
                icon = Icons.Filled.Pause,
                value = { it.pauseOnFocusLoss },
                onSetValue = { preferences, new -> preferences.copy(pauseOnFocusLoss = new) },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_previous_button_restarts_current_track] },
                itemName = {
                    if (it == PreviousButtonRestartsCurrentTrack.NEVER) {
                        Strings[R.string.preferences_previous_button_restarts_current_track_never]
                    } else {
                        Strings[R.string.preferences_previous_button_restarts_current_track_after]
                            .icuFormat(it.seconds)
                    }
                },
                icon = Icons.Filled.SkipPrevious,
                options = PreviousButtonRestartsCurrentTrack.entries,
                value = { it.previousButtonRestartsCurrentTrack },
                onSetValue = { preferences, new ->
                    preferences.copy(previousButtonRestartsCurrentTrack = new)
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_crossfade] },
                subtitle = { Strings[R.string.preferences_crossfade_subtitle] },
                icon = Icons.Filled.CompareArrows,
                value = { it.crossfadeDurationSeconds > 0 },
                onSetValue = { preferences, new ->
                    preferences.copy(
                        crossfadeDurationSeconds =
                            if (new) preferences.crossfadeDurationSeconds.takeIf { it > 0 } ?: 5
                            else 0,
                    )
                },
            ),
            Item.InlineSlider(
                title = { Strings[R.string.preferences_crossfade_duration] },
                icon = Icons.Filled.Timer,
                numberFormatter = {
                    if (it <= 0f) Strings[R.string.preferences_crossfade_off]
                    else Strings[R.string.preferences_crossfade_seconds].icuFormat(it.roundToInt())
                },
                value = { it.crossfadeDurationSeconds.toFloat() },
                min = 1f,
                max = 12f,
                steps = 0,
                enabled = { preferences.crossfadeDurationSeconds > 0 },
                onSetValue = { preferences, new ->
                    preferences.copy(crossfadeDurationSeconds = new.roundToInt())
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_crossfade_beat_matching] },
                subtitle = { Strings[R.string.preferences_crossfade_beat_matching_subtitle] },
                icon = Icons.Filled.GraphicEq,
                enabled = { preferences.crossfadeDurationSeconds > 0 },
                value = { it.crossfadeBeatMatching },
                onSetValue = { preferences, new ->
                    preferences.copy(crossfadeBeatMatching = new)
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_reshuffle_on_repeat] },
                subtitle = { null },
                icon = Icons.Filled.Shuffle,
                value = { it.reshuffleOnRepeat },
                onSetValue = { preferences, new -> preferences.copy(reshuffleOnRepeat = new) },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_default_shuffle_mode_track] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.ShuffleOn,
                options = DefaultShuffleMode.entries,
                value = { it.defaultShuffleModeTrack },
                onSetValue = { preferences, new ->
                    preferences.copy(defaultShuffleModeTrack = new)
                },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_default_shuffle_mode_list] },
                itemName = { Strings[it.stringId] },
                icon = Icons.Filled.ShuffleOn,
                options = DefaultShuffleMode.entries,
                value = { it.defaultShuffleModeList },
                onSetValue = { preferences, new -> preferences.copy(defaultShuffleModeList = new) },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_audio_offloading] },
                subtitle = { Strings[R.string.preferences_audio_offloading_subtitle] },
                icon = Icons.Filled.BatterySaver,
                value = { it.audioOffloading },
                onSetValue = { preferences, new -> preferences.copy(audioOffloading = new) },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_system_equalizer] },
                subtitle = { null },
                icon = Icons.Filled.BarChart,
                onClick = {
                    if (!playerManager.openSystemEqualizer(context)) {
                        uiManager.toast(Strings[R.string.toast_cant_open_system_equalizer])
                    }
                },
            ),
        ),
    )

private val Recommendations =
    Page(
        R.string.preferences_recommendations,
        Icons.Filled.BarChart,
        listOf(
            // Master switch: the rest of this page only affects anything once tracks have been
            // analyzed, so it leads and gates the controls below.
            Item.Toggle(
                title = { Strings[R.string.preferences_recommendation_bliss_analysis] },
                subtitle = { null },
                icon = Icons.Filled.GraphicEq,
                value = { it.blissAnalysisEnabled },
                onSetValue = { preferences, new ->
                    preferences.copy(
                        blissAnalysisEnabled = new,
                        blissAnalysisPromptShown = true,
                    )
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_autoplay] },
                subtitle = { Strings[R.string.preferences_autoplay_subtitle] },
                icon = Icons.AutoMirrored.Filled.QueueMusic,
                enabled = { preferences.blissAnalysisEnabled },
                value = { it.autoplay },
                onSetValue = { preferences, new -> preferences.copy(autoplay = new) },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_recommendation_daily_mix] },
                subtitle = { Strings[R.string.preferences_recommendation_daily_mix_subtitle] },
                icon = Icons.AutoMirrored.Filled.QueueMusic,
                enabled = { preferences.blissAnalysisEnabled },
                value = { it.dailyMixEnabled },
                onSetValue = { preferences, new -> preferences.copy(dailyMixEnabled = new) },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_recommendation_mood_playlists] },
                subtitle = { Strings[R.string.preferences_recommendation_mood_playlists_subtitle] },
                icon = Icons.Filled.DashboardCustomize,
                enabled = { preferences.blissAnalysisEnabled && preferences.statisticsEnabled },
                value = { it.recommendationMoodPlaylistsEnabled },
                onSetValue = { preferences, new ->
                    preferences.copy(recommendationMoodPlaylistsEnabled = new)
                },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_recommendation_daily_mix_restock] },
                subtitle = { null },
                icon = Icons.Filled.Refresh,
                value = {},
                visibility = { preferences.blissAnalysisEnabled },
                enabled = { preferences.dailyMixEnabled },
                onClick = {
                    updatePreferences {
                        it.copy(dailyMixRestockToken = it.dailyMixRestockToken + 1)
                    }
                },
            ),
            Item.SingleChoice(
                title = { Strings[R.string.preferences_recommendation_metric] },
                itemName = { Strings[it.stringId] },
                itemDescription = { Strings[it.descriptionId] },
                icon = Icons.Filled.Functions,
                enabled = { preferences.blissAnalysisEnabled },
                options = RecommendationMetric.entries,
                value = { it.radioMetric },
                onSetValue = { preference, new -> preference.copy(radioMetric = new) },
            ),
            Item.Slider(
                title = { Strings[R.string.preferences_recommendation_count] },
                numberFormatter = { it.toInt().toString() },
                icon = Icons.Filled.TableRows,
                value = { it.radioCount.toFloat() },
                default = 50f,
                min = 10f,
                max = 250f,
                steps = 24,
                enabled = { preferences.blissAnalysisEnabled },
                onSetValue = { preference, new -> preference.copy(radioCount = new.toInt()) },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_recommendation_prefer_different_artists] },
                subtitle = {
                    Strings[R.string.preferences_recommendation_prefer_different_artists_subtitle]
                },
                icon = Icons.Filled.Diversity1,
                enabled = { preferences.blissAnalysisEnabled },
                value = { it.radioPreferDifferentArtists },
                onSetValue = { preferences, new ->
                    preferences.copy(radioPreferDifferentArtists = new)
                },
            ),
            Item.Header { Strings[R.string.preferences_recommendation_algorithms] },
            Item.Toggle(
                title = { Strings[R.string.preferences_recommendation_mmr] },
                subtitle = { Strings[R.string.preferences_recommendation_mmr_subtitle] },
                icon = Icons.Filled.ShuffleOn,
                enabled = { preferences.blissAnalysisEnabled },
                value = { it.recommendationMmrEnabled },
                onSetValue = { preferences, new ->
                    preferences.copy(recommendationMmrEnabled = new)
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_recommendation_ucb] },
                subtitle = { Strings[R.string.preferences_recommendation_ucb_subtitle] },
                icon = Icons.Filled.AdsClick,
                enabled = { preferences.blissAnalysisEnabled && preferences.statisticsEnabled },
                value = { it.recommendationUcbEnabled },
                onSetValue = { preferences, new ->
                    preferences.copy(recommendationUcbEnabled = new)
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_recommendation_feedback] },
                subtitle = { Strings[R.string.preferences_recommendation_feedback_subtitle] },
                icon = Icons.Filled.Block,
                enabled = { preferences.blissAnalysisEnabled && preferences.statisticsEnabled },
                value = { it.recommendationFeedbackEnabled },
                onSetValue = { preferences, new ->
                    preferences.copy(recommendationFeedbackEnabled = new)
                },
            ),
        ),
    )

private val Statistics =
    Page(
        R.string.preferences_statistics,
        Icons.Filled.BarChart,
        listOf(
            Item.Toggle(
                title = { Strings[R.string.preferences_statistics_enabled] },
                subtitle = { Strings[R.string.preferences_statistics_enabled_subtitle] },
                icon = Icons.Filled.BarChart,
                value = { it.statisticsEnabled },
                onSetValue = { preferences, new -> preferences.copy(statisticsEnabled = new) },
            ),
            Item.Header { Strings[R.string.preferences_statistics_elements] },
            Item.Toggle(
                title = { Strings[R.string.preferences_statistics_recent_playlist] },
                subtitle = { Strings[R.string.preferences_statistics_recent_playlist_subtitle] },
                icon = Icons.Filled.History,
                enabled = { preferences.statisticsEnabled },
                value = { it.recentPlaylistEnabled },
                onSetValue = { preferences, new -> preferences.copy(recentPlaylistEnabled = new) },
            ),
            Item.Slider(
                title = { Strings[R.string.preferences_statistics_recent_playlist_track_count] },
                numberFormatter = { it.roundToInt().toString() },
                icon = Icons.Filled.TableRows,
                value = { it.recentPlaylistTrackCount.toFloat() },
                default = 100f,
                min = 10f,
                max = 500f,
                steps = 48,
                enabled = { preferences.statisticsEnabled && preferences.recentPlaylistEnabled },
                onSetValue = { preferences, new ->
                    preferences.copy(recentPlaylistTrackCount = new.roundToInt())
                },
            ),
            Item.Header { Strings[R.string.preferences_statistics_overview] },
            Item.NonInteractive(
                title = { Strings[R.string.preferences_statistics_tracks_played] },
                subtitle = {
                    listeningHistory.entries.values.count { it.playCount > 0 }.toString()
                },
                icon = Icons.Filled.GraphicEq,
                enabled = { preferences.statisticsEnabled },
            ),
            Item.NonInteractive(
                title = { Strings[R.string.preferences_statistics_total_plays] },
                subtitle = { listeningHistory.entries.values.sumOf { it.playCount }.toString() },
                icon = Icons.Filled.PlayArrow,
                enabled = { preferences.statisticsEnabled },
            ),
            Item.NonInteractive(
                title = { Strings[R.string.preferences_statistics_total_skips] },
                subtitle = { listeningHistory.entries.values.sumOf { it.skipCount }.toString() },
                icon = Icons.Filled.SkipNext,
                enabled = { preferences.statisticsEnabled },
            ),
            Item.NonInteractive(
                title = { Strings[R.string.preferences_statistics_listening_time] },
                subtitle = {
                    var totalMs = 0L
                    for ((id, stats) in listeningHistory.entries) {
                        totalMs +=
                            (libraryIndex.tracks[id]?.duration?.inWholeMilliseconds ?: 0L) *
                                stats.playCount
                    }
                    totalMs.milliseconds.format()
                },
                icon = Icons.Filled.HourglassFull,
                enabled = { preferences.statisticsEnabled },
            ),
            Item.NonInteractive(
                title = { Strings[R.string.preferences_statistics_analyzed_tracks] },
                subtitle = {
                    val total = libraryIndex.tracks.size
                    val analyzed =
                        analysisIndex.entries.values.count { entry ->
                            entry.features != null && libraryIndex.tracks.containsKey(entry.id)
                        }
                    "$analyzed / $total"
                },
                icon = Icons.Filled.GraphicEq,
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_statistics_clear] },
                subtitle = { Strings[R.string.preferences_statistics_clear_subtitle] },
                icon = Icons.Filled.ClearAll,
                onClick = {
                    GlobalData.listeningHistory.update { it.clear() }
                    uiManager.toast(Strings[R.string.toast_listening_history_cleared])
                },
            ),
        ),
    )

private val Indexing =
    Page(
        R.string.preferences_indexing,
        Icons.Filled.AllInbox,
        listOf(
            Item.Clickable(
                title = { Strings[R.string.preferences_indexing_help] },
                subtitle = { null },
                icon = Icons.AutoMirrored.Filled.Help,
                onClick = { uiManager.openDialog(PreferencesIndexingHelpDialog()) },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_indexing_scan_library] },
                subtitle = { Strings[R.string.preferences_indexing_scan_library_subtitle] },
                icon = Icons.Filled.Refresh,
                onClick = { scanLibrary(false) },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_indexing_advanced_metadata_extraction] },
                subtitle = {
                    Strings[R.string.preferences_indexing_advanced_metadata_extraction_subtitle]
                },
                icon = Icons.Filled.DocumentScanner,
                value = { it.advancedMetadataExtraction },
                onSetValue = { preferences, new ->
                    preferences.copy(advancedMetadataExtraction = new)
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_indexing_disable_artwork_color_extraction] },
                subtitle = {
                    Strings[R.string.preferences_indexing_disable_artwork_color_extraction_subtitle]
                },
                icon = Icons.Filled.FormatColorReset,
                value = { it.disableArtworkColorExtraction },
                onSetValue = { preferences, new ->
                    preferences.copy(disableArtworkColorExtraction = new)
                },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_indexing_always_rescan_mediastore] },
                subtitle = {
                    Strings[R.string.preferences_indexing_always_rescan_mediastore_subtitle]
                },
                icon = Icons.Filled.Refresh,
                value = { it.alwaysRescanMediaStore },
                onSetValue = { preferences, new -> preferences.copy(alwaysRescanMediaStore = new) },
            ),
            Item.Slider(
                title = { Strings[R.string.preferences_scan_progress_timeout] },
                numberFormatter = {
                    NumberFormatter.withLocale(Locale.getDefault())
                        .notation(Notation.simple())
                        .unit(MeasureUnit.SECOND)
                        .precision(Precision.integer())
                        .format(it)
                        .toString()
                },
                icon = Icons.Filled.HourglassFull,
                value = { it.scanProgressTimeoutSeconds.toFloat() },
                default = 1f,
                min = 0f,
                max = 60f,
                steps = 60 - 0 - 1,
                onSetValue = { preferences, new ->
                    preferences.copy(scanProgressTimeoutSeconds = new.roundToIntOrZero())
                },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_indexing_artist_separators] },
                subtitle = {
                    Strings[R.string.preferences_indexing_artist_separators_subtitle].icuFormat(
                        it.size,
                    )
                },
                icon = Icons.Filled.SafetyDivider,
                value = { it.artistMetadataSeparators },
                onClick = { uiManager.openDialog(PreferencesArtistSeparatorDialog()) },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_indexing_artist_separator_exceptions] },
                subtitle = {
                    Strings[R.string.preferences_indexing_artist_separator_exceptions_subtitle]
                        .icuFormat(it.size)
                },
                icon = Icons.Filled.DoNotTouch,
                value = { it.artistMetadataSeparatorExceptions },
                onClick = { uiManager.openDialog(PreferencesArtistSeparatorExceptionDialog()) },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_indexing_genre_separators] },
                subtitle = {
                    Strings[R.string.preferences_indexing_genre_separators_subtitle].icuFormat(
                        it.size,
                    )
                },
                icon = Icons.Filled.ShapeLine,
                value = { it.genreMetadataSeparators },
                onClick = { uiManager.openDialog(PreferencesGenreSeparatorDialog()) },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_indexing_genre_separator_exceptions] },
                subtitle = {
                    Strings[R.string.preferences_indexing_genre_separator_exceptions_subtitle]
                        .icuFormat(it.size)
                },
                icon = Icons.Filled.DoNotTouch,
                value = { it.genreMetadataSeparatorExceptions },
                onClick = { uiManager.openDialog(PreferencesGenreSeparatorExceptionDialog()) },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_indexing_blacklist] },
                subtitle = {
                    Strings[R.string.preferences_indexing_blacklist_subtitle].icuFormat(
                        it.size,
                        filteredTrackCount,
                    )
                },
                icon = Icons.Filled.Block,
                value = { it.blacklist },
                onClick = { uiManager.openDialog(PreferencesBlacklistDialog()) },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_indexing_whitelist] },
                subtitle = {
                    Strings[R.string.preferences_indexing_whitelist_subtitle].icuFormat(it.size)
                },
                icon = Icons.Filled.Check,
                value = { it.whitelist },
                onClick = { uiManager.openDialog(PreferencesWhitelistDialog()) },
            ),
        ),
    )

private val Data =
    Page(
        R.string.preferences_data,
        Icons.Filled.Storage,
        listOf(
            Item.Header { Strings[R.string.preferences_data_backup] },
            Item.Actions(
                title = { Strings[R.string.preferences_data_full_backup] },
                subtitle = { Strings[R.string.preferences_data_full_backup_subtitle] },
                icon = Icons.Filled.AllInbox,
                actions =
                    listOf(
                        PreferenceAction(
                            { Strings[R.string.preferences_data_export_full_backup] },
                            Icons.Filled.Save,
                            { exportData() },
                        ),
                        PreferenceAction(
                            { Strings[R.string.preferences_data_import_full_backup] },
                            Icons.Filled.UploadFile,
                            { importData() },
                        ),
                    ),
            ),
            Item.Actions(
                title = { Strings[R.string.preferences_data_portable_recommendations] },
                subtitle = {
                    Strings[R.string.preferences_data_portable_recommendations_subtitle]
                },
                icon = Icons.Filled.Share,
                actions =
                    listOf(
                        PreferenceAction(
                            { Strings[R.string.preferences_data_export_portable_recommendations] },
                            Icons.Filled.Save,
                            { exportPortableRecommendations() },
                        ),
                        PreferenceAction(
                            { Strings[R.string.preferences_data_import_portable_recommendations] },
                            Icons.Filled.UploadFile,
                            { importPortableRecommendations() },
                        ),
                    ),
            ),
            Item.Header { Strings[R.string.preferences_data_playlists] },
            Item.Clickable(
                title = { Strings[R.string.preferences_playlist_io_settings] },
                subtitle = { null },
                icon = Icons.Filled.ImportExport,
                onClick = { uiManager.openDialog(PlaylistIoSettingsDialog()) },
            ),
            Item.Clickable(
                title = { Strings[R.string.playlist_io_sync] },
                subtitle = { null },
                icon = Icons.Filled.Sync,
                onClick = { uiManager.openTopLevelScreen(PlaylistIoScreen.sync()) },
            ),
            Item.Header { Strings[R.string.preferences_data_other] },
            Item.SingleChoice(
                title = { Strings[R.string.preferences_text_encoding] },
                itemName = {
                    if (it == null) Strings[R.string.preferences_text_encoding_auto_detect]
                    else Charset.forName(it).displayName()
                },
                icon = Icons.Filled.DataObject,
                options =
                    listOf(null as String?) + Charset.availableCharsets().map { it.value.name() },
                value = { it.charsetName },
                onSetValue = { preferences, new -> preferences.copy(charsetName = new) },
            ),
            Item.Toggle(
                title = { Strings[R.string.preferences_treat_embedded_lyrics_as_lrc] },
                subtitle = { null },
                icon = Icons.Filled.Subtitles,
                value = { it.treatEmbeddedLyricsAsLrc },
                onSetValue = { preferences, new ->
                    preferences.copy(treatEmbeddedLyricsAsLrc = new)
                },
            ),
            Item.ConditionalClickable(
                title = { Strings[R.string.preferences_grant_images_permission] },
                subtitle = { Strings[R.string.preferences_grant_images_permission_subtitle] },
                icon = Icons.Filled.PermMedia,
                visibility = { imagesPermissionState?.status?.isGranted == false },
                onClick = {
                    if (partialImagesPermissionState?.status?.isGranted == true) {
                        context.startActivity(
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                setData(Uri.fromParts("package", context.packageName, null))
                            },
                        )
                    } else {
                        imagesPermissionState?.launchPermissionRequest()
                    }
                },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_dump_logcat] },
                subtitle = {
                    Strings[R.string.preferences_dump_logcat_subtitle].icuFormat(logcatDumpPath)
                },
                icon = Icons.Filled.BugReport,
                onClick = { dumpLogcat() },
            ),
        ),
    )
private val About =
    Page(
        R.string.preferences_about,
        Icons.Filled.Info,
        listOf(
            Item.NonInteractive(
                title = { Strings[R.string.preferences_version] },
                subtitle = { BuildConfig.VERSION_NAME },
                icon = Icons.Filled.Commit,
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_website] },
                subtitle = { Strings[R.string.app_url] },
                icon = Icons.Filled.Link,
                onClick = {
                    context.startActivity(
                        Intent(Intent.ACTION_VIEW, Strings[R.string.app_url].toUri()),
                    )
                },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_license] },
                subtitle = { Strings[R.string.app_license_name] },
                icon = Icons.Filled.Balance,
                onClick = { uiManager.openDialog(PreferencesLicenseDialog()) },
            ),
            Item.Clickable(
                title = { Strings[R.string.preferences_third_party_licenses] },
                subtitle = { null },
                icon = Icons.Filled.Attribution,
                onClick = { uiManager.openDialog(PreferencesThirdPartyLicensesDialog()) },
            ),
        ),
    )

private fun PreferencesScreenContext.dumpLogcat() {
    coroutineScope.launch {
        withContext(Dispatchers.IO) {
            try {
                File(requireNotNull(logcatDumpPath)).bufferedWriter().use { writer ->
                    writer.write(BuildConfig.VERSION_NAME)
                    writer.write("\n\n")
                    writer.write("API level ${Build.VERSION.SDK_INT}")
                    writer.write("\n\n")
                    Runtime.getRuntime().exec("logcat -d").inputStream.bufferedReader().use { reader
                        ->
                        while (true) {
                            val line = reader.readLine()
                            if (line == null) break
                            writer.write(line)
                            writer.write("\n")
                        }
                    }

                    uiManager.toast(Strings[R.string.toast_dump_logcat_success])
                }
            } catch (ex: Exception) {
                Log.e("Phocid", "Can't dump logcat", ex)
                uiManager.toast(Strings[R.string.toast_dump_logcat_failed].icuFormat(ex.toString()))
            }
        }
    }
}

private fun PreferencesScreenContext.exportData() {
    val date =
        SimpleDateFormat.getInstanceForSkeleton("yyyy-MM-dd", Locale.ROOT)
            .format(LocalDateTime.now())
    val backup =
        DataBackup(
            appSettings = preferences,
            userStatistics = listeningHistory,
            recommendationCache = analysisIndex,
        )
    uiManager.intentLauncher.get()?.createJsonDocument("blissid-data-$date.json") { uri ->
        if (uri == null) return@createJsonDocument
        try {
            val stream =
                context.contentResolver.openOutputStream(uri)
                    ?: throw IllegalStateException("Can't open output stream")
            stream.use { DataJson.encodeToStream(backup, it) }
            uiManager.toast(Strings[R.string.toast_data_export_success])
        } catch (ex: Exception) {
            Log.e("Phocid", "Error exporting data", ex)
            uiManager.toast(Strings[R.string.toast_data_export_failed].icuFormat(ex.toString()))
        }
    }
}

private fun PreferencesScreenContext.importData() {
    uiManager.intentLauncher.get()?.openJsonDocument { uri ->
        if (uri == null) return@openJsonDocument
        try {
            val text =
                context.contentResolver.openInputStream(uri)?.use {
                    it.readBytes().decodeToString()
                } ?: throw IllegalStateException("Can't open input stream")
            val backup = DataJson.decodeFromString<DataBackup>(text)
            if (!applyDataBackup(backup)) {
                uiManager.toast(Strings[R.string.toast_data_import_empty])
                return@openJsonDocument
            }
            uiManager.toast(Strings[R.string.toast_data_import_success])
        } catch (ex: Exception) {
            Log.e("Phocid", "Error importing data", ex)
            uiManager.toast(Strings[R.string.toast_data_import_failed].icuFormat(ex.toString()))
        }
    }
}

private fun PreferencesScreenContext.applyDataBackup(backup: DataBackup): Boolean {
    var applied = false
    backup.appSettings?.let { imported ->
        updatePreferences { imported.upgrade() }
        applied = true
    }
    backup.userStatistics?.let { imported ->
        GlobalData.listeningHistory.update { imported }
        applied = true
    }
    backup.recommendationCache?.let { imported ->
        GlobalData.analysisIndex.update { imported }
        coroutineScope.launch {
            withContext(Dispatchers.IO) { compactAnalysisIndex(context, imported) }
        }
        applied = true
    }
    return applied
}

private fun PreferencesScreenContext.exportPortableRecommendations() {
    val date =
        SimpleDateFormat.getInstanceForSkeleton("yyyy-MM-dd", Locale.ROOT)
            .format(LocalDateTime.now())
    val portable = buildPortableRecommendations(analysisIndex, libraryIndex.tracks.values)
    uiManager.intentLauncher.get()?.createJsonDocument("blissid-recommendations-$date.json") { uri
        ->
        if (uri == null) return@createJsonDocument
        try {
            val stream =
                context.contentResolver.openOutputStream(uri)
                    ?: throw IllegalStateException("Can't open output stream")
            stream.use { DataJson.encodeToStream(portable, it) }
            uiManager.toast(
                Strings[R.string.toast_portable_recommendations_exported].icuFormat(
                    portable.tracks.size,
                ),
            )
        } catch (ex: Exception) {
            Log.e("Phocid", "Error exporting portable recommendations", ex)
            uiManager.toast(Strings[R.string.toast_data_export_failed].icuFormat(ex.toString()))
        }
    }
}

private fun PreferencesScreenContext.importPortableRecommendations() {
    uiManager.intentLauncher.get()?.openJsonDocument { uri ->
        if (uri == null) return@openJsonDocument
        try {
            val text =
                context.contentResolver.openInputStream(uri)?.use {
                    it.readBytes().decodeToString()
                } ?: throw IllegalStateException("Can't open input stream")
            val portable = DataJson.decodeFromString<PortableRecommendations>(text)
            val result =
                integratePortableRecommendations(
                    portable,
                    analysisIndex,
                    libraryIndex.tracks.values,
                )
            if (result.integrated == 0) {
                uiManager.toast(Strings[R.string.toast_portable_recommendations_no_match])
                return@openJsonDocument
            }
            GlobalData.analysisIndex.update { result.analysisIndex }
            coroutineScope.launch {
                withContext(Dispatchers.IO) {
                    compactAnalysisIndex(context, result.analysisIndex)
                }
            }
            uiManager.toast(
                Strings[R.string.toast_portable_recommendations_integrated].icuFormat(
                    result.integrated,
                    result.skipped,
                ),
            )
        } catch (ex: Exception) {
            Log.e("Phocid", "Error importing portable recommendations", ex)
            uiManager.toast(Strings[R.string.toast_data_import_failed].icuFormat(ex.toString()))
        }
    }
}

private data class PreferencesScreenContext(
    val context: Context,
    val coroutineScope: CoroutineScope,
    val uiManager: UiManager,
    val playerManager: PlayerManager,
    val preferences: Preferences,
    val updatePreferences: ((Preferences) -> Preferences) -> Unit,
    val scanLibrary: (Boolean) -> Unit,
    val filteredTrackCount: Int,
    val logcatDumpPath: String?,
    val imagesPermissionState: PermissionState?,
    val partialImagesPermissionState: PermissionState?,
    val listeningHistory: ListeningHistory,
    val libraryIndex: LibraryIndex,
    val analysisIndex: AnalysisIndex,
)

private data class Page(val stringId: Int, val icon: ImageVector, val items: List<Item>)

private data class PreferenceAction(
    val title: () -> String,
    val icon: ImageVector,
    val onClick: PreferencesScreenContext.() -> Unit,
)

private sealed class Item {
    abstract val title: () -> String

    data class Header(override val title: () -> String) : Item()

    data class NonInteractive(
        override val title: () -> String,
        val subtitle: PreferencesScreenContext.() -> String?,
        val icon: ImageVector,
        val enabled: PreferencesScreenContext.() -> Boolean = { true },
    ) : Item()

    data class Actions(
        override val title: () -> String,
        val subtitle: PreferencesScreenContext.() -> String?,
        val icon: ImageVector,
        val actions: List<PreferenceAction>,
    ) : Item()

    data class Clickable<T>(
        override val title: () -> String,
        val subtitle: PreferencesScreenContext.(T) -> String?,
        val icon: ImageVector,
        val value: (Preferences) -> T,
        val onClick: PreferencesScreenContext.() -> Unit,
        val action: Triple<() -> String, ImageVector, PreferencesScreenContext.() -> Unit>? = null,
        val visibility: PreferencesScreenContext.() -> Boolean = { true },
        val enabled: PreferencesScreenContext.() -> Boolean = { true },
    ) : Item()

    data class ConditionalClickable(
        override val title: () -> String,
        val subtitle: PreferencesScreenContext.() -> String?,
        val icon: ImageVector,
        val visibility: PreferencesScreenContext.() -> Boolean,
        val onClick: PreferencesScreenContext.() -> Unit,
    ) : Item()

    data class Toggle(
        override val title: () -> String,
        val subtitle: PreferencesScreenContext.(Boolean) -> String?,
        val icon: ImageVector,
        val value: (Preferences) -> Boolean,
        val onSetValue: (preferences: Preferences, new: Boolean) -> Preferences,
        val enabled: PreferencesScreenContext.() -> Boolean = { true },
    ) : Item()

    /** A slider rendered inline in the list instead of behind a dialog. */
    data class InlineSlider(
        override val title: () -> String,
        val icon: ImageVector,
        val numberFormatter: (Float) -> String,
        val value: (Preferences) -> Float,
        val min: Float,
        val max: Float,
        val steps: Int,
        val onSetValue: (preferences: Preferences, new: Float) -> Preferences,
        val visibility: PreferencesScreenContext.() -> Boolean = { true },
        val enabled: PreferencesScreenContext.() -> Boolean = { true },
    ) : Item()

    companion object {
        fun Clickable(
            title: () -> String,
            subtitle: PreferencesScreenContext.() -> String?,
            icon: ImageVector,
            onClick: PreferencesScreenContext.() -> Unit,
        ): Clickable<Unit> {
            return Clickable(title, { subtitle() }, icon, {}, onClick)
        }

        @Suppress("FunctionName")
        fun <T> SingleChoice(
            title: () -> String,
            itemName: (T) -> String,
            icon: ImageVector,
            options: List<T>,
            value: (Preferences) -> T,
            onSetValue: (preferences: Preferences, new: T) -> Preferences,
            itemDescription: (T) -> String? = { null },
            enabled: PreferencesScreenContext.() -> Boolean = { true },
        ): Clickable<T> {
            return Clickable(
                title,
                { itemName(it) },
                icon,
                value,
                {
                    uiManager.openDialog(
                        PreferencesSingleChoiceDialog(
                            title = title(),
                            options = options.map { it to itemName(it) },
                            activeOption = value,
                            updatePreferences = onSetValue,
                            optionDescription = itemDescription,
                        ),
                    )
                },
                enabled = enabled,
            )
        }

        @Suppress("FunctionName")
        fun <T : Any> OrderAndVisibility(
            title: () -> String,
            subtitle: (Preferences) -> String,
            itemName: (T) -> String,
            icon: ImageVector,
            value: (Preferences) -> List<Pair<T, Boolean>>,
            onSetValue: (preferences: Preferences, new: List<Pair<T, Boolean>>) -> Preferences,
        ): Clickable<Preferences> {
            return Clickable(
                title,
                { subtitle(it) },
                icon,
                { it },
                {
                    uiManager.openDialog(
                        PreferencesOrderAndVisibilityDialog(
                            title = title(),
                            itemName = itemName,
                            value = value,
                            onSetValue = onSetValue,
                        ),
                    )
                },
            )
        }

        @Suppress("FunctionName")
        fun Slider(
            title: () -> String,
            numberFormatter: (Float) -> String,
            icon: ImageVector,
            value: (Preferences) -> Float,
            default: Float,
            min: Float,
            max: Float,
            steps: Int,
            onSetValue: (preferences: Preferences, new: Float) -> Preferences,
            visibility: PreferencesScreenContext.() -> Boolean = { true },
            enabled: PreferencesScreenContext.() -> Boolean = { true },
        ): Clickable<Float> {
            return Clickable(
                title,
                { numberFormatter(it) },
                icon,
                value,
                {
                    uiManager.openDialog(
                        PreferencesSteppedSliderDialog(
                            title = title(),
                            numberFormatter = numberFormatter,
                            initialValue = value,
                            defaultValue = default,
                            min = min,
                            max = max,
                            steps = steps,
                            onSetValue = onSetValue,
                        ),
                    )
                },
                visibility = visibility,
                enabled = enabled,
            )
        }

        @Suppress("FunctionName")
        fun TextInput(
            title: () -> String,
            subtitle: PreferencesScreenContext.(String) -> String?,
            icon: ImageVector,
            value: (Preferences) -> String,
            placeholder: (Preferences) -> String,
            allowEmpty: Boolean,
            updatePreferences: (Preferences, String) -> Preferences,
        ): Clickable<String> {
            return Clickable(
                title,
                subtitle,
                icon,
                value,
                {
                    uiManager.openDialog(
                        PreferencesTextInputDialog(
                            title(),
                            placeholder(preferences),
                            allowEmpty,
                            value(preferences),
                            updatePreferences,
                        ),
                    )
                },
            )
        }
    }
}
