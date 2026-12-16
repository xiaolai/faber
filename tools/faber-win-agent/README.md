# `faber-win-agent`

Lightweight, self-contained .NET 9 single-file Windows 11 agent implementing the JSON CLI contract consumed by `Sources/FaberRuntime/Adapters/WindowsLiveAdapter.swift` and `stacks/windows/capture.py`.

## Build & Publish (Windows 11 ARM64 + x64 / .NET 9 SDK)

```powershell
# Default ARM64 VM runner:
dotnet publish tools/faber-win-agent/FaberWinAgent.csproj `
  -c Release `
  -r win-arm64 `
  --self-contained true `
  -p:PublishSingleFile=true `
  -o dist/win-arm64

# Optional x64 runner:
dotnet publish tools/faber-win-agent/FaberWinAgent.csproj -c Release -r win-x64 -o dist/win-x64
```

Place `faber-win-agent.exe` on `PATH` (or `%USERPROFILE%\.faber\faber-win-agent.exe`) on the Windows 11 runner node with OpenSSH Server (`sshd`) or WinRM enabled. If `sshd` runs in Session 0, register an interactive desktop helper task (`schtasks /Create /TN FaberWinInteractive /SC ONLOGON /RL HIGHEST /IT ...`) so UIA/GDI captures run in the active console session.

## CLI Contract

All commands emit deterministic single-line JSON on `stdout` (except `--version`, `capture --stdout`, and `capture --base64`).

| Command | Example | Description |
|---|---|---|
| `--version` | `faber-win-agent --version` | Print agent version (`faber-win-agent 1.0.0`). |
| `health` / `status` | `faber-win-agent health` | Report Windows OS, architecture, active theme, backends, and active sessions. |
| `start` | `faber-win-agent start --session <id> --width 1440 --height 900 --transport freerdp` | Initialize a live session record. |
| `stop` | `faber-win-agent stop --session <id>` | Tear down a live session record. |
| `open` / `launch` | `faber-win-agent open myapp://settings` | Launch a WinUI 3 executable, AUMID (`--app-id`), or deep-link URI. |
| `navigate` | `faber-win-agent navigate --url myapp://settings --fixture desktop` | Navigate via Windows URI protocol handler. |
| `capture` | `faber-win-agent capture --backend dxgi --base64 --process Mochie` | Capture desktop or process/titled window to raw PNG stdout, `--out`, or raw base64. |
| `tap` / `click` | `faber-win-agent tap --target SubmitBtn --process Mochie` | Click by AutomationId/name/`x,y` or `--x <x> --y <y>`. |
| `type` / `input type` | `faber-win-agent type --text "Hello" --target Composer` | Inject Unicode text via Win32 `SendInput`. |
| `key` / `input key` | `faber-win-agent key --name Enter` | Send virtual key press. |
| `input drag` | `faber-win-agent input drag --x1 100 --y1 100 --x2 400 --y2 100 --duration-ms 250` | Perform smooth pointer drag. |
| `input resize` | `faber-win-agent input resize --width 1280 --height 800` | Resize active or titled window (`--window`). |
| `theme` | `faber-win-agent theme dark` / `faber-win-agent theme --mode light` | Switch `AppsUseLightTheme` & `SystemUsesLightTheme` and broadcast `WM_SETTINGCHANGE`. |
| `ax-tree` | `faber-win-agent ax-tree --process Mochie --max-depth 6` | Emit unified `LiveAXNode` hierarchy JSON consumed by `WindowsLiveAdapter`. |
| `inspect-tree` | `faber-win-agent inspect-tree --depth 4` | Emit grader-compatible `{ viewport, elements }` UIA tree JSON. |
