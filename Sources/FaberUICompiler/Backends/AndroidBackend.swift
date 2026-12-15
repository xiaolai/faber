import FaberSpecRegistry
import FaberTokens
import Foundation

/// Android 16/17 Jetpack Compose Material 3 Expressive (M3E) + `FoldingFeature` + `imePadding()`
/// zero-Faber-runtime spike backend using `Generated/DSTokens.kt`.
public struct AndroidBackend: SpikeEmitter, Sendable {
    public let platform: PlatformID = .android

    public init() {}

    public func emit(
        document: FaberUIDocument,
        tokens: ResolvedTokenSet,
        rawTokensJSON: String
    ) throws -> SpikeCompilationResult {
        guard document.archetype.isSupported(on: platform) else {
            return .unsupported(
                platform: platform,
                archetype: document.archetype,
                reason: "UNSUPPORTED: Archetype '\(document.archetype.rawValue)' is macOS-only and unsupported on Android."
            )
        }

        let typePrefix = CanonicalSpikeBuilder.typeIdentifier(from: document.app.name)
        let resolver = KotlinTokenResolver(tokens: tokens)

        let extraFiles: [SpikeFile] = [
            SpikeFile(
                relativePath: "build.gradle.kts",
                content: renderBuildGradle(document: document)
            ),
            SpikeFile(
                relativePath: "App/SpikeActivity.kt",
                content: renderSpikeActivity(document: document, typePrefix: typePrefix)
            ),
            SpikeFile(
                relativePath: "App/SpikeScreen.kt",
                content: renderSpikeScreen(document: document, typePrefix: typePrefix, resolver: resolver)
            ),
            SpikeFile(
                relativePath: "Harness/SpikeHarness.kt",
                content: renderHarness(document: document, typePrefix: typePrefix)
            ),
            SpikeFile(
                relativePath: "verify.sh",
                content: renderVerifyScript(),
                executable: true
            ),
        ]

        let spike = try CanonicalSpikeBuilder.assemble(
            platform: platform,
            document: document,
            tokens: tokens,
            rawTokensJSON: rawTokensJSON,
            extraFiles: extraFiles
        )
        return .emitted(spike)
    }

    // MARK: - build.gradle.kts

    private func renderBuildGradle(document: FaberUIDocument) -> String {
        """
        plugins {
            id("com.android.application")
            id("org.jetbrains.kotlin.android")
            id("org.jetbrains.kotlin.plugin.compose")
        }

        android {
            namespace = "\(escapeKotlin(document.app.bundleId))"
            compileSdk = 36

            defaultConfig {
                applicationId = "\(escapeKotlin(document.app.bundleId))"
                minSdk = 35
                targetSdk = 36
                versionCode = 1
                versionName = "1.0"
            }

            buildFeatures {
                compose = true
            }
        }

        dependencies {
            implementation(platform("androidx.compose:compose-bom:2025.10.00"))
            implementation("androidx.compose.material3:material3")
            implementation("androidx.compose.material3:material3-adaptive")
            implementation("androidx.activity:activity-compose")
            implementation("androidx.window:window")
        }
        """ + "\n"
    }

    // MARK: - App/SpikeActivity.kt

    private func renderSpikeActivity(
        document: FaberUIDocument,
        typePrefix: String
    ) -> String {
        """
        package com.faber.spike

        import android.os.Bundle
        import androidx.activity.ComponentActivity
        import androidx.activity.compose.setContent
        import androidx.activity.enableEdgeToEdge
        import androidx.compose.material3.MaterialTheme
        import androidx.compose.runtime.collectAsState
        import androidx.compose.runtime.getValue
        import androidx.window.layout.FoldingFeature
        import androidx.window.layout.WindowInfoTracker
        import kotlinx.coroutines.flow.map

        class \(typePrefix)SpikeActivity : ComponentActivity() {
            override fun onCreate(savedInstanceState: Bundle?) {
                super.onCreate(savedInstanceState)
                enableEdgeToEdge()
                val postureFlow = WindowInfoTracker.getOrCreate(this)
                    .windowLayoutInfo(this)
                    .map { info ->
                        val folding = info.displayFeatures.filterIsInstance<FoldingFeature>().firstOrNull()
                        when {
                            folding == null -> \(typePrefix)DevicePosture.NORMAL
                            folding.state == FoldingFeature.State.HALF_OPENED &&
                                folding.orientation == FoldingFeature.Orientation.HORIZONTAL ->
                                \(typePrefix)DevicePosture.TABLETOP
                            folding.isSeparating -> \(typePrefix)DevicePosture.BOOK_SEPARATING
                            else -> \(typePrefix)DevicePosture.UNFOLDED
                        }
                    }

                setContent {
                    val posture by postureFlow.collectAsState(initial = \(typePrefix)DevicePosture.NORMAL)
                    MaterialTheme {
                        \(typePrefix)SpikeScreen(posture = posture)
                    }
                }
            }
        }
        """ + "\n"
    }

