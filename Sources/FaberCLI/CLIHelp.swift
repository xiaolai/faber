import FaberIconCore
import FaberCore
import Foundation

extension CLIParser {
    static func helpText(for subcommand: String?) -> String {
        if let orthogonal = OrthogonalHelp.text(for: subcommand) {
            return orthogonal
        }
        switch subcommand?.lowercased() {
        case "review":
            return ReviewCommands.helpText()
        case "plugin", "blade":
            return PluginCommands.helpText()
        case "logs":
            return LogsCommand.helpText()
        case "design":
            return DesignCommands.helpText()
        case "stage":
            return StageCommands.helpText()
        case "init":
            return """
            Usage:
              faber init [--dir <path>] [--write] [--force] [--json]
              faber init --archetype <split-workspace|media-player|web-app> [--platform <macos|web>]... [--with-shell] [--dir <path>] [--name <appName>] [--app-id <id>] [--write] [--force] [--json]
              faber init <dir> [--name <appName>] [--material <preset>] [--app-id <id>] [--force] [--json]

            Repo analyzer mode (default when no positional <dir> is passed, or with --dir / --write):
              Inspects a repository (default: current working directory) to detect platforms,
              design token prefixes, deep-link schemes, and route manifests, and previews or
              writes a valid faber.yaml manifest.

            Golden shell mode (when --archetype or --with-shell is passed):
              Scaffolds a zero-suppression macOS 26/27 Liquid Glass SwiftPM shell and/or
              semantic Web shell plus DESIGN.md, faber.yaml, and .legion/verification.yaml.

            Icon project mode (when a positional <dir> is passed without --dir / --write / --archetype / --with-shell, or with --name / --material / --app-id):
              Creates a starter faber.json icon project with normalized starter assets.

            Options:
              --dir <path>              Target repository directory (default: current directory)
              --archetype <kind>        Golden shell archetype: split-workspace, media-player, web-app
              --platform <name>         Target shell platform (repeatable): macos, web
              --with-shell              Scaffold golden shell sources alongside DESIGN.md and faber.yaml
              --name <appName>          App display name (icon project or golden shell mode)
              --app-id <id>             Reverse-DNS bundle / app identifier
              --write                   Write faber.yaml (or golden shell files) to the target directory
              -f, --force               Overwrite existing files
              --json                    Emit machine-readable JSON output
              -h, --help                Show this help text
            """
        case "skill":
            return """
            Usage: faber skill <print|install|status> [options]

            Manages the first-party Faber coding-agent skill (SKILL.md).

            Subcommands:
              print                     Print the bundled SKILL.md content
              install                   Install faber/SKILL.md into agent skill directories
              status                    Check installed skill paths and SHA-256 sync status

            Options:
              --target <list>           Comma-separated targets: agy, codex, claude, cursor, all (default: all)
              --dir <custom-dir>        Custom skill root directory (installs <dir>/faber/SKILL.md)
              -f, --force               Overwrite existing differing SKILL.md on install
              --json                    Emit machine-readable JSON output
              -h, --help                Show this help text
            """
        case "import-foreground":
            return """
            Usage: faber import-foreground <image> --out <png> [options]

            Extracts the foreground subject (preserving existing transparency, Apple Vision
            foreground instance mask, or deterministic border flood fill) and trims it
            edge-to-edge into a square transparent PNG (default 1024x1024).

            Options:
              -o, --out <png>           Destination PNG path (required)
              --size <px>               Square output size in pixels (default: 1024)
              --no-vision               Skip Apple Vision and use deterministic border flood fill
              --json                    Emit machine-readable JSON output
              -h, --help                Show this help text
            """
        case "sample-background":
            return """
            Usage: faber sample-background <image> --out <png> [options]

            Samples clean perimeter strips from a reference icon image and synthesizes a
            seamless full-bleed opaque square PNG (default 1024x1024).

            Options:
              -o, --out <png>           Destination PNG path (required)
              --size <px>               Square output size in pixels (default: 1024)
              --grain <strength>        Micro-grain multiplier >= 0.0 (default: 1.0)
              --json                    Emit machine-readable JSON output
              -h, --help                Show this help text
            """
        case "icon-compare":
            return """
            Usage: faber icon-compare <action> [arguments] [--state <path>] [--json]

            list | add <files...> | snapshot <file> [label] | select <uuid|none>
            pin <uuid> | move <uuid> <delta> | remove <uuid> | clear
            layout <compact|comfortable|large> <checkerboard|light|dark|wallpaper>

            Clear keeps pinned items and the live Studio tile.
            """
        case "icon-discover":
            return """
            Usage: faber icon-discover [<dir>] [--dir <dir>] [--json]

            Scans a repository for app & tray icons (.icon, .appiconset, SVG, PNG, .icns)
            using the shared Icon Studio discovery engine.
            """
        case "icon-edit":
            return """
            Usage: faber icon-edit <project.json|.icon> '<operation-json>' [--preview] [--expected-digest <sha>] [--write|--in-place] [--json]

            Prints the edited project JSON (or preview envelope with --preview).
            By default the source file is unchanged. Pass --write or --in-place to replace atomically.
            Operations:
              - add-layer (assetPath, layerName, destination, scale, offsetX, offsetY, rotationDegrees, opacity, visible, glass, specular, contactShadow, translucency)
              - transform / reset / delete / move (faber.json: layer UUID id or layerName; .icon: layerName only)
              - layer-state (visible, glass, specular, contactShadow, translucency)
              - background (fillType: solid|gradient|material|preset|image, color, startColor, endColor, angleDegrees, gradientKind, preset, assetPath, appearance, enabled)
              - background-texture (enabled, kind, intensity, assetPath, seed, appearance)
              - platform-background (platform, backgroundStyle: os-default|freeform-transparent|plated-background)
              - tray-icon (traySource: auto|custom, assetPath, scale, alphaThreshold, renderingMode, opticalFit, opticalWeightCompensation, opticalCentering, templateStyle, resetTray)

            Example: faber icon-edit AppIcon.icon '{"op":"add-layer","assetPath":"badge.svg","layerName":"Badge","scale":0.85}' --write --json
            Example: faber icon-edit faber.json '{"op":"transform","id":"<uuid>","opacity":0.75}' --write --json
            Example: faber icon-edit faber.json '{"op":"background","fillType":"preset","preset":"obsidian"}' --preview --json
            Example: faber icon-edit faber.json '{"op":"layer-state","id":"<uuid>","visible":false,"glass":true}' --write --json
            Example: faber icon-edit faber.json '{"op":"platform-background","platform":"windows","backgroundStyle":"plated-background"}' --write --json
            Example: faber icon-edit faber.json '{"op":"tray-icon","renderingMode":"full-color","scale":0.84}' --write --json
            """
        case "validate":
            return """
            Usage: faber validate <project.json|.icon> [options]

            Validates schema, layer bounds, path-traversal safety, and asset readability
            for a faber.json project or native Apple .icon bundle.
            Exits 0 when valid, non-zero with diagnostics when invalid.

            Options:
              --json                    Emit machine-readable JSON output
              -h, --help                Show this help text
            """
        case "build":
            return """
            Usage: faber build <project.json|.icon> --out <dir> [options]

            Compiles a faber.json project or native Apple .icon bundle into
            production icon artifacts for all requested platforms.

            Options:
              -t, --targets <list>      Comma-separated targets: apple,android,windows,linux,harmony,web (or all)
              -o, --out <dir>           Output root directory (required)
              --app-id <id>             Override bundle / application identifier for exported manifests
              --json                    Emit machine-readable JSON receipt
              -h, --help                Show this help text
            """
        case "targets":
            return """
            Usage: faber targets [--json]

            Lists all supported export platform targets.
            """
        case "spec", "harvest":
            return """
            Usage:
              faber spec list [--json]
              faber spec inspect <platform> [--json]
              faber spec check-freshness [--min-macos-sdk <ver>] [--json]
              faber spec status|lock [--project <dir>] [--json]
              faber spec harvest [--source local|upstream|both] [--platform all|<p>] [--check] [--json]
                  [--swiftinterface <file>] [--gir <file>] [--maven <file>] [--mdn-bcd <file>]
                  [--winmd <file>] [--harmony-sdk <file>]
                  [--stacks-dir <dir>] [--lockfile <file>] [--out <file>]
              faber spec refresh [--due] [--force] [--auto-promote-safe] [--compact|--full] [--limit <n>] [--observe <citation=sha256>] [--guidelines <dir>] [--state <file>] [--json]

            Inspects the Faber Living Spec Registry (7 platforms), audits local Xcode/SDK
            freshness, or runs the read-only structured SDK Spec Harvester.

            Platforms: macos, ios, android, windows, linux, harmonyos, web
            """
        case "gate":
            return """
            Usage: faber gate <spike-dir> [--platform <os>] [--strict] [--require-tier2] [--allowlist <file>] [--changed-only] [--git-ref <ref>] [--baseline <file>] [--json]

            Runs the 3-tier fail-closed conformance gate (Tier 0 schema & hash-locked
            Generated/DS.* provenance, Tier 1 21-rule AST/structural scar lint, Tier 2 evidence).
            Exits 0 on PASS, 1 on FAIL.
            """
        case "check":
            return """
            Usage: faber check [dir] [--platform <p>] [--host <ssh-alias>] [--changed-only] [--no-assets] [--native] [--update-snapshots] [--max-suppressions <N>] [--evidence-receipt <file>] [--strict] [--json]

            Unified honest UI check running:
              1. Static HIG & token audit (with faber.yaml token_prefixes and suppression budget ratchet)
              2. Binary & icon asset gate (unless --no-assets; catches APPLE-DOCK-INK, APPLE-MACOS-SDK-COMPAT, etc.)
              3. Native OS audits (when --native; headless Playwright/axe + visual/i18n detectors + .tree.yaml snapshots for web; remote Mac mini XCUI audit for macos/ios)
            """
        case "audit":
            return """
            Usage:
              faber audit <spike-dir> --targets <csv> [--remote <host>] [--out <dir>] [--baseline <dir>] [--browser <name>] [--allow-local-headless] [--cells <csv>] [--lima-instance <name>] [--app-cmd <cmd>] [--serial <id>] [--udid <id>] [--bundle-id <id>] [--url <url>] [--windows-transport ssh|winrm] [--json]
              faber audit [source] [--static] [--live] [--rubric] [--platform <os>] [--mode fast|evidence] [--baseline <file>] [--changed-only] [--max-suppressions <N>] [--require-full] [--evidence-receipt <file>] [--critique] [--require-critique] [--author-family <fam>] [--strict] [--include-inferred] [--json]
              faber audit --live|--rubric [--bundle <dir> | --inspect-json <file> [--image <png>]] [--platform <os>] [--json]
              faber audit diff <runA> <runB> [--out <contact-sheet-or-dir>] [--threshold <float>] [--json]
              faber audit --assets --path <dir> [--platform macos|ios|windows|android|harmonyos|linux|web] [--json]

            Executes the deterministic 10-phase visual & conformance audit runner for one
            or more targets and emits immutable evidence bundles with canonical verdicts
            (PASS, FAIL, SKIPPED, INFRA_ERROR, REVIEW_REQUIRED), or compares two audit runs.
            """
        case "routes":
            return """
            [DEPRECATED — use faber.yaml]
            Usage:
              faber routes init --repo <path> [--app <name>] [--scheme <scheme>] [--force] [--json]
              faber routes list --repo <path> [--json]
              faber routes validate --repo <path> [--json]

            [DEPRECATED — use faber.yaml] Manages and strictly validates the legacy
            declarative route & fixture graph at <repo>/contracts/faber.routes.json.
            """
        case "screen-sharing":
            return """
            Usage:
              faber screen-sharing --machine <id-or-platform> [--protocol auto|vnc|rdp] [--ssh-tunnel] [--remote-port <1-65535>] [--ssh-port <1-65535>] [--username <user>] [--probe] [--json]
              faber screen-sharing --host <hostname-or-alias> [--port|--remote-port <1-65535>] [--protocol auto|vnc|rdp] [--ssh-tunnel] [--ssh-port <1-65535>] [--username <user>] [--probe] [--json]
              faber screen-sharing --guest <windows|linux> --name <local-vm> [--session <id> --epoch <n>] [--json]

            Opens macOS Screen Sharing (VNC/RFB) or Microsoft Windows App (RDP).
            --machine resolves host, vncPort (5900), and rdpPort (3389) from ~/.faber/machines.json.
            --protocol auto checks VNC first and selects RDP automatically when :3389 is open without VNC.
            --ssh-tunnel forwards 127.0.0.1:<ephemeral> to the remote loopback port via BatchMode SSH.
            --probe performs a read-only RFB/RDP preflight check without opening a viewer window.
            Enter credentials only in Screen Sharing or Windows App.
            """
        case "vm":
            return """
            Usage:
              faber vm status [--json]
              faber vm list [--json]
              faber vm setup <macos|linux|windows> [--name <vm>] [--image|--iso <oci-or-iso>] [--cpus <n>] [--memory-gib <n>] [--disk-gib <n>] [--resolve-only|--dry-run] [--no-fetch] [--checkpointable] [--json]
              faber vm setup <ios|android|harmony> [--name <id>] [--image <path>] [--dry-run] [--json]
              faber vm start <macos|linux|windows> [--name <vm>] [--json]
              faber vm stop <macos|linux|windows> [--name <vm>] [--json]
              faber vm helpers status [--platform <macos|windows|android|harmony>] [--json]
              faber vm helpers ping <macos|windows|android|harmony> [--socket <path>] [--host <host>] [--port <n>] [--device <id>] [--timeout-ms <n>] [--json]
              faber vm helpers drain [--platform <macos|windows|android|harmony>] [--json]

            Manages local-first isolated VMs on the current Mac (Tart/VZ for macOS,
            QEMU+HVF for GNOME, KDE and Windows 11 ARM64 with official
            Microsoft Windows 11 ARM64 ISO auto-fetch).
            """
        case "live":
            return """
            Usage:
              faber live open --repo <path> [--web-base-url <url>] [--bundle-id <id>] [--route <id>] [--theme light|dark] [--fixture <name>] [--posture <state>] [--host <ssh>] [--platforms <csv>] [--allow-host-window] [--json]
              faber live status [--platform <csv>] [--host <ssh>] [--fast] [--no-probe] [--json]
              faber live state [--json]
              faber live errors [--platform <p>] [--limit <n>] [--clear] [--json]
              faber live pins list [--platform <p>] [--json]
              faber live pins add --platform <p> --x <0..1> --y <0..1> [--note <text>] [--route <id>] [--fixture <name>] [--theme light|dark] [--posture <state>] [--json]
              faber live pins clear [--platform <p>] [--json]
              faber live pins export [--platform <p>] [--format json|markdown] [--app <name>] [--out <file>] [--json]
              faber live runners [show|check] [--platform <csv>] [--no-probe] [--json]
              faber live runners init [--force] [--json]
              faber live runners set --platform <p> [--transport local|vm|ssh] [--host <ssh|local>] [--vm <name>] [--device <id>] [--enabled true|false] [--notes <text>] [--json]
              faber live start --platform <p> [--device <id>] [--posture phone|folded|half-open|unfolded|tablet|desktop] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--bundle-id <id>] [--base-url <url>] [--allow-host-window] [--json]
              faber live stop --platform <p> [--session <id>] [--host <ssh>] [--json]
              faber live install <app-path> --platform <p> [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--json]
              faber live route <route-id> --repo <path> --platform <p> [--theme light|dark] [--fixture <name>] [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live tap --platform <p> (--x <n> --y <n> | --target <id>) [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live type <text> --platform <p> [--target <id>] [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live key <key-name> --platform <p> [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live swipe --platform <p> --x1 <n> --y1 <n> --x2 <n> --y2 <n> [--duration-ms <ms>] [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live wait <ms> --platform <p> [--device <id>] [--host <ssh>] [--json]
              faber live posture <state> --platform <p> [--device <id>] [--host <ssh>] [--json]
              faber live capture <route-id|all> --repo <path> --platforms <csv> [--themes light,dark] [--fixture <name>] --out <dir> [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--bundle-id <id>] [--settle-ms <ms>] [--allow-host-window] [--verify] [--json]
              faber live snapshot --platform <p> --out <png> [--url <url>] [--repo <path>] [--device <id>] [--theme light|dark] [--wayland-display <name>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--bundle-id <id>] [--allow-host-window] [--verify] [--json]
              faber live ax-tree --platform <p> [--process <name>|--bundle-id <name>] [--title <substr>] [--max-depth <n>] [--device <id>] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--allow-host-window] [--json]
              faber live flow <flow-id> --repo <path> --platform <p> --out <dir> [--theme light|dark] [--host <ssh>] [--port <n>] [--proxy-jump <jump>] [--bundle-id <id>] [--settle-ms <ms>] [--allow-host-window] [--verify] [--json]
              faber live diff <before> <after> [--out <contact-sheet.png>] [--threshold <float>] [--json]

            Platforms: web, ios, android, linux, macos, harmony, windows
            """
        case "diff":
            return """
            Usage:
              faber diff <before> <after> [--out <sheet.png>] [--heatmap <heatmap.png>] [--threshold <0.01>] [--min-ssim <0.95>] [--ignore <x,y,w,h>] [--json]

            Compares two PNG screenshots (or directories) using perceptual SSIM, pixel diff ratio,
            and 64-bit dHash distance, with optional standalone heatmap and 3-panel contact sheet.
            Exits 0 on PASS, 1 on FAIL.
            """
        case "baseline":
            return """
            Usage:
              faber baseline save <image.png> --platform <p> --name <n> [--theme <t>] [--posture <pos>] [--dir <root>] [--scale <d>] [--ignore <x,y,w,h>] [--json]
              faber baseline check <image.png> --platform <p> --name <n> [--theme <t>] [--posture <pos>] [--dir <root>] [--threshold <0.01>] [--min-ssim <0.95>] [--heatmap <png>] [--out <sheet.png>] [--ignore <x,y,w,h>] [--json]
              faber baseline list [--platform <p>] [--dir <root>] [--json]

            Manages canonical multi-platform visual baselines and runs perceptual SSIM regression checks.
            """
        case "contact-sheet":
            return """
            Usage:
              faber contact-sheet [<label=path.png>...] [--dir <dir>] [--from-live-state] --out <sheet.png> [--columns <n>] [--cell-width <px>] [--cell-height <px>] [--title <text>] [--json]
              faber live grid ... (alias)

            Composites multi-platform screenshots into a labeled grid contact sheet PNG.
            """
        case "mcp":
            return """
            Usage:
              faber mcp

            Starts a stdio JSON-RPC 2.0 Model Context Protocol (MCP) server exposing Faber's
            local review, live runtime, design, perceptual diff, and baseline tools.
            """
        case "hig-immunity":
            return """
            Usage:
              faber hig brief --platform <os> --surface <id>[,<id>] [--guidelines <dir>] [--stacks <dir>] [--json]
              faber hig learn --id <scar> --inbox <dir> [--platform <os>] [--tier assets|static] [--bad <path>] [--good <path>] [--clean <path>] [--json]
              faber hig promote --id <scar> --inbox <dir> [--apply --rules <file>] [--json]

            Renders a surface contract card of at most 40 lines, records a scar, and
            promotes it only after the Stage B gate. --apply writes the caller-supplied
            rules file. Pinned guideline packs stay unchanged.
            """
        default:
            let targets = PlatformTarget.allCases.map(\.rawValue).joined(separator: ",")
            return """
            faber \(CLIConstants.version) — Unified Icon Smith, Conformance Gate & Multi-OS Live Verifier
            Icon Targets: \(targets)

            Project & Agent Setup Commands:
              faber init [--dir <path>] [--write] [--force] [--json]
              faber skill print | install | status [--target agy|codex|claude|cursor|all] [--dir <dir>] [--force] [--json]

            Icon Smith Commands:
              faber init <dir> [--name <appName>] [--material editorial|glass|obsidian|emerald|white] [--app-id <id>] [--force] [--json]
              faber import-foreground <image> --out <png> [--size <px>] [--no-vision] [--json]
              faber sample-background <image> --out <png> [--size <px>] [--grain <strength>] [--json]
              faber icon-compare <action> [arguments] [--state <path>] [--json]
              faber icon-discover [<dir>] [--dir <dir>] [--json]
              faber icon-edit <project.json|.icon> <operation-json> [--preview] [--expected-digest <sha>] [--write|--in-place] [--json]
              faber validate <project.json|.icon> [--json]
              faber build <project.json|.icon> [--targets apple,android,windows,linux,harmony,web] --out <dir> [--app-id <id>] [--appearance light|dark|clear|tinted|all] [--json]
              faber targets [--json]

            Living Spec & Conformance Commands:
              faber check [dir] [--platform <p>] [--host <ssh-alias>] [--changed-only] [--no-assets] [--native] [--update-snapshots] [--max-suppressions <N>] [--evidence-receipt <file>] [--strict] [--json]
              faber spec list | inspect <platform> | status | lock | check-freshness | harvest | refresh [--json]
              faber gate <target-dir> [--strict] [--require-tier2] [--changed-only] [--baseline <file>] [--json]
              faber audit [source] [--static] [--live] [--rubric] [--platform <os>] [--mode fast|evidence] [--max-suppressions <N>] [--require-full] [--evidence-receipt <file>] [--critique] [--require-critique] [--author-family <fam>] [--strict] [--json]
              faber audit --assets --path <dir> [--platform <os>] [--json]

            Operate Runtime & Verification Commands:
              faber plugin new | test | check | validate [options] (alias: faber blade)
              faber review <op> [--request <json|->] [--json]
              faber design <op> [options] [--request -] --json
              faber stage <validate|variants|export|render|demo|hot-swap> [options] [--json]
              faber status [--json]
              faber permissions status [--json]
              faber update status [--json]
              faber logs [--source all|daemon|app|stderr] [--level error|warn|info] [--since <duration|timestamp>] [--limit <n>] [--json]
              faber doctor [--dir <repo>] [--platform all|<p>] [--layer all|daemon|vms|lan|ai|project] [--deep] [--fix] [--bundle <file>] [--json]
              faber onboard status|scan|plan|apply|pair|ai|project|verify [--dir <repo>] [--json]
              faber machines list|discover-devices|use|add|remove|test|provision|path [--json]
              faber target list|up|down|set|snapshot|restore|suspend|resume|provision|import [--id <target>] [--url <url>] [--json]
              faber target console.input --session <id> --epoch <n> --width <px> --height <px> --action <json|-> --json
              faber target overlay.activate|overlay.status|overlay.dismiss --request <json|-> --json
              faber target annotation.create|annotation.list|annotation.replay --request <json|-> --json
              faber app launch|kill|route|open [--target <id>] [--manifest <faber.yaml>] [--workspace workbench|designAtlas] [--lens focus|compare|review|icon] [--json]
              faber inspect --target <id> [--som] [--logs] [--after <seq>] [--depth <n>] [--limit <1-200>] [--mode fast|evidence] [--include-image|--no-image] [--image-format png|jpeg|webp] [--scale <0.1-2.0>] [--roi x,y,w,h] [--since-snapshot <pN>] [--cache-ttl-ms <0-30000>] [--json]
              faber act --target <id> (<tap|type|key|swipe|scroll|back|wait> | --steps <json|->) [--mode fast|evidence] [--ref @eN] [--expect-route <r>] [--then-inspect] [--json]
              faber matrix [--manifest <faber.yaml>] [--scenarios <csv>] [--targets <csv>] [--critique] [--require-critique] [--author-family <fam>] [--json]
              faber matrix --parity <json|-|http(s)://URL> --json
              faber hig eras|list|rule <id>|crosswalk <pattern>|search <q>|brief|learn|promote [--limit <n>] [--compact|--full] [--json]
              faber pins list|add|verify|resolve|export [--format agent-brief|json|markdown] [--json]
              faber daemon status [--json]
              faber diff <before> <after> [--out <sheet.png>] [--heatmap <heatmap.png>] [--threshold <0.01>] [--min-ssim <0.95>] [--ignore <x,y,w,h>] [--json]
              faber baseline save | check | list [--platform <p>] [--name <n>] [--dir <root>] [--json]
              faber contact-sheet [<label=path.png>...] [--dir <dir>] [--from-live-state] --out <sheet.png> [--columns <n>] [--title <text>] [--json]
              faber mcp                 Start stdio JSON-RPC 2.0 MCP server

            Legacy Live & VM Commands (v3):
              faber routes init | list | validate --repo <path> [--json] [DEPRECATED — use faber.yaml]
              faber screen-sharing --machine <id|platform> | --host <host> [--protocol auto|vnc|rdp] [--ssh-tunnel] [--probe] | --guest <windows|linux> --name <vm> [--json]
              faber vm status | list | setup <macos|linux|windows|ios|android|harmony> | start | stop [--json]
              faber live <open|status|state|errors|pins|runners|start|stop|install|route|tap|type|key|swipe|wait|posture|capture|snapshot|ax-tree|flow|diff|grid> [--json]

            Global Options:
              -h, --help                Show help for faber or a subcommand
              -v, --version             Print version
            """
        }
    }
}
