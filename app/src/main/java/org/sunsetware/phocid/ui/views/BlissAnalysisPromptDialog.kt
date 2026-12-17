package org.sunsetware.phocid.ui.views

import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import org.sunsetware.phocid.Dialog
import org.sunsetware.phocid.MainViewModel
import org.sunsetware.phocid.R
import org.sunsetware.phocid.globals.GlobalData
import org.sunsetware.phocid.globals.Strings
import org.sunsetware.phocid.ui.components.DialogBase

/** Asks the user whether to index the library with bliss-rs for recommendations. */
@Stable
class BlissAnalysisPromptDialog : Dialog() {
    @Composable
    override fun Compose(viewModel: MainViewModel) {
        DialogBase(
            title = Strings[R.string.bliss_analysis_prompt_title],
            onConfirm = {
                viewModel.updatePreferences {
                    it.copy(blissAnalysisPromptShown = true, blissAnalysisEnabled = true)
                }
                viewModel.uiManager.closeDialog()
                GlobalData.analysisManager.requestAnalyze()
            },
            onDismiss = {
                // Remember the choice so the prompt does not reappear on every launch. The user can
                // still enable analysis from Settings › Recommendations.
                viewModel.updatePreferences { it.copy(blissAnalysisPromptShown = true) }
                viewModel.uiManager.closeDialog()
            },
            confirmText = Strings[R.string.bliss_analysis_prompt_confirm],
            dismissText = Strings[R.string.bliss_analysis_prompt_later],
            properties = DialogProperties(dismissOnClickOutside = false),
        ) {
            Text(
                Strings[R.string.bliss_analysis_prompt_body],
                modifier = Modifier.padding(horizontal = 24.dp),
            )
        }
    }
}