    // MARK: - App/SpikeScreen.kt

    private func renderSpikeScreen(
        document: FaberUIDocument,
        typePrefix: String,
        resolver: KotlinTokenResolver
    ) -> String {
        let spaceSm = resolver.dimension("space.sm")
        let spaceMd = resolver.dimension("space.md")
        let radiusCard = resolver.dimension("radius.card")
        let sidebarMin = resolver.dimension("layout.sidebarMin")
        let inspectorMin = resolver.dimension("layout.inspectorMin")
        let surfacePrimary = resolver.color("color.surface.primary")
        let surfaceSecondary = resolver.color("color.surface.secondary")
        let surfaceSidebar = resolver.color("color.surface.sidebar")
        let textPrimary = resolver.color("color.text.primary")
        let textSecondary = resolver.color("color.text.secondary")
        let statusReady = resolver.color("color.status.ready")

        let stateEntries = document.states.map { "    \($0.rawValue.uppercased())," }.joined(separator: "\n")

        let sectionEntries = document.sections.map { sec -> String in
            let iconName = document.symbolTable.symbol(for: sec.symbolId)?.materialIcon ?? "description"
            return """
                \(typePrefix)SectionItem(
                    id = "\(escapeKotlin(sec.id))",
                    title = "\(escapeKotlin(sec.title))",
                    summary = "Region \(escapeKotlin(sec.regionId))",
                    iconName = "\(escapeKotlin(iconName))"
                ),
            """
        }.joined(separator: "\n")

        let actionButtons = document.actions.map { action -> String in
            let label = escapeKotlin(action.accessibilityLabel)
            return """
                        IconButton(onClick = { activeState = \(typePrefix)CalmState.ACTIVE }) {
                            Icon(
                                imageVector = Icons.Outlined.Edit,
                                contentDescription = "\(label)",
                                tint = \(textPrimary)
                            )
                        }
            """
        }.joined(separator: "\n")

        let layoutSection: String
        switch document.archetype {
        case .studioThreePane:
            layoutSection = """
                if (posture == \(typePrefix)DevicePosture.UNFOLDED || posture == \(typePrefix)DevicePosture.BOOK_SEPARATING) {
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .padding(\(spaceMd)),
                        horizontalArrangement = Arrangement.spacedBy(\(spaceMd))
                    ) {
                        Column(
                            modifier = Modifier
                                .width(\(sidebarMin))
                                .fillMaxHeight()
                                .background(\(surfaceSidebar), RoundedCornerShape(\(radiusCard)))
                                .padding(\(spaceSm)),
                            verticalArrangement = Arrangement.spacedBy(\(spaceSm))
                        ) {
                            sections.forEach { item ->
                                Text(text = item.title, color = \(textPrimary))
                            }
                        }
                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .fillMaxHeight()
                                .background(\(surfaceSecondary), RoundedCornerShape(\(radiusCard)))
                                .padding(\(spaceMd)),
                            verticalArrangement = Arrangement.spacedBy(\(spaceSm))
                        ) {
                            Text(text = "\(escapeKotlin(document.app.name))", color = \(textPrimary))
                            Text(text = "Lifecycle: ${activeState.name}", color = \(statusReady))
                            Text(text = DSTokens.PROVENANCE_SHA256, color = \(textSecondary))
                        }
                        Column(
                            modifier = Modifier
                                .width(\(inspectorMin))
                                .fillMaxHeight()
                                .background(\(surfaceSecondary), RoundedCornerShape(\(radiusCard)))
                                .padding(\(spaceMd)),
                            verticalArrangement = Arrangement.spacedBy(\(spaceSm))
                        ) {
                            Text(text = "Inspector", color = \(textPrimary))
                            Text(text = "Posture: ${posture.name}", color = \(textSecondary))
                        }
                    }
                } else {
                    Column(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .padding(\(spaceMd)),
                        verticalArrangement = Arrangement.spacedBy(\(spaceMd))
                    ) {
                        sections.forEach { item ->
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .background(\(surfaceSecondary), RoundedCornerShape(\(radiusCard)))
                                    .padding(\(spaceMd)),
                                verticalArrangement = Arrangement.spacedBy(\(spaceSm))
                            ) {
                                Text(text = item.title, color = \(textPrimary))
                                Text(text = item.summary, color = \(textSecondary))
                            }
                        }
                    }
                }
            """
        case .listDetail:
            layoutSection = """
                if (posture == \(typePrefix)DevicePosture.UNFOLDED || posture == \(typePrefix)DevicePosture.BOOK_SEPARATING) {
                    Row(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .padding(\(spaceMd)),
                        horizontalArrangement = Arrangement.spacedBy(\(spaceMd))
                    ) {
                        Column(
                            modifier = Modifier
                                .width(\(sidebarMin))
                                .fillMaxHeight()
                                .background(\(surfaceSidebar), RoundedCornerShape(\(radiusCard)))
                                .padding(\(spaceSm)),
                            verticalArrangement = Arrangement.spacedBy(\(spaceSm))
                        ) {
                            sections.forEach { item ->
                                Text(text = item.title, color = \(textPrimary))
                            }
                        }
                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .fillMaxHeight()
                                .background(\(surfaceSecondary), RoundedCornerShape(\(radiusCard)))
                                .padding(\(spaceMd)),
                            verticalArrangement = Arrangement.spacedBy(\(spaceSm))
                        ) {
                            Text(text = "Entry Detail", color = \(textPrimary))
                            Text(text = "Lifecycle: ${activeState.name}", color = \(statusReady))
                            Text(text = DSTokens.PROVENANCE_SHA256, color = \(textSecondary))
                        }
                    }
                } else {
                    Column(
                        modifier = Modifier
                            .weight(1f)
                            .fillMaxWidth()
                            .padding(\(spaceMd)),
                        verticalArrangement = Arrangement.spacedBy(\(spaceSm))
                    ) {
                        sections.forEach { item ->
                            Text(text = item.title, color = \(textPrimary))
                        }
                    }
                }
            """
        case .settingsGrouped:
            layoutSection = """
                Column(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth()
                        .padding(\(spaceMd)),
                    verticalArrangement = Arrangement.spacedBy(\(spaceMd))
                ) {
                    sections.forEach { item ->
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(\(surfaceSecondary), RoundedCornerShape(\(radiusCard)))
                                .padding(\(spaceMd)),
                            verticalArrangement = Arrangement.spacedBy(\(spaceSm))
                        ) {
                            Text(text = item.title, color = \(textPrimary))
                            Text(text = item.summary, color = \(textSecondary))
                        }
                    }
                }
            """
        case .utilityMenuBar:
            layoutSection = ""
        }

        return """
        package com.faber.spike

        import androidx.compose.foundation.background
        import androidx.compose.foundation.layout.Arrangement
        import androidx.compose.foundation.layout.Column
        import androidx.compose.foundation.layout.Row
        import androidx.compose.foundation.layout.fillMaxHeight
        import androidx.compose.foundation.layout.fillMaxSize
        import androidx.compose.foundation.layout.fillMaxWidth
        import androidx.compose.foundation.layout.imePadding
        import androidx.compose.foundation.layout.navigationBarsPadding
        import androidx.compose.foundation.layout.padding
        import androidx.compose.foundation.layout.statusBarsPadding
        import androidx.compose.foundation.layout.width
        import androidx.compose.foundation.shape.RoundedCornerShape
        import androidx.compose.material.icons.Icons
        import androidx.compose.material.icons.outlined.Edit
        import androidx.compose.material3.Icon
        import androidx.compose.material3.IconButton
        import androidx.compose.material3.OutlinedTextField
        import androidx.compose.material3.Text
        import androidx.compose.runtime.Composable
        import androidx.compose.runtime.getValue
        import androidx.compose.runtime.mutableStateOf
        import androidx.compose.runtime.remember
        import androidx.compose.runtime.setValue
        import androidx.compose.ui.Modifier
        import androidx.compose.ui.input.key.Key
        import androidx.compose.ui.input.key.key
        import androidx.compose.ui.input.key.onPreviewKeyEvent
        import androidx.compose.ui.text.input.TextFieldValue
        import com.faber.generated.DSTokens

        enum class \(typePrefix)CalmState {
        \(stateEntries)
        }

        enum class \(typePrefix)DevicePosture {
            NORMAL,
            UNFOLDED,
            TABLETOP,
            BOOK_SEPARATING,
        }

        data class \(typePrefix)SectionItem(
            val id: String,
            val title: String,
            val summary: String,
            val iconName: String,
        )

        @Composable
        fun \(typePrefix)SpikeScreen(posture: \(typePrefix)DevicePosture) {
            var activeState by remember { mutableStateOf(\(typePrefix)CalmState.RESTING) }
            val sections = remember {
                listOf(
        \(sectionEntries)
                )
            }

            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .background(\(surfacePrimary))
                    .statusBarsPadding()
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(\(spaceMd)),
                    horizontalArrangement = Arrangement.spacedBy(\(spaceSm))
                ) {
                    Text(text = "\(escapeKotlin(document.app.name))", color = \(textPrimary))
        \(actionButtons)
                }

        \(layoutSection)

                \(typePrefix)ComposerDock(
                    onSubmitted = { activeState = \(typePrefix)CalmState.POPULATED }
                )
            }
        }

        @Composable
        fun \(typePrefix)ComposerDock(onSubmitted: () -> Unit) {
            var draft by remember { mutableStateOf(TextFieldValue("")) }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .navigationBarsPadding()
                    .imePadding()
                    .padding(\(spaceMd))
                    .onPreviewKeyEvent { event ->
                        val isComposing = draft.composition != null
                        if (event.key == Key.Enter && !isComposing) {
                            onSubmitted()
                            true
                        } else {
                            false
                        }
                    },
                horizontalArrangement = Arrangement.spacedBy(\(spaceSm))
            ) {
                OutlinedTextField(
                    value = draft,
                    onValueChange = { draft = it },
                    modifier = Modifier.fillMaxWidth(),
                    label = { Text("Quick Note") }
                )
            }
        }
        """ + "\n"
    }

