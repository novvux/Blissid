package org.sunsetware.phocid.ui.components

import android.graphics.RenderEffect
import android.graphics.Shader
import android.os.Build
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisallowComposableCalls
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asComposeRenderEffect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerInputScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.sunsetware.phocid.data.ArtworkTransitionPreference
import org.sunsetware.phocid.ui.theme.emphasizedExit
import org.sunsetware.phocid.utils.wrap

@Stable
/** Group state updates together to prevent flickering. */
data class CarouselStateBatch<T>(
    val state: T,
    val count: Int,
    val repeat: Boolean,
    val lastIndex: Int,
    val lastIndexEquality: Any?,
    val currentIndex: Int,
    val previousIndex: Int?,
    val nextIndex: Int?,
)

/**
 * Differences between this and Google's Pager:
 * - supports repetition
 * - supports jumping
 * - has 99% less bugs than Google's POS
 *
 * @param content Index is not guaranteed to be valid; this lambda should check for validity itself.
 */
@Composable
inline fun <reified T> TrackCarousel(
    state: T,
    key: Any?,
    swipeThreshold: Dp,
    crossinline countSelector: @DisallowComposableCalls (T) -> Int,
    crossinline indexSelector: @DisallowComposableCalls (T) -> Int,
    crossinline repeatSelector: @DisallowComposableCalls (T) -> Boolean,
    crossinline indexEqualitySelector: @DisallowComposableCalls (T, Int) -> Any?,
    tapKey: Any?,
    crossinline onTap: () -> Unit,
    crossinline onVerticalDrag: suspend PointerInputScope.() -> Unit,
    crossinline onPrevious: () -> Unit,
    crossinline onNext: () -> Unit,
    modifier: Modifier = Modifier,
    transition: ArtworkTransitionPreference = ArtworkTransitionPreference.SLIDE,
    crossinline content: @Composable (T, Int) -> Unit,
) {
    val coroutineScope = rememberCoroutineScope()
    val dispatcher = Dispatchers.Main.limitedParallelism(1)
    val updatedTransition by rememberUpdatedState(transition)

    var horizontalDragTotal by remember { mutableFloatStateOf(0f) }

    var stateBatch by remember {
        val count = countSelector(state)
        val repeat = repeatSelector(state)
        val index = indexSelector(state)
        mutableStateOf(
            CarouselStateBatch(
                state,
                count,
                repeat,
                index,
                indexEqualitySelector(state, index),
                index,
                (index - 1).wrap(count, repeat),
                (index + 1).wrap(count, repeat),
            ),
        )
    }
    var isLastAdjacent by remember { mutableStateOf(true) }
    var lastNonadjacentDirection by remember { mutableIntStateOf(-1) }
    val offset = remember { Animatable(0f) }
    val updatedSwipeThreshold by rememberUpdatedState(swipeThreshold)

    @Suppress("VARIABLE_WITH_REDUNDANT_INITIALIZER")
    LaunchedEffect(state, key) {
        withContext(dispatcher) {
            var (
                _,
                count,
                repeat,
                lastIndex,
                lastIndexEquality,
                currentIndex,
                previousIndex,
                nextIndex) =
                stateBatch
            val index = indexSelector(state)
            count = countSelector(state)
            repeat = repeatSelector(state)
            val currentIndexEquality = indexEqualitySelector(state, index)
            if (lastIndexEquality == currentIndexEquality) {
                isLastAdjacent = true
            } else if (previousIndex == nextIndex && index == previousIndex) {
                isLastAdjacent = true
                offset.snapTo(offset.value.let { if (it < 0) it + 1 else it - 1 })
            } else {
                when (index) {
                    nextIndex -> {
                        isLastAdjacent = true
                        offset.snapTo(offset.value + 1)
                    }
                    previousIndex -> {
                        isLastAdjacent = true
                        offset.snapTo(offset.value - 1)
                    }
                    currentIndex -> {
                        isLastAdjacent = true
                    }
                    else -> {
                        isLastAdjacent = false
                        lastNonadjacentDirection = if (index >= currentIndex) -1 else 1
                        offset.snapTo(offset.value - lastNonadjacentDirection)
                    }
                }
            }
            lastIndexEquality = currentIndexEquality
            lastIndex = currentIndex
            currentIndex = index
            previousIndex = (index - 1).wrap(count, repeat)
            nextIndex = (index + 1).wrap(count, repeat)

            stateBatch =
                CarouselStateBatch(
                    state,
                    count,
                    repeat,
                    lastIndex,
                    lastIndexEquality,
                    currentIndex,
                    previousIndex,
                    nextIndex,
                )

            // TODO: make animation smooth
            if (updatedTransition == ArtworkTransitionPreference.NONE) {
                offset.snapTo(0f)
            } else {
                offset.animateTo(0f, emphasizedExit())
            }
        }
    }

    var dragJob by remember { mutableStateOf<Job?>(null) }

    Box(
        modifier =
            modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(0.dp))
                .pointerInput(tapKey) { detectTapGestures { onTap() } }
                .pointerInput(Unit) { onVerticalDrag() }
                .pointerInput(Unit) {
                    detectHorizontalDragGestures(
                        onDragStart = {
                            horizontalDragTotal = 0f
                            isLastAdjacent = true
                        },
                        onDragCancel = {
                            dragJob?.cancel()
                            coroutineScope.launch { offset.animateTo(0f) }
                            horizontalDragTotal = 0f
                            isLastAdjacent = true
                        },
                        onDragEnd = {
                            dragJob?.cancel()
                            coroutineScope.launch(dispatcher) {
                                val positionalThreshold =
                                    updatedSwipeThreshold.roundToPx().coerceAtMost(size.width / 2)
                                try {
                                    val settle: (Float) -> Unit = { target ->
                                        coroutineScope.launch {
                                            if (
                                                updatedTransition ==
                                                    ArtworkTransitionPreference.NONE
                                            )
                                                offset.snapTo(target)
                                            else offset.animateTo(target)
                                        }
                                    }
                                    if (horizontalDragTotal >= positionalThreshold) {
                                        settle(1f)
                                        onPrevious()
                                    } else if (horizontalDragTotal <= -positionalThreshold) {
                                        settle(-1f)
                                        onNext()
                                    } else {
                                        settle(0f)
                                    }
                                } finally {
                                    horizontalDragTotal = 0f
                                    isLastAdjacent = true
                                }
                            }
                        },
                    ) { change, dragAmount ->
                        horizontalDragTotal += dragAmount
                        isLastAdjacent = true
                        dragJob?.cancel()
                        dragJob = coroutineScope.launch {
                            offset.snapTo(horizontalDragTotal / size.width)
                        }
                    }
                },
    ) {
        if (stateBatch.count > 0) {
            key(stateBatch.currentIndex) {
                Box(
                    modifier = Modifier.trackCarouselSlot(0f, { offset.value }, transition),
                ) {
                    content(stateBatch.state, stateBatch.currentIndex)
                }
            }
            if (isLastAdjacent) {
                if (stateBatch.previousIndex != null) {
                    key(stateBatch.previousIndex!!) {
                        Box(
                            modifier =
                                Modifier.trackCarouselSlot(-1f, { offset.value }, transition),
                        ) {
                            content(stateBatch.state, stateBatch.previousIndex!!)
                        }
                    }
                }
                if (stateBatch.nextIndex != null) {
                    key(stateBatch.nextIndex!!) {
                        Box(
                            modifier = Modifier.trackCarouselSlot(1f, { offset.value }, transition),
                        ) {
                            content(stateBatch.state, stateBatch.nextIndex!!)
                        }
                    }
                }
            } else {
                key(stateBatch.lastIndex) {
                    Box(
                        modifier =
                            Modifier.trackCarouselSlot(
                                lastNonadjacentDirection.toFloat(),
                                { offset.value },
                                transition,
                            ),
                    ) {
                        content(stateBatch.state, stateBatch.lastIndex)
                    }
                }
            }
        }
    }
}

