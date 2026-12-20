package org.sunsetware.phocid.data

import android.app.ActivityManager
import android.content.Context
import android.os.PowerManager
import java.io.File
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Hardware capability profile used to choose a conservative upper bound for decode/analysis
 * concurrency. It intentionally relies only on standard CPU sysfs topology/capacity, RAM size and
 * low-RAM classification instead of device names, so the same policy scales from entry-level
 * devices to flagships.
 */
internal data class AnalysisDeviceProfile(
    val cpuCores: Int,
    val equivalentCores: Double,
    val peakFreqKHz: Long,
    val totalMemBytes: Long,
    val isLowRamDevice: Boolean,
)

/** Current power/thermal/memory state. Missing sensors are represented as `null`. */
internal data class AnalysisRuntimeState(
    val powerSaveMode: Boolean = false,
    val batteryPercent: Int? = null,
    val charging: Boolean = true,
    val thermalStatus: Int = PowerManager.THERMAL_STATUS_NONE,
    val thermalHeadroom: Float? = null,
    val batteryTempC: Float? = null,
    val availableMemBytes: Long = Long.MAX_VALUE,
    val lowMemory: Boolean = false,
    /** True while the library metadata scan is running concurrently. */
    val libraryScanActive: Boolean = false,
)

internal fun detectAnalysisDeviceProfile(context: Context): AnalysisDeviceProfile {
    val activityManager = context.getSystemService(ActivityManager::class.java)
    val cores = Runtime.getRuntime().availableProcessors().coerceAtLeast(1)
    val cpuDirs =
        try {
            File("/sys/devices/system/cpu")
                .listFiles()
                ?.filter { it.isDirectory && CPU_DIRECTORY_REGEX.matches(it.name) }
                .orEmpty()
        } catch (_: Exception) {
            emptyList()
        }
    val capacities = cpuDirs.mapNotNull { dir -> readPositiveLong(File(dir, "cpu_capacity")) }
    val maxFreqs = cpuDirs.mapNotNull { dir ->
        readPositiveLong(File(dir, "cpufreq/cpuinfo_max_freq"))
    }
    val peakFreqKHz = maxFreqs.maxOrNull() ?: 0L
    val affinityScale =
        if (capacities.isNotEmpty() && capacities.size > cores) {
            cores.toDouble() / capacities.size.toDouble()
        } else {
            1.0
        }
    val equivalentCores =
        when {
            capacities.isNotEmpty() -> capacities.sumOf { it.toDouble() } / 1024.0 * affinityScale
            maxFreqs.isNotEmpty() -> {
                val frequencyFactor = (peakFreqKHz.toDouble() / 3_000_000.0).coerceIn(0.5, 1.4)
                cores * frequencyFactor * 0.55
            }
            else -> cores * 0.65
        }
    val memoryInfo =
        ActivityManager.MemoryInfo().also { info ->
            try {
                activityManager?.getMemoryInfo(info)
            } catch (_: Exception) {}
        }
    val totalMemBytes = memoryInfo.totalMem.takeIf { it > 0L } ?: readTotalMemoryBytes()
    return AnalysisDeviceProfile(
        cpuCores = cores,
        equivalentCores = equivalentCores,
        peakFreqKHz = peakFreqKHz,
        totalMemBytes = totalMemBytes,
        isLowRamDevice = activityManager?.isLowRamDevice == true,
    )
}

private val CPU_DIRECTORY_REGEX = Regex("cpu[0-9]+")

private fun readPositiveLong(file: File): Long? {
    return try {
        if (!file.isFile) return null
        file.readText().trim().toLongOrNull()?.takeIf { it > 0L }
    } catch (_: Exception) {
        null
    }
}

private fun readTotalMemoryBytes(): Long {
    return try {
        val line =
            File("/proc/meminfo").useLines { lines ->
                lines.firstOrNull { it.startsWith("MemTotal:") }
            } ?: return 0L
        val kb = line.substringAfter("MemTotal:").trim().substringBefore(' ').toLongOrNull()
        (kb ?: 0L) * 1024L
    } catch (_: Exception) {
        0L
    }
}

