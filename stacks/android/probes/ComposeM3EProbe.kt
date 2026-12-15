// Faber Android Jetpack Compose M3E + Foldable Compile Probe
// Verifies Material 3 Expressive layout, FoldingFeature tabletop posture,
// and XPL-002 safe-area / IME inset modifiers.

package dev.faber.probe.android

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.window.layout.FoldingFeature

object FaberAndroidProbeTokens {
    val spaceMD: Dp = 16.dp
    val spaceSM: Dp = 8.dp
}

enum class ProbePosture {
    FLAT,
    TABLETOP_HORIZONTAL_HINGE,
    BOOK_VERTICAL_HINGE,
}

fun resolvePosture(feature: FoldingFeature?): ProbePosture {
    if (feature == null || feature.state != FoldingFeature.State.HALF_OPENED) {
        return ProbePosture.FLAT
    }
    return when (feature.orientation) {
        FoldingFeature.Orientation.HORIZONTAL -> ProbePosture.TABLETOP_HORIZONTAL_HINGE
        FoldingFeature.Orientation.VERTICAL -> ProbePosture.BOOK_VERTICAL_HINGE
        else -> ProbePosture.FLAT
    }
}

@Composable
fun FaberAndroidAdaptiveProbeScreen(
    foldingFeature: FoldingFeature?,
    modifier: Modifier = Modifier,
) {
    val posture = resolvePosture(foldingFeature)
    Surface(
        modifier = modifier
            .fillMaxSize()
            .navigationBarsPadding()
            .imePadding(),
        color = MaterialTheme.colorScheme.surface,
    ) {
        when (posture) {
            ProbePosture.TABLETOP_HORIZONTAL_HINGE -> {
                Column(
                    modifier = Modifier.padding(FaberAndroidProbeTokens.spaceMD),
                    verticalArrangement = Arrangement.spacedBy(FaberAndroidProbeTokens.spaceSM),
                ) {
                    Text(
                        text = "Top Stage Pane (Above Hinge)",
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier.semantics { contentDescription = "Top Stage Pane" },
                    )
                    Text(
                        text = "Bottom Controls Pane (Below Hinge)",
                        style = MaterialTheme.typography.bodyMedium,
                        modifier = Modifier.semantics { contentDescription = "Bottom Controls Pane" },
                    )
                }
            }
            ProbePosture.BOOK_VERTICAL_HINGE, ProbePosture.FLAT -> {
                Row(
                    modifier = Modifier.padding(FaberAndroidProbeTokens.spaceMD),
                    horizontalArrangement = Arrangement.spacedBy(FaberAndroidProbeTokens.spaceSM),
                ) {
                    Text(
                        text = "Adaptive Navigation Pane",
                        style = MaterialTheme.typography.titleMedium,
                    )
                    Text(
                        text = "Detail Workspace",
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
            }
        }
    }
}