@PublishedApi
internal fun Modifier.trackCarouselSlot(
    slot: Float,
    offset: () -> Float,
    transition: ArtworkTransitionPreference,
): Modifier = graphicsLayer {
    val position = slot + offset()
    val progress = (1f - abs(position)).coerceIn(0f, 1f)
    when (transition) {
        ArtworkTransitionPreference.SLIDE,
        ArtworkTransitionPreference.SLIDE_FADE -> {
            translationX = position * size.width
            if (transition == ArtworkTransitionPreference.SLIDE_FADE) alpha = progress
        }
        ArtworkTransitionPreference.FADE -> alpha = progress
        ArtworkTransitionPreference.ZOOM_FADE -> {
            alpha = progress
            val scale = 0.88f + 0.12f * progress
            scaleX = scale
            scaleY = scale
        }
        ArtworkTransitionPreference.BLUR_FADE -> {
            alpha = progress
            val scale = 0.92f + 0.08f * progress
            scaleX = scale
            scaleY = scale
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val radius = (1f - progress) * 24f * density
                renderEffect =
                    if (radius > 0.5f)
                        RenderEffect.createBlurEffect(radius, radius, Shader.TileMode.CLAMP)
                            .asComposeRenderEffect()
                    else null
            }
        }
        ArtworkTransitionPreference.NONE -> translationX = position * size.width
    }
}