internal fun computeAnalysisMaxWorkers(profile: AnalysisDeviceProfile): Int {
    if (profile.cpuCores <= 1) return 1
    // Low-RAM devices are better served by a single worker than by memory pressure and LMK churn.
    if (profile.isLowRamDevice) return 1
    val equivalentCores = profile.equivalentCores.takeIf { it > 0.0 } ?: profile.cpuCores.toDouble()
    val cpuCap =
        when {
            equivalentCores < 2.0 -> 1
            equivalentCores < 3.2 -> 2
            equivalentCores < 5.0 -> 3
            else -> 4
        }
    val ramGb = profile.totalMemBytes / (1024L * 1024L * 1024L)
    val ramCap =
        when {
            profile.totalMemBytes <= 0L -> cpuCap
            ramGb <= 1L -> 1
            ramGb <= 2L -> 2
            ramGb <= 4L -> 3
            else -> 4
        }
    // Leave at least one CPU slot for the UI and audio/system services.
    val coreCap = (profile.cpuCores - 1).coerceAtLeast(1)
    return minOf(cpuCap, ramCap, coreCap).coerceIn(1, 4)
}

private fun scaledCap(maxWorkers: Int, fraction: Double): Int =
    (maxWorkers * fraction).roundToInt().coerceIn(1, maxWorkers)

private fun headroomCap(maxWorkers: Int, headroom: Float): Int =
    when {
        headroom >= 0.90f -> 1
        headroom >= 0.75f -> scaledCap(maxWorkers, 0.5)
        headroom >= 0.60f -> scaledCap(maxWorkers, 0.75)
        else -> maxWorkers
    }

private fun batteryTempCap(maxWorkers: Int, temperatureC: Float): Int =
    when {
        temperatureC >= 48f -> 1
        temperatureC >= 45f -> scaledCap(maxWorkers, 0.5)
        temperatureC >= 42f -> scaledCap(maxWorkers, 0.75)
        else -> maxWorkers
    }

/**
 * Chooses the active worker count from the static capability ceiling plus the live power, thermal
 * and memory state. Reducing below the ceiling only ever lowers concurrency; at least one worker is
 * kept while [AnalysisManager.canAnalyzeNow] permits analysis at all.
 *
 * When [previousWorkers] is supplied, restoring workers after thermal headroom improves requires a
 * 0.07 headroom margin. Lowering workers stays immediate, but the deadband avoids oscillating
 * between adjacent counts while the device hovers at a thermal threshold.
 */
internal fun chooseAnalysisWorkers(
    maxWorkers: Int,
    state: AnalysisRuntimeState,
    previousWorkers: Int? = null,
): Int {
    var workers = maxWorkers.coerceAtLeast(1)

    if (state.powerSaveMode) workers = min(workers, 1)
    if (state.lowMemory) {
        workers = min(workers, 1)
    } else {
        val availableMb = state.availableMemBytes.coerceAtLeast(0L) / (1024L * 1024L)
        when {
            availableMb < 384L -> workers = min(workers, 1)
            availableMb < 768L -> workers = min(workers, 2)
        }
    }

    if (!state.charging) {
        val battery = state.batteryPercent
        if (battery != null) {
            when {
                battery <= 15 -> workers = min(workers, 1)
                battery <= 30 -> workers = min(workers, 2)
            }
        }
    }

    when {
        state.thermalStatus >= PowerManager.THERMAL_STATUS_MODERATE -> workers = min(workers, 1)
        state.thermalStatus == PowerManager.THERMAL_STATUS_LIGHT ->
            workers = min(workers, (maxWorkers + 1) / 2)
    }

    val headroom = state.thermalHeadroom?.takeIf { it.isFinite() && it >= 0f }
    if (headroom != null) {
        val normalCap = headroomCap(maxWorkers, headroom)
        val effectiveHeadroom =
            if (previousWorkers != null && normalCap > previousWorkers) {
                headroom + THERMAL_HEADROOM_HYSTERESIS
            } else {
                headroom
            }
        workers = min(workers, headroomCap(maxWorkers, effectiveHeadroom))
    }

    val batteryTemp = state.batteryTempC?.takeIf { it.isFinite() }
    if (batteryTemp != null) {
        workers = min(workers, batteryTempCap(maxWorkers, batteryTemp))
    }

    // While the metadata scan is running, analysis is a guest: keep a single worker so decoding
    // (which itself fans out into feature threads) does not starve the scan or the UI.
    if (state.libraryScanActive) workers = min(workers, 1)

    return workers.coerceIn(1, maxWorkers)
}

private const val THERMAL_HEADROOM_HYSTERESIS = 0.07f