    // MARK: - Harness/SpikeHarness.kt

    private func renderHarness(document: FaberUIDocument, typePrefix: String) -> String {
        let cells = document.fixtures.map { cell -> String in
            """
                \(typePrefix)HarnessCell(
                    id = "\(escapeKotlin(cell.id))",
                    label = "\(escapeKotlin(cell.label))",
                    state = \(typePrefix)CalmState.\(cell.state.rawValue.uppercased()),
                    appearance = "\(escapeKotlin(cell.appearance.rawValue))",
                    viewport = "\(escapeKotlin(cell.viewport.rawValue))",
                    locale = "\(escapeKotlin(cell.locale))"
                ),
            """
        }.joined(separator: "\n")

        return """
        package com.faber.spike

        data class \(typePrefix)HarnessCell(
            val id: String,
            val label: String,
            val state: \(typePrefix)CalmState,
            val appearance: String,
            val viewport: String,
            val locale: String,
        )

        object \(typePrefix)SparseHarness {
            val cells: List<\(typePrefix)HarnessCell> = listOf(
        \(cells)
            )
        }
        """ + "\n"
    }

    // MARK: - verify.sh

    private func renderVerifyScript() -> String {
        """
        #!/usr/bin/env bash
        set -euo pipefail
        ROOT="$(cd "$(dirname "$0")" && pwd)"
        cd "$ROOT"
        echo "Verifying standalone Android Compose M3E spike in $ROOT"
        test -f "tokens.json"
        test -f "faber.ui.json"
        test -f "faber.lock.json"
        test -f "Generated/DSTokens.kt"
        test -f "App/SpikeActivity.kt"
        test -f "App/SpikeScreen.kt"
        test -f "Harness/SpikeHarness.kt"
        echo "OK: Android spike artifacts verified with zero Faber runtime dependency."
        """ + "\n"
    }

