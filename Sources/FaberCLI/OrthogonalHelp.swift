import FaberProtocol
import Foundation

enum OrthogonalHelp {
    static func text(for subcommand: String?) -> String? {
        switch subcommand?.lowercased() {
        case "doctor":
            return """
            Usage: faber doctor [--dir <repo>] [--platform all|<p>] [--layer all|daemon|vms|lan|ai|project] [--deep] [--fix|--fix-safe] [--cached] [--bundle <file>] [--anonymize] [--json]

            Unified 5-layer health and runtime readiness report:
              1. Daemon & IPC/SHM   2. Local VMs & Emulators   3. LAN/SSH Runners & Warm Helpers
              4. AI Providers (Optional)   5. Active Project & Deduplicated Recent Errors
            Default mode is fast read-only (< 3s, zero VM boots). --deep runs active canaries.
            --fix executes safe deterministic repairs. --bundle writes a secret-redacted JSON report.
            Missing setup exits 3, incompatibility exits 5.
            """
        case "onboard":
            return """
            Usage:
              faber onboard status [--dir <repo>] [--json]
              faber onboard scan [--dir <repo>] [--lan|--no-lan] [--ai|--no-ai] [--json]
              faber onboard plan [--dir <repo>] [--json]
              faber onboard apply [--dir <repo>] [--dry-run] [--auto-accept-local] [--skip-downloads|--allow-downloads] [--fix-safe] [--prefer-lan] [--resume] [--json]
              faber onboard pair [--host <alias>] [--platforms <csv>] [--install-helpers] [--dry-run] [--json]
              faber onboard ai <status|scan|probe|set|remove> [--provider <id>] [--kind <k>] [--base-url <url>] [--model <id>] [--allow-cloud-ai] [--json]
              faber onboard project [--dir <repo>] [--archetype <split-workspace|media-player|web-app>] [--platform <macos|web>]... [--with-shell] [--name <appName>] [--write|--repair] [--force] [--dry-run] [--json]
              faber onboard verify [--dir <repo>] [--platform <p>] [--deep] [--json]

            Guided onboarding workflow backed by faber doctor and ~/.faber/machines.json.
            """
        case "machines":
            return """
            Usage:
              faber machines list [--json]
              faber machines discover-devices [--json]
              faber machines use <platform> --mode local_vm|lan_ssh|local_native|physical_device|host_window_opt_in [--host <alias>] [--vm <name>] [--machine-id <id>] [--device|--serial <id>] [--transport usb|wifi_adb|wifi_hdc|devicectl] [--linux-remote-kind remote_lima|bare_metal_ssh] [--web-remote-kind remote_url|remote_browser] [--json]
              faber machines add --id <id> --kind local_vm|lan_ssh|local_simulator|local_browser|physical_device --platforms <csv> [--host <alias>] [--vm <name>] [--serial <id>] [--transport usb|wifi_adb|wifi_hdc|devicectl] [--linux-remote-kind remote_lima|bare_metal_ssh] [--web-remote-kind remote_url|remote_browser] [--image <ref>] [--virtio <path>] [--notes <text>] [--set-active] [--json]
              faber machines remove <id> [--json]
              faber machines test <platform|id> [--json]
              faber machines provision <platform> [--image <ref>] [--virtio <path>] [--golden-host <alias>] [--golden-path <path>] [--golden-sha256 <sha>] [--cpus <n>] [--memory-gb <n>] [--disk-gb <n>] [--dry-run] [--execute] [--json]
              faber machines path [--json]

            Centralized machine connection and provisioning manager backed by ~/.faber/machines.json (0600).
            Automatically migrates legacy ~/.config/faber/runners.json on first read.
            """
        case "target":
            return """
            Usage:
              faber target list [--json]
              faber target overlay.activate|overlay.status|overlay.dismiss --request <json|-> --json
              faber target annotation.create|annotation.list|annotation.replay --request <json|-> --json
                Supply session and epoch. Activate freezes a complete frame. Use its token to save or dismiss.
                Save with normalized x, y, optional width and height, and note. Replay by saved token.
              faber target input --session <session> --epoch <epoch> --width <px> --height <px> --action <json|-> --json
                Supply all four values from the same live frame. Use --action - to read JSON from stdin for text.
                Example action: '{"op":"tap","norm":[0.5,0.5]}'. Dispatch does not verify effect. Never replay a lost reply.
              faber target smoke --id <idle-target> --manifest <faber.yaml> --json
                Check Workbench media, every declared route, inspection and live audit on the running daemon.
              faber target up --id <target> --url <url> [--width <px>] [--height <px>] [--platform web] [--json]
              faber target up --id linux-gnome|linux-kde --manifest <faber.yaml> [--json]
              faber target up --id <target> --platform macos|linux|windows [--device <vm>] [--json]
              faber target up --id <target> --platform ios|android|harmony [--device <id>] [--bundle-id <app>] [--posture phone|tablet|folded|half-open|unfolded] [--manifest <faber.yaml>] [--json]
              faber target down --id <target> [--json]
              faber target set --id linux-gnome|linux-kde [--route <scene>] [--theme light|dark|system] [--width <px> --height <px>] [--json]
              faber target set --id <target> [--theme light|dark] [--route <id>] [--posture <state>] [--json]
              faber target snapshot --id <target> [--json]
              faber target restore|suspend|resume --id <target> [--json]
              faber target provision <web|linux|macos|windows|ios|android|harmony> [--name <id>] [--channel stable] [--from-lan <host>] [--dry-run] [--json]
              faber target import <windows|ios|android|harmony> <path> [--name <id>] [--sha256 <digest>] [--dry-run] [--json]

              faber target set --id <target> --background|--foreground [--priority <integer>] [--json]

            Web targets share one browser and isolated contexts.
            Native targets use faberd. For Android, use avd:<name> or emulator-<port>.
            Android and HarmonyOS foldables support folded, half-open, and unfolded.
            VM checkpoints require a daemon session. Only idle background guests can be evicted.
            Lower priority numbers are evicted first under critical memory pressure.
            Mobile provisioning uses the pinned Simulator, ARM64 AVD or HarmonyOS NEXT emulator.
            Import accepts iOS runtime DMGs, Android image ZIPs/directories and signed DevEco packages.
            Omit the path for HarmonyOS to resume a local scan. Supply a published SHA-256 for image ZIPs.
            A mobile runtime is registered only after a successful disposable canary.
            Windows acquisition uses the local golden cache, Downloads, runners.json, then the official Microsoft catalog.
            """
        case "status":
            return """
            Usage: faber status [--json]

            Reports unified control-plane mode (daemon or local), daemon health when running,
            and active sessions/targets using one stable JSON schema.
            """
        case "app":
            return """
            Usage:
              faber app launch --target <id> (--url <url> | --manifest <faber.yaml>) [--json]
              faber app route --target <id> --route <path> [--url <url>] [--json]
              faber app kill --target <id> [--json]

            Launch, route, and kill drive the target runtime. Use 'faber build' for icon artifacts.
            """
        case "inspect":
            return """
            Usage: faber inspect --target <id> [--interactive] [--som] [--logs] [--after <seq>] [--depth <n>] [--limit <1-200>] [--mode fast|evidence] [--include-image|--no-image] [--image-format png|jpeg|webp] [--scale <0.1-2.0>] [--roi x,y,w,h] [--since-snapshot <pN>] [--cache-ttl-ms <0-30000>] [--json]

            Binds @e refs, a clean frame, an optional Set-of-Mark frame, delta snapshots, and a redacted log cursor.
            """
        case "act":
            return """
            Usage:
              faber act --target <id> <tap|type|key|swipe|scroll|back|wait> [--mode fast|evidence] [--ref @eN] [--element <name>] [--norm x,y] [--xy x,y] [--end x,y] [--delta x,y] [--text <s>] [--key <name>] [--duration-ms <n>] [--snapshot <pN>] [--epoch <n>] [--action-id <id>] [--expect-route <r>] [--then-inspect] [--timeout-ms <n>] [--json]
              faber act --target <id> --steps <json|-> [--mode fast|evidence] [--return-only-final|--no-return-only-final] [--extract <csv|json>] [--stop-on-error|--no-stop-on-error] [--json]

            --ref uses the current unexpired snapshot or the explicit --snapshot. Run inspect before using a ref.
            A stale ref exits 1 with STALE_REF and retry inspect. A lost reply exits 1 with OUTCOME_UNKNOWN and retry never.
            """
        case "permissions":
            return """
            Usage: faber permissions status [--json]

            Reports macOS TCC Accessibility/Screen Recording status and persisted project folder bookmarks.
            Strictly read-only; never triggers system permission prompts.
            """
        case "update":
            return """
            Usage: faber update status [--json]

            Reports current version, build number, runtime profile/channel, appcast feed URL, and last persisted update error.
            Strictly read-only; performs no network requests.
            """
        case "matrix":
            return """
            Usage: faber matrix [--manifest <faber.yaml>] [--scenarios <csv>] [--targets <csv>] [--json]

                   faber matrix --web-observe <plan.json> --json
                   faber matrix --web-run <run-id> --json
                   faber matrix --parity <json|-|http(s)://URL> --json

            Manifest mode captures declared cells. Web observation opens fresh guest browser sessions for
            both builds, sends Tab and a click, and freezes the result. Use --web-run to recheck evidence.

            Parity is exclusive of other matrix options. Use --parity '{"op":"describe"}' --json
            to discover operations without a daemon. Pass - to read one JSON object up to 64 KiB
            from stdin. A literal HTTP or HTTPS URL opens a preview board with a generated operationId.
            Other operations use the running local daemon. Parity exits 2 for invalid requests,
            3 for unavailable evidence, and 4 for conflicts.
            """
        case "hig":
            return """
            Usage:
              faber hig eras [faber.yaml] [--json]
              faber hig list [--platform <os>] [--limit <1-500>] [--offset <n>] [--compact|--full] [--json]
              faber hig rule <id> [--platform <os>] [--json]
              faber hig crosswalk <pattern> [--json]
              faber hig search <query> [--platform <os>] [--limit <1-500>] [--offset <n>] [--compact|--full] [--json]
              faber hig brief --platform <os> --surface <id>[,<id>] [--guidelines <dir>] [--stacks <dir>] [--json]
              faber hig learn --id <scar> --inbox <dir> [--platform <os>] [--tier assets|static] [--note <text>] [--rule-id <id>] [--bad <path>] [--good <path>] [--clean <path>] [--json]
              faber hig promote --id <scar> --inbox <dir> [--apply --rules <file>] [--json]

            List and search default to compact mode (--limit 50) to stay agent context-safe. Pass --full for complete rule records.
            """
        case "pins":
            return """
            Usage:
              faber pins list [--json]
              faber pins add --project <id> --session <id> --target <id> --screen <id> --nx <0..1> --ny <0..1> [--note <text>] [--json]
              faber pins verify --id <pin> --state still-failing|cleared|needs-a-look [--json]
              faber pins resolve --id <pin> [--sha <git>] [--json]
              faber pins export [--format agent-brief|json|markdown] [--json]
            """
        case "daemon":
            let profile = FaberRuntimeProfile.current
            return """
            Usage:
              \(profile.cliName) daemon status [--json]

            In daemon mode status reports resources, memory pressure, sessions and eviction errors.
            In local mode it checks for the control socket. Manage \(profile.daemonName) lifecycle via launchctl (\(profile.daemonLabel)).
            Set FABER_CONTROL_MODE=daemon to forward operate verbs over control.sock.
            """
        default:
            return nil
        }
    }
}
