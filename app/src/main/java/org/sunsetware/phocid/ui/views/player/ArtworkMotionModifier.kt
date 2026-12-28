package org.sunsetware.phocid.ui.views.player

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.roundToInt
import kotlinx.coroutines.isActive
import org.sunsetware.phocid.data.ArtworkMotionPreference
import org.sunsetware.phocid.data.TrackAudioProfile

/** Continuous fullscreen artwork motion, driven on the graphics layer without recomposition. */
@Composable
fun Modifier.artworkMotion(
    motion: ArtworkMotionPreference,
    isPlaying: Boolean,
    speed: Float,
    vinylRpm: Int,
    profile: TrackAudioProfile?,
    currentPositionMs: () -> Long,
): Modifier {
    val playbackFactor by animateFloatAsState(if (isPlaying) 1f else 0f)
    return when (motion) {
        ArtworkMotionPreference.NONE -> this
        ArtworkMotionPreference.VINYL -> {
            val angle = rememberVinylAngle(isPlaying, speed, vinylRpm)
            graphicsLayer { rotationZ = angle.value }
        }
        ArtworkMotionPreference.BEAT_PULSE -> {
            val position = rememberPlaybackPosition(isPlaying, speed, currentPositionMs)
            graphicsLayer {
                val audioProfile = profile
                val scale =
                    if (audioProfile == null) 1f
                    else {
                        val periodMs =
                            60_000f / audioProfile.bpm.coerceAtLeast(1f) / speed.coerceAtLeast(0.1f)
                        val phase =
                            positiveModulo(
                                position.value - audioProfile.beatOffsetMs,
                                periodMs,
                            ) / periodMs
                        val intensity = audioProfile.intensityAt(position.value.toLong())
                        1f - 0.14f * intensity * exp(-4f * phase) * playbackFactor
                    }
                scaleX = scale
                scaleY = scale
            }
        }
    }
}

/**
 * Local playback clock for the intensity envelope: advances every frame from frame timestamps
 * without IPC, and only re-anchors to the controller periodically so seeks stay in sync.
 */
@Composable
private fun rememberPlaybackPosition(
    isPlaying: Boolean,
    speed: Float,
    currentPositionMs: () -> Long,
): State<Float> {
    val position = remember { mutableFloatStateOf(0f) }
    LaunchedEffect(isPlaying, speed) {
        var current = currentPositionMs().toFloat()
        position.value = current
        if (!isPlaying) return@LaunchedEffect
        var lastFrameNanos = System.nanoTime()
        var lastReanchorMs = 0f
        while (isActive) {
            withFrameNanos { frameNanos ->
                val deltaMs = (frameNanos - lastFrameNanos) / 1_000_000f * speed
                lastFrameNanos = frameNanos
                current = (current + deltaMs).coerceAtLeast(0f)
                lastReanchorMs += deltaMs
                if (lastReanchorMs >= 500f) {
                    val reported = currentPositionMs().toFloat()
                    if (abs(reported - current) > 200f) current = reported
                    lastReanchorMs = 0f
                }
                position.value = current
            }
        }
    }
    return position
}

@Composable
private fun rememberVinylAngle(isPlaying: Boolean, speed: Float, rpm: Int): State<Float> {
    val angle = remember { mutableFloatStateOf(0f) }
    LaunchedEffect(isPlaying, speed, rpm) {
        if (!isPlaying) return@LaunchedEffect
        val periodMs =
            (60_000f / rpm.coerceIn(1, 60) / speed.coerceAtLeast(0.1f))
                .roundToInt()
                .coerceAtLeast(100)
        val animatable = Animatable(angle.value)
        while (isActive) {
            val duration =
                ((360f - animatable.value) / 360f * periodMs).roundToInt().coerceAtLeast(1)
            animatable.animateTo(360f, tween<Float>(duration, easing = LinearEasing)) {
                angle.value = value
            }
            animatable.snapTo(0f)
            angle.value = 0f
        }
    }
    return angle
}

private fun positiveModulo(value: Float, modulus: Float): Float {
    val remainder = value % modulus
    return if (remainder < 0f) remainder + modulus else remainder
}
