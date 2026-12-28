package org.sunsetware.phocid.ui.views.player

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.MotionPhotosAuto
import androidx.compose.material.icons.outlined.MotionPhotosOff
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.media3.common.Player
import org.sunsetware.phocid.R
import org.sunsetware.phocid.data.ArtworkColorPreference
import org.sunsetware.phocid.data.ArtworkMotionPreference
import org.sunsetware.phocid.data.ArtworkTransitionPreference
import org.sunsetware.phocid.data.PlayerState
import org.sunsetware.phocid.data.Track
import org.sunsetware.phocid.data.TrackAudioProfile
import org.sunsetware.phocid.data.TrackBeatProvider
import org.sunsetware.phocid.globals.Strings
import org.sunsetware.phocid.ui.components.Artwork
import org.sunsetware.phocid.ui.components.ArtworkImage
import org.sunsetware.phocid.ui.components.BinaryDragState
import org.sunsetware.phocid.ui.components.DragLock
import org.sunsetware.phocid.ui.components.TrackCarousel
import org.sunsetware.phocid.ui.theme.emphasizedStandard

@Immutable
sealed class PlayerScreenArtwork {
    @Composable
    abstract fun Compose(
        playerTransientStateVersion: Long,
        swipeThreshold: Dp,
        artworkColorPreference: ArtworkColorPreference,
        artworkShape: Shape,
        artworkTransition: ArtworkTransitionPreference,
        artworkMotion: ArtworkMotionPreference,
        vinylRotationRpm: Int,
        isPlaying: Boolean,
        containerColor: Color,
        contentColor: Color,
        overlayVisibility: Float,
        animationsButtonVisible: Boolean,
        animationsEnabled: Boolean,
        currentPosition: () -> Long,
        playerState: PlayerState,
        playerScreenDragState: BinaryDragState,
        dragLock: DragLock,
        onGetTrackAtIndex: (PlayerState, Int) -> Track,
        onPrevious: () -> Unit,
        onNext: () -> Unit,
        onToggleOverlay: () -> Unit,
        onToggleAnimations: () -> Unit,
    )
}

@Immutable
object PlayerScreenArtworkDefault : PlayerScreenArtwork() {
    @Composable
    override fun Compose(
        playerTransientStateVersion: Long,
        swipeThreshold: Dp,
        artworkColorPreference: ArtworkColorPreference,
        artworkShape: Shape,
        artworkTransition: ArtworkTransitionPreference,
        artworkMotion: ArtworkMotionPreference,
        vinylRotationRpm: Int,
        isPlaying: Boolean,
        containerColor: Color,
        contentColor: Color,
        overlayVisibility: Float,
        animationsButtonVisible: Boolean,
        animationsEnabled: Boolean,
        currentPosition: () -> Long,
        playerState: PlayerState,
        playerScreenDragState: BinaryDragState,
        dragLock: DragLock,
        onGetTrackAtIndex: (PlayerState, Int) -> Track,
        onPrevious: () -> Unit,
        onNext: () -> Unit,
        onToggleOverlay: () -> Unit,
        onToggleAnimations: () -> Unit,
    ) {
        val density = LocalDensity.current
        val context = LocalContext.current
        val isVinyl = artworkMotion == ArtworkMotionPreference.VINYL
        val currentTrack = onGetTrackAtIndex(playerState, playerState.currentIndex)
        var profile by remember { mutableStateOf<TrackAudioProfile?>(null) }
        LaunchedEffect(artworkMotion, currentTrack) {
            profile =
                if (artworkMotion == ArtworkMotionPreference.BEAT_PULSE) {
                    TrackBeatProvider.estimate(context, currentTrack)
                } else {
                    null
                }
        }
        val motionModifier =
            Modifier.artworkMotion(
                artworkMotion,
                isPlaying,
                playerState.speed,
                vinylRotationRpm,
                profile,
                currentPosition,
            )
        Box(modifier = Modifier.fillMaxSize()) {
            TrackCarousel(
                state = playerState,
                key = playerTransientStateVersion,
                swipeThreshold = swipeThreshold,
                countSelector = { it.actualPlayQueue.size },
                indexSelector = { it.currentIndex },
                repeatSelector = { it.repeat != Player.REPEAT_MODE_OFF },
                indexEqualitySelector = { state, index ->
                    if (state.shuffle) state.unshuffledPlayQueueMapping!!.indexOf(index) else index
                },
                tapKey = Unit,
                onTap = onToggleOverlay,
                onVerticalDrag = {
                    detectVerticalDragGestures(
                        onDragStart = { playerScreenDragState.onDragStart(dragLock) },
                        onDragCancel = { playerScreenDragState.onDragEnd(dragLock, density) },
                        onDragEnd = { playerScreenDragState.onDragEnd(dragLock, density) },
                    ) { _, dragAmount ->
                        playerScreenDragState.onDrag(dragLock, dragAmount)
                    }
                },
                onPrevious = onPrevious,
                onNext = onNext,
                transition = artworkTransition,
            ) { state, index ->
                Box(
                    modifier = Modifier.fillMaxWidth().then(motionModifier),
                    contentAlignment = Alignment.Center,
                ) {
                    ArtworkImage(
                        artwork = Artwork.Track(onGetTrackAtIndex(state, index)),
                        artworkColorPreference = artworkColorPreference,
                        shape = if (isVinyl) CircleShape else artworkShape,
                        modifier =
                            Modifier.padding(if (isVinyl) 16.dp else 0.dp)
                                .aspectRatio(1f, matchHeightConstraintsFirst = true)
                                .fillMaxSize(),
                    )
                }
            }
            if (overlayVisibility > 0f) {
                AnimatedVisibility(
                    visible = animationsButtonVisible,
                    enter = fadeIn(emphasizedStandard()),
                    exit = fadeOut(emphasizedStandard()),
                    modifier =
                        Modifier.align(Alignment.BottomEnd)
                            .padding(end = 16.dp, bottom = 16.dp)
                            .alpha(overlayVisibility),
                ) {
                    FilledTonalIconButton(
                        onClick = onToggleAnimations,
                        colors =
                            IconButtonDefaults.filledTonalIconButtonColors(
                                containerColor = containerColor,
                                contentColor = contentColor,
                            ),
                    ) {
                        AnimatedContent(animationsEnabled) { enabled ->
                            if (enabled) {
                                Icon(
                                    Icons.Outlined.MotionPhotosAuto,
                                    contentDescription =
                                        Strings[R.string.player_artwork_animations_disable],
                                )
                            } else {
                                Icon(
                                    Icons.Outlined.MotionPhotosOff,
                                    contentDescription =
                                        Strings[R.string.player_artwork_animations_enable],
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}
