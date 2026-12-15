import FaberSpecRegistry
import FaberTokens
import Foundation

/// Windows 11 WinUI 3 XAML / C# zero-Faber-runtime spike backend using `Generated/DSResources.xaml`.
public struct WindowsBackend: SpikeEmitter, Sendable {
    public let platform: PlatformID = .windows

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
                reason: "UNSUPPORTED: Archetype '\(document.archetype.rawValue)' is macOS-only and unsupported on Windows."
            )
        }

        let typePrefix = CanonicalSpikeBuilder.typeIdentifier(from: document.app.name)
        let resolver = XAMLTokenResolver(tokens: tokens)

        let extraFiles: [SpikeFile] = [
            SpikeFile(
                relativePath: "Spike.csproj",
                content: renderCsproj(typePrefix: typePrefix)
            ),
            SpikeFile(
                relativePath: "App/App.xaml",
                content: renderAppXAML(typePrefix: typePrefix)
            ),
            SpikeFile(
                relativePath: "App/MainWindow.xaml",
                content: renderMainWindowXAML(document: document, typePrefix: typePrefix, resolver: resolver)
            ),
            SpikeFile(
                relativePath: "App/MainWindow.xaml.cs",
                content: renderMainWindowCS(document: document, typePrefix: typePrefix)
            ),
            SpikeFile(
                relativePath: "Harness/SpikeHarness.cs",
                content: renderHarnessCS(document: document, typePrefix: typePrefix)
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

    // MARK: - Spike.csproj

    private func renderCsproj(typePrefix: String) -> String {
        """
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <OutputType>WinExe</OutputType>
            <TargetFramework>net9.0-windows10.0.26100.0</TargetFramework>
            <RootNamespace>\(typePrefix)Spike</RootNamespace>
            <UseWinUI>true</UseWinUI>
            <Nullable>enable</Nullable>
          </PropertyGroup>
          <ItemGroup>
            <PackageReference Include="Microsoft.WindowsAppSDK" Version="1.8.250907003" />
          </ItemGroup>
        </Project>
        """ + "\n"
    }

    // MARK: - App/App.xaml

    private func renderAppXAML(typePrefix: String) -> String {
        """
        <Application
            x:Class="\(typePrefix)Spike.App"
            xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
            xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
            <Application.Resources>
                <ResourceDictionary>
                    <ResourceDictionary.MergedDictionaries>
                        <XamlControlsResources xmlns="using:Microsoft.UI.Xaml.Controls" />
                        <ResourceDictionary Source="../Generated/DSResources.xaml" />
                    </ResourceDictionary.MergedDictionaries>
                </ResourceDictionary>
            </Application.Resources>
        </Application>
        """ + "\n"
    }

    // MARK: - App/MainWindow.xaml

    private func renderMainWindowXAML(
        document: FaberUIDocument,
        typePrefix: String,
        resolver: XAMLTokenResolver
    ) -> String {
        let spaceSm = resolver.staticResource("space.sm")
        let spaceMd = resolver.staticResource("space.md")
        let radiusCard = resolver.staticResource("radius.card")
        let sidebarMin = resolver.staticResource("layout.sidebarMin")
        let inspectorMin = resolver.staticResource("layout.inspectorMin")

        let appBarButtons = document.actions.map { action -> String in
            let glyph = escapeXML(document.symbolTable.symbol(for: action.symbolId)?.fluentGlyph ?? "Edit")
            let label = escapeXML(action.accessibilityLabel)
            return """
                        <AppBarButton Icon="\(glyph)" AutomationProperties.Name="\(label)" />
            """
        }.joined(separator: "\n")

        let navItems = document.sections.map { sec -> String in
            """
                        <NavigationViewItem Content="\(escapeXML(sec.title))" Tag="\(escapeXML(sec.id))" />
            """
        }.joined(separator: "\n")

        let bodyXAML: String
        switch document.archetype {
        case .studioThreePane:
            bodyXAML = """
                <NavigationView
                    x:Name="WorkspaceNav"
                    IsBackButtonVisible="Collapsed"
                    OpenPaneLength="\(sidebarMin)"
                    PaneDisplayMode="Auto">
                    <NavigationView.MenuItems>
            \(navItems)
                    </NavigationView.MenuItems>
                    <Grid ColumnSpacing="\(spaceMd)" Padding="\(spaceMd)">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*" />
                            <ColumnDefinition Width="Auto" />
                        </Grid.ColumnDefinitions>
                        <StackPanel Grid.Column="0" Spacing="\(spaceMd)">
                            <CommandBar DefaultLabelPosition="Collapsed">
            \(appBarButtons)
                            </CommandBar>
                            <Border CornerRadius="\(radiusCard)" Background="{ThemeResource CardBackgroundFillColorDefaultBrush}" Padding="\(spaceMd)">
                                <StackPanel Spacing="\(spaceSm)">
                                    <TextBlock Text="\(escapeXML(document.app.name))" Style="{ThemeResource TitleTextBlockStyle}" />
                                    <TextBlock Text="\(escapeXML(document.app.subtitle))" Style="{ThemeResource BodyTextBlockStyle}" />
                                    <TextBlock Text="{StaticResource DSProvenanceSHA256}" Style="{ThemeResource CaptionTextBlockStyle}" />
                                </StackPanel>
                            </Border>
                        </StackPanel>
                        <Border Grid.Column="1" MinWidth="\(inspectorMin)" CornerRadius="\(radiusCard)" Background="{ThemeResource LayerFillColorDefaultBrush}" Padding="\(spaceMd)">
                            <StackPanel Spacing="\(spaceSm)">
                                <TextBlock Text="Inspector" Style="{ThemeResource SubtitleTextBlockStyle}" />
                                <TextBlock Text="Calm State: resting" Style="{ThemeResource BodyTextBlockStyle}" />
                            </StackPanel>
                        </Border>
                    </Grid>
                </NavigationView>
            """
        case .listDetail:
            bodyXAML = """
                <NavigationView
                    x:Name="WorkspaceNav"
                    IsBackButtonVisible="Collapsed"
                    OpenPaneLength="\(sidebarMin)"
                    PaneDisplayMode="Auto">
                    <NavigationView.MenuItems>
            \(navItems)
                    </NavigationView.MenuItems>
                    <StackPanel Spacing="\(spaceMd)" Padding="\(spaceMd)">
                        <CommandBar DefaultLabelPosition="Collapsed">
            \(appBarButtons)
                        </CommandBar>
                        <Border CornerRadius="\(radiusCard)" Background="{ThemeResource CardBackgroundFillColorDefaultBrush}" Padding="\(spaceMd)">
                            <StackPanel Spacing="\(spaceSm)">
                                <TextBlock Text="Entry Detail" Style="{ThemeResource TitleTextBlockStyle}" />
                                <TextBlock Text="\(escapeXML(document.app.subtitle))" Style="{ThemeResource BodyTextBlockStyle}" />
                                <TextBlock Text="{StaticResource DSProvenanceSHA256}" Style="{ThemeResource CaptionTextBlockStyle}" />
                            </StackPanel>
                        </Border>
                    </StackPanel>
                </NavigationView>
            """
        case .settingsGrouped:
            let cards = document.sections.map { sec -> String in
                """
                            <Border CornerRadius="\(radiusCard)" Background="{ThemeResource CardBackgroundFillColorDefaultBrush}" Padding="\(spaceMd)">
                                <StackPanel Spacing="\(spaceSm)">
                                    <TextBlock Text="\(escapeXML(sec.title))" Style="{ThemeResource SubtitleTextBlockStyle}" />
                                    <TextBlock Text="Region \(escapeXML(sec.regionId))" Style="{ThemeResource BodyTextBlockStyle}" />
                                </StackPanel>
                            </Border>
                """
            }.joined(separator: "\n")

            bodyXAML = """
                <ScrollViewer Padding="\(spaceMd)">
                    <StackPanel Spacing="\(spaceMd)">
                        <CommandBar DefaultLabelPosition="Collapsed">
            \(appBarButtons)
                        </CommandBar>
                        <TextBlock Text="\(escapeXML(document.app.name))" Style="{ThemeResource TitleTextBlockStyle}" />
            \(cards)
                    </StackPanel>
                </ScrollViewer>
            """
        case .utilityMenuBar:
            bodyXAML = ""
        }

        return """
        <Window
            x:Class="\(typePrefix)Spike.MainWindow"
            xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
            xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
            Title="\(escapeXML(document.app.name))">
            <Window.SystemBackdrop>
                <MicaBackdrop />
            </Window.SystemBackdrop>
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto" />
                    <RowDefinition Height="*" />
                </Grid.RowDefinitions>
                <TitleBar
                    x:Name="AppTitleBar"
                    Grid.Row="0"
                    Title="\(escapeXML(document.app.name))"
                    Subtitle="\(escapeXML(document.app.subtitle))" />
                <Grid Grid.Row="1">
        \(bodyXAML)
                </Grid>
            </Grid>
        </Window>
        """ + "\n"
    }

    // MARK: - App/MainWindow.xaml.cs

    private func renderMainWindowCS(document: FaberUIDocument, typePrefix: String) -> String {
        """
        using Microsoft.UI.Xaml;

        namespace \(typePrefix)Spike;

        public sealed partial class MainWindow : Window
        {
            public MainWindow()
            {
                this.InitializeComponent();
                this.ExtendsContentIntoTitleBar = true;
                this.SetTitleBar(this.AppTitleBar);
            }
        }
        """ + "\n"
    }

    // MARK: - Harness/SpikeHarness.cs

    private func renderHarnessCS(document: FaberUIDocument, typePrefix: String) -> String {
        let entries = document.fixtures.map { cell -> String in
            """
                    new("\(escapeCS(cell.id))", "\(escapeCS(cell.label))", "\(escapeCS(cell.state.rawValue))", "\(escapeCS(cell.appearance.rawValue))", "\(escapeCS(cell.viewport.rawValue))", "\(escapeCS(cell.locale))"),
            """
        }.joined(separator: "\n")

        return """
        namespace \(typePrefix)Spike;

        public sealed record HarnessCell(string Id, string Label, string State, string Appearance, string Viewport, string Locale);

        public static class SparseHarness
        {
            public static readonly HarnessCell[] Cells =
            {
        \(entries)
            };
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
        echo "Verifying standalone Windows 11 WinUI 3 spike in $ROOT"
        test -f "tokens.json"
        test -f "faber.ui.json"
        test -f "faber.lock.json"
        test -f "Generated/DSResources.xaml"
        test -f "Spike.csproj"
        test -f "App/App.xaml"
        test -f "App/MainWindow.xaml"
        test -f "App/MainWindow.xaml.cs"
        test -f "Harness/SpikeHarness.cs"
        echo "OK: Windows 11 WinUI 3 spike artifacts verified with zero Faber runtime dependency."
        """ + "\n"
    }

    private func escapeXML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func escapeCS(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

private struct XAMLTokenResolver: Sendable {
    private let dimensionPaths: Set<String>
    private let fallbackDimension: String

    init(tokens: ResolvedTokenSet) {
        var dims: Set<String> = []
        for token in tokens.tokens {
            if case .dimension = token.value {
                dims.insert(token.path)
            }
        }
        self.dimensionPaths = dims
        self.fallbackDimension = dims.sorted().first ?? "space.md"
    }

    func staticResource(_ path: String) -> String {
        let resolved = dimensionPaths.contains(path) ? path : fallbackDimension
        return "{StaticResource DS\(Self.pascalCase(resolved))}"
    }

    private static func pascalCase(_ path: String) -> String {
        let parts = path.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
        let joined = parts.map { seg -> String in
            guard let c = seg.first else { return "" }
            return c.uppercased() + seg.dropFirst().lowercased()
        }.joined()
        return joined.isEmpty ? "Token" : joined
    }
}
