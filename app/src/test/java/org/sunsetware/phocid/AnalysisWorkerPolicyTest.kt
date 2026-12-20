package org.sunsetware.phocid

import android.os.PowerManager
import org.assertj.core.api.Assertions.assertThat
import org.junit.Test
import org.sunsetware.phocid.data.AnalysisDeviceProfile
import org.sunsetware.phocid.data.AnalysisRuntimeState
import org.sunsetware.phocid.data.chooseAnalysisWorkers
import org.sunsetware.phocid.data.computeAnalysisMaxWorkers

class AnalysisWorkerPolicyTest {
    private fun profile(
        cores: Int,
        equivalentCores: Double,
        ramGb: Int,
        lowRam: Boolean = false,
    ) =
        AnalysisDeviceProfile(
            cpuCores = cores,
            equivalentCores = equivalentCores,
            peakFreqKHz = 2_000_000L,
            totalMemBytes = ramGb.toLong() * 1024L * 1024L * 1024L,
            isLowRamDevice = lowRam,
        )

    @Test
    fun ceiling_scalesWithCpuAndRamClass() {
        assertThat(computeAnalysisMaxWorkers(profile(4, 1.3, 2))).isEqualTo(1)
        assertThat(computeAnalysisMaxWorkers(profile(8, 3.4, 4))).isEqualTo(3)
        assertThat(computeAnalysisMaxWorkers(profile(8, 4.5, 4))).isEqualTo(3)
        assertThat(computeAnalysisMaxWorkers(profile(8, 6.6, 12))).isEqualTo(4)
    }

    @Test
    fun ceiling_isConservativeOnLowRamOrSmallCoreCounts() {
        assertThat(computeAnalysisMaxWorkers(profile(8, 6.6, 12, lowRam = true))).isEqualTo(1)
        assertThat(computeAnalysisMaxWorkers(profile(2, 2.0, 8))).isEqualTo(1)
        assertThat(computeAnalysisMaxWorkers(profile(1, 1.0, 8))).isEqualTo(1)
    }

    @Test
    fun runtimeState_reducesWorkersForPowerAndMemoryPressure() {
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(powerSaveMode = true, charging = true),
                ),
            )
            .isEqualTo(1)
        assertThat(chooseAnalysisWorkers(4, AnalysisRuntimeState(lowMemory = true))).isEqualTo(1)
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(availableMemBytes = 500L * 1024L * 1024L),
                ),
            )
            .isEqualTo(2)
    }

    @Test
    fun runtimeState_reducesWorkersForThermalAndBatteryPressure() {
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(thermalStatus = PowerManager.THERMAL_STATUS_LIGHT),
                ),
            )
            .isEqualTo(2)
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(
                        thermalStatus = PowerManager.THERMAL_STATUS_MODERATE,
                    ),
                ),
            )
            .isEqualTo(1)
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(thermalHeadroom = 0.80f),
                ),
            )
            .isEqualTo(2)
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(thermalHeadroom = 0.95f),
                ),
            )
            .isEqualTo(1)
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(charging = false, batteryPercent = 12),
                ),
            )
            .isEqualTo(1)
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(charging = true, batteryPercent = 12),
                ),
            )
            .isEqualTo(4)
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(batteryTempC = 49f),
                ),
            )
            .isEqualTo(1)
    }

    @Test
    fun hysteresis_preventsFlappingWhileAllowingCoolingRecovery() {
        // A hot reading lowers the worker count immediately.
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(thermalHeadroom = 0.92f),
                    previousWorkers = 4,
                ),
            )
            .isEqualTo(1)
        // While still close to the threshold, cooling does not bounce back up.
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(thermalHeadroom = 0.88f),
                    previousWorkers = 1,
                ),
            )
            .isEqualTo(1)
        // Once headroom clears the margin, workers are restored.
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(thermalHeadroom = 0.80f),
                    previousWorkers = 1,
                ),
            )
            .isEqualTo(2)
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(thermalHeadroom = 0.72f),
                    previousWorkers = 2,
                ),
            )
            .isEqualTo(2)
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(thermalHeadroom = 0.65f),
                    previousWorkers = 2,
                ),
            )
            .isEqualTo(3)
    }

    @Test
    fun lowerCeilings_keepThermalCapsMonotonic() {
        val hot =
            chooseAnalysisWorkers(
                2,
                AnalysisRuntimeState(thermalHeadroom = 0.95f),
            )
        val warm =
            chooseAnalysisWorkers(
                2,
                AnalysisRuntimeState(thermalHeadroom = 0.65f),
            )
        assertThat(hot).isEqualTo(1)
        assertThat(warm).isGreaterThanOrEqualTo(hot)
        assertThat(
                chooseAnalysisWorkers(
                    2,
                    AnalysisRuntimeState(batteryTempC = 49f),
                ),
            )
            .isEqualTo(1)
        assertThat(
                chooseAnalysisWorkers(
                    2,
                    AnalysisRuntimeState(batteryTempC = 43f),
                ),
            )
            .isGreaterThanOrEqualTo(1)
    }

    @Test
    fun libraryScanActive_limitsAnalysisToSingleWorker() {
        val state =
            AnalysisRuntimeState(
                thermalStatus = PowerManager.THERMAL_STATUS_NONE,
                thermalHeadroom = 0.2f,
                batteryTempC = 30f,
                availableMemBytes = 2L * 1024L * 1024L * 1024L,
                libraryScanActive = true,
            )
        assertThat(chooseAnalysisWorkers(4, state)).isEqualTo(1)
        assertThat(chooseAnalysisWorkers(4, state.copy(libraryScanActive = false)))
            .isEqualTo(4)
    }

    @Test
    fun runtimeState_keepsFullCeilingWhenDeviceIsCoolAndPluggedIn() {
        assertThat(
                chooseAnalysisWorkers(
                    4,
                    AnalysisRuntimeState(
                        thermalStatus = PowerManager.THERMAL_STATUS_NONE,
                        thermalHeadroom = 0.2f,
                        batteryTempC = 30f,
                        availableMemBytes = 2L * 1024L * 1024L * 1024L,
                    ),
                ),
            )
            .isEqualTo(4)
    }
}