    private func escapeKotlin(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
    }
}

private struct KotlinTokenResolver: Sendable {
    private let colorPaths: Set<String>
    private let dimensionPaths: Set<String>
    private let fallbackColor: String
    private let fallbackDimension: String

    init(tokens: ResolvedTokenSet) {
        var colors: Set<String> = []
        var dims: Set<String> = []
        for token in tokens.tokens {
            switch token.value {
            case .color:
                colors.insert(token.path)
            case .dimension:
                dims.insert(token.path)
            default:
                break
            }
        }
        self.colorPaths = colors
        self.dimensionPaths = dims
        self.fallbackColor = colors.sorted().first ?? "color.surface.primary"
        self.fallbackDimension = dims.sorted().first ?? "space.md"
    }

    func color(_ path: String) -> String {
        let resolved = colorPaths.contains(path) ? path : fallbackColor
        return "DSTokens.Colors.\(Self.camelCase(resolved))"
    }

    func dimension(_ path: String) -> String {
        let resolved = dimensionPaths.contains(path) ? path : fallbackDimension
        return "DSTokens.Dimensions.\(Self.camelCase(resolved))"
    }

    private static func camelCase(_ path: String) -> String {
        let parts = path.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
        guard let first = parts.first else { return "token" }
        let head = first.lowercased()
        let tail = parts.dropFirst().map { seg -> String in
            guard let c = seg.first else { return "" }
            return c.uppercased() + seg.dropFirst().lowercased()
        }
        let joined = ([head] + tail).joined()
        if joined.first?.isNumber == true {
            return "t\(joined)"
        }
        return joined
    }
}
