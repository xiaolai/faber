# `faber-win-agent`

Lightweight, self-contained .NET 9 single-file Windows 11 agent implementing the JSON CLI contract consumed by `Sources/FaberRuntime/Adapters/WindowsLiveAdapter.swift` and `stacks/windows/capture.py`.

## Build & Publish (Windows 11 / .NET 9 SDK)

```powershell
dotnet publish tools/faber-win-agent/FaberWinAgent.csproj `
  -c Release `
  -r win-x64 `
  --self-contained true `
  -p:PublishSingleFile=true `
  -o dist/win-x64
```

Place `dist/win-x64/faber-win-agent.exe` on `PATH` (e.g., `C:\ProgramData\Faber\bin\faber-win-agent.exe`) on the Windows 11 runner node with OpenSSH Server (`sshd`) or WinRM enabled.

## CLI Contract

All commands emit deterministic single-line JSON on `stdout` (except `--version` and `capture --stdout`, which streams raw PNG bytes).

| Command | Example | Description |
|---|---|---|
| `--version` | `faber-win-agent --version` | Print agent version (`faber-win-agent 0.1.0`). |
| `status` | `faber-win-agent status` | Report Windows OS, architecture, active theme, backends, and active sessions. |
| `start` | `faber-win-agent start --session <id> --width 1440 --height 900 --transport freerdp` | Initialize a live session record. |
| `stop` | `faber-win-agent stop --session <id>` | Tear down a live session record. |
| `launch` | `faber-win-agent launch --exe C:\Apps\MyApp.exe` | Launch a WinUI 3 executable, AUMID (`--app-id`), or deep-link URI (`--url`). |
| `navigate` | `faber-win-agent navigate --url myapp://settings --fixture desktop` | Navigate via Windows URI protocol handler. |
| `capture` | `faber-win-agent capture --backend dxgi --format png --stdout` | Capture desktop or window (`--window`) to raw PNG stdout, file (`--out`), or base64 JSON. |
| `click` / `input click` | `faber-win-agent input click --automation-id SubmitBtn` | Click by AutomationId/name or `--x <x> --y <y>`. |
| `type` / `input type` | `faber-win-agent input type --text "Hello" --automation-id Composer` | Inject Unicode text via Win32 `SendInput`. |
| `input key` | `faber-win-agent input key --name Enter` | Send virtual key press. |
| `input drag` | `faber-win-agent input drag --x1 100 --y1 100 --x2 400 --y2 100 --duration-ms 250` | Perform smooth pointer drag. |
| `input resize` | `faber-win-agent input resize --width 1280 --height 800` | Resize active or titled window (`--window`). |
| `theme` | `faber-win-agent theme dark` / `faber-win-agent theme --mode light` | Switch `AppsUseLightTheme` & `SystemUsesLightTheme` and broadcast `WM_SETTINGCHANGE`. |
| `inspect-tree` | `faber-win-agent inspect-tree --depth 4` | Emit grader-compatible `{ viewport, elements }` UIA tree JSON. |
