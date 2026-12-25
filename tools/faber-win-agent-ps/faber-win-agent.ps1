<#
.SYNOPSIS
    faber-win-agent.ps1 — Zero-dependency Windows 11 live UI automation & capture agent for Faber.
.DESCRIPTION
    Self-contained PowerShell 5.1 / 7 + inline C# (.NET / Win32 / UIAutomationClient / System.Drawing)
    agent executed locally or over OpenSSH by Faber's WindowsLiveAdapter.

    Commands:
      --version | version
      health
      foreground
      logs
      theme <light|dark> | theme --mode <light|dark>
      open <uri-or-exe> [--args <str>]
      launch [--exe <path>] [--app-id <aumid>] [--url <uri>] [--args <str>]
      navigate --url <uri> [--fixture <name>]
      capture [--process <name>] [--title <substr>] [--out <path>] [--stdout] [--base64] [--backend <auto|gdi|dxgi>] [--format png]
      ax-tree [--app <name> | --process <name>] [--title <substr>] [--max-depth <n>]
      tap --target <automationId|name|x,y> [--x <n> --y <n>] [--process <name>]
      type [--target <automationId|name>] --text <str> [--process <name>]
      key --name <key>
      input click|type|key|drag|resize ...
      start --session <id> [--width <n>] [--height <n>] [--transport <str>]
      stop --session <id>
#>

[CmdletBinding()]
param(
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$RawArgs
)

$ErrorActionPreference = 'Stop'
$AgentVersion = '1.0.0'

try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
} catch {
    # Non-interactive stream without console handle
}

function Write-JsonOut {
    param([Parameter(Mandatory = $true)]$Object)
    # Each UIA level includes a node and its children array. At max depth
    # 16, the leaf's nested bounds exceed PowerShell's 32-level limit.
    $json = $Object | ConvertTo-Json -Depth 64 -Compress
    [Console]::Out.WriteLine($json)
}

function Fail-Agent {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [int]$ExitCode = 1
    )
    $errObj = [ordered]@{
        ok    = $false
        error = $Message
    }
    [Console]::Error.WriteLine(($errObj | ConvertTo-Json -Compress))
    exit $ExitCode
}

function Parse-Options {
    param([string[]]$Tokens)
    $opts = @{}
    $pos = New-Object System.Collections.Generic.List[string]
    $i = 0
    while ($i -lt $Tokens.Count) {
        $tok = $Tokens[$i]
        if ($tok -like '--*') {
            $eqIdx = $tok.IndexOf('=')
            if ($eqIdx -gt 2) {
                $k = $tok.Substring(2, $eqIdx - 2)
                $v = $tok.Substring($eqIdx + 1)
                $opts[$k] = $v
                $i++
            } else {
                $k = $tok.Substring(2)
                if (($i + 1) -lt $Tokens.Count -and -not ($Tokens[$i + 1] -like '--*')) {
                    $opts[$k] = $Tokens[$i + 1]
                    $i += 2
                } else {
                    $opts[$k] = $true
                    $i++
                }
            }
        } else {
            $pos.Add($tok)
            $i++
        }
    }
    return @{ Options = $opts; Positional = $pos.ToArray() }
}

function Ensure-NativeBridge {
    if ('FaberWinAgent.NativeBridge' -as [type]) {
        return
    }

    $refPaths = New-Object System.Collections.Generic.List[string]
    foreach ($asmName in @('System.Drawing', 'UIAutomationClient', 'UIAutomationTypes', 'WindowsBase')) {
        try {
            $loaded = [System.Reflection.Assembly]::LoadWithPartialName($asmName)
            if ($loaded -and $loaded.Location) {
                $refPaths.Add($loaded.Location)
            }
        } catch {
            # Ignore optional assembly load failure on partial environments
        }
    }
    try {
        Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue
        Add-Type -AssemblyName UIAutomationClient -ErrorAction SilentlyContinue
        Add-Type -AssemblyName UIAutomationTypes -ErrorAction SilentlyContinue
        Add-Type -AssemblyName WindowsBase -ErrorAction SilentlyContinue
    } catch {}

    # Also add System.Drawing.Common / Primitives on PowerShell 7 if present
    foreach ($asm in [AppDomain]::CurrentDomain.GetAssemblies()) {
        $n = $asm.GetName().Name
        if ($n -in @('System.Drawing', 'System.Drawing.Common', 'System.Drawing.Primitives', 'UIAutomationClient', 'UIAutomationTypes', 'WindowsBase', 'System.Runtime', 'System.Diagnostics.Process', 'System.ComponentModel.Primitives')) {
            if ($asm.Location -and -not $refPaths.Contains($asm.Location)) {
                $refPaths.Add($asm.Location)
            }
        }
    }

    $csharp = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows;
using System.Windows.Automation;

namespace FaberWinAgent
{
    public static class NativeBridge
    {
        [StructLayout(LayoutKind.Sequential)]
        public struct RECT
        {
            public int Left;
            public int Top;
            public int Right;
            public int Bottom;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct INPUT
        {
            public uint type;
            public InputUnion U;
        }

        [StructLayout(LayoutKind.Explicit)]
        public struct InputUnion
        {
            [FieldOffset(0)] public MOUSEINPUT mi;
            [FieldOffset(0)] public KEYBDINPUT ki;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct MOUSEINPUT
        {
            public int dx;
            public int dy;
            public uint mouseData;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct KEYBDINPUT
        {
            public ushort wVk;
            public ushort wScan;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        private const uint INPUT_MOUSE = 0;
        private const uint INPUT_KEYBOARD = 1;
        private const uint MOUSEEVENTF_MOVE = 0x0001;
        private const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
        private const uint MOUSEEVENTF_LEFTUP = 0x0004;
        private const uint MOUSEEVENTF_ABSOLUTE = 0x8000;
        private const uint MOUSEEVENTF_VIRTUALDESK = 0x4000;
        private const uint KEYEVENTF_KEYUP = 0x0002;
        private const uint KEYEVENTF_UNICODE = 0x0004;
        private const int DWMWA_EXTENDED_FRAME_BOUNDS = 9;
        private const uint PW_RENDERFULLCONTENT = 0x00000002;
        private const uint WM_SETTINGCHANGE = 0x001A;
        private const uint SMTO_ABORTIFHUNG = 0x0002;
        private const int SW_RESTORE = 9;
        private const int SM_CXSCREEN = 0;
        private const int SM_CYSCREEN = 1;
        private const int SM_XVIRTUALSCREEN = 76;
        private const int SM_YVIRTUALSCREEN = 77;
        private const int SM_CXVIRTUALSCREEN = 78;
        private const int SM_CYVIRTUALSCREEN = 79;

        [DllImport("user32.dll")]
        private static extern bool SetProcessDpiAwarenessContext(IntPtr value);

        [DllImport("user32.dll")]
        private static extern bool SetProcessDPIAware();

        [DllImport("user32.dll")]
        private static extern uint GetDpiForSystem();

        [DllImport("user32.dll")]
        private static extern int GetSystemMetrics(int nIndex);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("user32.dll")]
        private static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        private static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, uint nFlags);

        [DllImport("dwmapi.dll")]
        private static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out RECT pvAttribute, int cbAttribute);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr SendMessageTimeout(
            IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam,
            uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);

        public static void EnableDpiAwareness()
        {
            try
            {
                // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = -4
                if (!SetProcessDpiAwarenessContext(new IntPtr(-4)))
                {
                    SetProcessDPIAware();
                }
            }
            catch
            {
                try { SetProcessDPIAware(); } catch { }
            }
        }

        public static Dictionary<string, object> GetForegroundWindowInfo()
        {
            var info = new Dictionary<string, object>();
            info["foregroundApp"] = null;
            info["foregroundWindowTitle"] = null;
            try
            {
                IntPtr fg = GetForegroundWindow();
                if (fg == IntPtr.Zero) return info;
                var sb = new StringBuilder(512);
                int len = GetWindowText(fg, sb, sb.Capacity);
                if (len > 0)
                {
                    string title = sb.ToString().Trim();
                    if (!string.IsNullOrEmpty(title)) info["foregroundWindowTitle"] = title;
                }
                uint pid = 0;
                GetWindowThreadProcessId(fg, out pid);
                if (pid > 0)
                {
                    try
                    {
                        using (var proc = Process.GetProcessById((int)pid))
                        {
                            string name = (proc.ProcessName ?? "").Trim();
                            if (!string.IsNullOrEmpty(name)) info["foregroundApp"] = name;
                        }
                    }
                    catch { }
                }
            }
            catch { }
            return info;
        }

        public static double GetDpiScale()
        {
            EnableDpiAwareness();
            try
            {
                uint dpi = GetDpiForSystem();
                if (dpi > 0) return Math.Round(dpi / 96.0, 2);
            }
            catch { }
            return 1.0;
        }

        public static void BroadcastThemeChange()
        {
            UIntPtr result;
            SendMessageTimeout(
                new IntPtr(0xffff),
                WM_SETTINGCHANGE,
                UIntPtr.Zero,
                "ImmersiveColorSet",
                SMTO_ABORTIFHUNG,
                2000,
                out result
            );
        }

        private static readonly HashSet<string> ConsoleWindowClasses = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "ConsoleWindowClass",
            "CASCADIA_HOSTING_WINDOW_CLASS",
            "PseudoConsoleWindow",
            "Shell_TrayWnd",
            "Shell_SecondaryTrayWnd",
            "Progman",
            "WorkerW"
        };

        private static readonly HashSet<string> ConsoleProcessNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "powershell",
            "pwsh",
            "conhost",
            "cmd",
            "windowsterminal",
            "openconsole",
            "explorer"
        };

        public static bool IsConsoleOrShellWindow(IntPtr hWnd, bool allowFileExplorer = false)
        {
            if (hWnd == IntPtr.Zero) return true;
            string className = "";
            try
            {
                var cls = new StringBuilder(256);
                if (GetClassName(hWnd, cls, cls.Capacity) > 0)
                {
                    className = cls.ToString();
                    if (ConsoleWindowClasses.Contains(className))
                    {
                        return true;
                    }
                }
            }
            catch { }
            try
            {
                uint pid;
                GetWindowThreadProcessId(hWnd, out pid);
                if (pid != 0)
                {
                    var proc = Process.GetProcessById((int)pid);
                    var pname = (proc.ProcessName ?? "").Trim();
                    if (allowFileExplorer
                        && pname.Equals("explorer", StringComparison.OrdinalIgnoreCase)
                        && (className.Equals("CabinetWClass", StringComparison.OrdinalIgnoreCase)
                            || className.Equals("ExploreWClass", StringComparison.OrdinalIgnoreCase)))
                    {
                        return false;
                    }
                    if (ConsoleProcessNames.Contains(pname))
                    {
                        return true;
                    }
                }
            }
            catch { }
            return false;
        }

        public static IntPtr FindWindow(string processName, string titleSubstr)
        {
            string normProc = string.IsNullOrWhiteSpace(processName)
                ? null
                : processName.Trim().ToLowerInvariant();
            if (normProc != null && normProc.EndsWith(".exe"))
            {
                normProc = normProc.Substring(0, normProc.Length - 4);
            }
            string normTitle = string.IsNullOrWhiteSpace(titleSubstr)
                ? null
                : titleSubstr.Trim().ToLowerInvariant();

            IntPtr found = IntPtr.Zero;
            int bestArea = -1;

            EnumWindows((hWnd, lParam) =>
            {
                if (!IsWindowVisible(hWnd)) return true;
                if (normProc == null && IsConsoleOrShellWindow(hWnd, normTitle != null)) return true;

                RECT r;
                if (!GetWindowBounds(hWnd, out r)) return true;
                int w = r.Right - r.Left;
                int h = r.Bottom - r.Top;
                if (w < 40 || h < 40) return true;

                if (normProc != null)
                {
                    uint pid;
                    GetWindowThreadProcessId(hWnd, out pid);
                    if (pid == 0) return true;
                    try
                    {
                        var proc = Process.GetProcessById((int)pid);
                        var pname = (proc.ProcessName ?? "").ToLowerInvariant();
                        if (pname != normProc && !pname.Contains(normProc))
                        {
                            return true;
                        }
                    }
                    catch
                    {
                        return true;
                    }
                }

                if (normTitle != null)
                {
                    var sb = new StringBuilder(512);
                    GetWindowText(hWnd, sb, sb.Capacity);
                    var title = sb.ToString().ToLowerInvariant();
                    if (!title.Contains(normTitle)) return true;
                }

                int area = w * h;
                if (area > bestArea)
                {
                    bestArea = area;
                    found = hWnd;
                }
                return true;
            }, IntPtr.Zero);

            return found;
        }

        public static bool GetWindowBounds(IntPtr hWnd, out RECT rect)
        {
            rect = new RECT();
            try
            {
                int hr = DwmGetWindowAttribute(hWnd, DWMWA_EXTENDED_FRAME_BOUNDS, out rect, Marshal.SizeOf(typeof(RECT)));
                if (hr == 0 && (rect.Right - rect.Left) > 0 && (rect.Bottom - rect.Top) > 0)
                {
                    return true;
                }
            }
            catch { }
            return GetWindowRect(hWnd, out rect);
        }

        public static byte[] CapturePng(string processName, string titleSubstr)
        {
            EnableDpiAwareness();

            if (!string.IsNullOrWhiteSpace(processName) || !string.IsNullOrWhiteSpace(titleSubstr))
            {
                IntPtr hWnd = FindWindow(processName, titleSubstr);
                if (hWnd == IntPtr.Zero)
                {
                    throw new InvalidOperationException("No visible window matched process='" + (processName ?? "") + "' title='" + (titleSubstr ?? "") + "'.");
                }
                RECT bounds;
                if (!GetWindowBounds(hWnd, out bounds))
                {
                    throw new InvalidOperationException("Failed to read target window bounds.");
                }
                int width = Math.Max(1, bounds.Right - bounds.Left);
                int height = Math.Max(1, bounds.Bottom - bounds.Top);

                using (var bmp = new Bitmap(width, height, PixelFormat.Format32bppArgb))
                {
                    bool printed = false;
                    using (var g = Graphics.FromImage(bmp))
                    {
                        IntPtr hdc = g.GetHdc();
                        try
                        {
                            printed = PrintWindow(hWnd, hdc, PW_RENDERFULLCONTENT);
                        }
                        finally
                        {
                            g.ReleaseHdc(hdc);
                        }
                    }

                    if (!printed || IsMostlyEmpty(bmp))
                    {
                        using (var g = Graphics.FromImage(bmp))
                        {
                            g.CopyFromScreen(bounds.Left, bounds.Top, 0, 0, new System.Drawing.Size(width, height), CopyPixelOperation.SourceCopy);
                        }
                    }

                    using (var ms = new MemoryStream())
                    {
                        bmp.Save(ms, ImageFormat.Png);
                        return ms.ToArray();
                    }
                }
            }
            else
            {
                int width = Math.Max(1, GetSystemMetrics(SM_CXSCREEN));
                int height = Math.Max(1, GetSystemMetrics(SM_CYSCREEN));
                using (var bmp = new Bitmap(width, height, PixelFormat.Format32bppArgb))
                {
                    using (var g = Graphics.FromImage(bmp))
                    {
                        g.CopyFromScreen(0, 0, 0, 0, new System.Drawing.Size(width, height), CopyPixelOperation.SourceCopy);
                    }
                    using (var ms = new MemoryStream())
                    {
                        bmp.Save(ms, ImageFormat.Png);
                        return ms.ToArray();
                    }
                }
            }
        }

        private static bool IsMostlyEmpty(Bitmap bmp)
        {
            int stepX = Math.Max(1, bmp.Width / 8);
            int stepY = Math.Max(1, bmp.Height / 8);
            for (int y = stepY / 2; y < bmp.Height; y += stepY)
            {
                for (int x = stepX / 2; x < bmp.Width; x += stepX)
                {
                    Color c = bmp.GetPixel(x, y);
                    if (c.A > 0 && (c.R > 0 || c.G > 0 || c.B > 0))
                    {
                        return false;
                    }
                }
            }
            return true;
        }

        public static void ResizeWindow(string processName, string titleSubstr, int width, int height)
        {
            IntPtr hWnd = (!string.IsNullOrWhiteSpace(processName) || !string.IsNullOrWhiteSpace(titleSubstr))
                ? FindWindow(processName, titleSubstr)
                : GetForegroundWindow();
            if (hWnd == IntPtr.Zero)
            {
                throw new InvalidOperationException("No target window found for resize.");
            }
            RECT bounds;
            GetWindowRect(hWnd, out bounds);
            ShowWindow(hWnd, SW_RESTORE);
            MoveWindow(hWnd, bounds.Left, bounds.Top, Math.Max(320, width), Math.Max(320, height), true);
        }

        private static void SendChecked(INPUT[] events)
        {
            uint requested = (uint)events.Length;
            uint sent = SendInput(requested, events, Marshal.SizeOf(typeof(INPUT)));
            // A short write can be partially visible. Never replay the batch.
            if (sent != requested)
                throw new InvalidOperationException("Windows did not acknowledge every input event.");
        }

        public static void ClickAt(int x, int y)
        {
            EnableDpiAwareness();
            MovePointerAbsolute(x, y);
            var inputs = new INPUT[2];
            inputs[0].type = INPUT_MOUSE;
            inputs[0].U.mi.dwFlags = MOUSEEVENTF_LEFTDOWN;
            inputs[1].type = INPUT_MOUSE;
            inputs[1].U.mi.dwFlags = MOUSEEVENTF_LEFTUP;
            SendChecked(inputs);
        }

        public static void Drag(int x1, int y1, int x2, int y2, int durationMs)
        {
            EnableDpiAwareness();
            int steps = Math.Max(4, Math.Min(30, durationMs / 16));
            MovePointerAbsolute(x1, y1);
            var down = new INPUT[1];
            down[0].type = INPUT_MOUSE;
            down[0].U.mi.dwFlags = MOUSEEVENTF_LEFTDOWN;
            SendChecked(down);
            try
            {
                int stepDelay = Math.Max(0, durationMs / steps);
                for (int i = 1; i <= steps; i++)
                {
                    int cx = x1 + ((x2 - x1) * i) / steps;
                    int cy = y1 + ((y2 - y1) * i) / steps;
                    MovePointerAbsolute(cx, cy);
                    if (stepDelay > 0) Thread.Sleep(stepDelay);
                }
            }
            finally
            {
                // Release a confirmed press even if a later pointer move failed.
                var up = new INPUT[1];
                up[0].type = INPUT_MOUSE;
                up[0].U.mi.dwFlags = MOUSEEVENTF_LEFTUP;
                SendChecked(up);
            }
        }

        private static void MovePointerAbsolute(int x, int y)
        {
            int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
            int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
            int vw = Math.Max(1, GetSystemMetrics(SM_CXVIRTUALSCREEN));
            int vh = Math.Max(1, GetSystemMetrics(SM_CYVIRTUALSCREEN));
            int absX = (int)Math.Round(((double)(x - vx) * 65535.0) / Math.Max(1, vw - 1));
            int absY = (int)Math.Round(((double)(y - vy) * 65535.0) / Math.Max(1, vh - 1));
            var move = new INPUT[1];
            move[0].type = INPUT_MOUSE;
            move[0].U.mi.dx = absX;
            move[0].U.mi.dy = absY;
            move[0].U.mi.dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
            SendChecked(move);
        }

        public static void SendUnicodeText(string text)
        {
            if (string.IsNullOrEmpty(text)) return;
            var list = new List<INPUT>(text.Length * 2);
            foreach (char ch in text)
            {
                var down = new INPUT();
                down.type = INPUT_KEYBOARD;
                down.U.ki.wScan = ch;
                down.U.ki.dwFlags = KEYEVENTF_UNICODE;
                list.Add(down);

                var up = new INPUT();
                up.type = INPUT_KEYBOARD;
                up.U.ki.wScan = ch;
                up.U.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
                list.Add(up);
            }
            SendChecked(list.ToArray());
        }

        public static void SendVirtualKey(string keyName)
        {
            ushort vk = ResolveVirtualKey(keyName);
            var inputs = new INPUT[2];
            inputs[0].type = INPUT_KEYBOARD;
            inputs[0].U.ki.wVk = vk;
            inputs[1].type = INPUT_KEYBOARD;
            inputs[1].U.ki.wVk = vk;
            inputs[1].U.ki.dwFlags = KEYEVENTF_KEYUP;
            SendChecked(inputs);
        }

        private static ushort ResolveVirtualKey(string name)
        {
            switch ((name ?? "").Trim().ToLowerInvariant())
            {
                case "enter": case "return": return 0x0D;
                case "tab": return 0x09;
                case "esc": case "escape": return 0x1B;
                case "space": return 0x20;
                case "backspace": case "back": return 0x08;
                case "browserback": return 0xA6;
                case "delete": case "del": return 0x2E;
                case "left": return 0x25;
                case "up": return 0x26;
                case "right": return 0x27;
                case "down": return 0x28;
                case "home": return 0x24;
                case "end": return 0x23;
                case "pageup": return 0x21;
                case "pagedown": return 0x22;
                default:
                    if (!string.IsNullOrEmpty(name) && name.Length == 1)
                    {
                        char c = char.ToUpperInvariant(name[0]);
                        if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) return (ushort)c;
                    }
                    throw new ArgumentException("Unsupported key name: " + name);
            }
        }

        public static AutomationElement ResolveRootElement(string processName, string titleSubstr)
        {
            if (!string.IsNullOrWhiteSpace(processName) || !string.IsNullOrWhiteSpace(titleSubstr))
            {
                IntPtr hWnd = FindWindow(processName, titleSubstr);
                if (hWnd == IntPtr.Zero)
                {
                    throw new InvalidOperationException("No visible window matched process='" + (processName ?? "") + "' title='" + (titleSubstr ?? "") + "'.");
                }
                return AutomationElement.FromHandle(hWnd);
            }
            IntPtr fg = GetForegroundWindow();
            if (fg != IntPtr.Zero && IsWindowVisible(fg) && !IsConsoleOrShellWindow(fg))
            {
                try { return AutomationElement.FromHandle(fg); } catch { }
            }
            // Foreground is absent or a console/terminal host; enumerate visible non-console desktop windows.
            AutomationElement bestElement = null;
            double bestArea = -1;
            try
            {
                var children = AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition);
                for (int i = 0; i < children.Count; i++)
                {
                    var el = children[i];
                    try
                    {
                        if (el.Current.IsOffscreen) continue;
                        int nativeHandle = el.Current.NativeWindowHandle;
                        if (nativeHandle != 0 && IsConsoleOrShellWindow(new IntPtr(nativeHandle))) continue;
                        var rect = el.Current.BoundingRectangle;
                        if (rect.IsEmpty || double.IsInfinity(rect.Width) || double.IsInfinity(rect.Height)) continue;
                        if (rect.Width < 40 || rect.Height < 40) continue;
                        double area = rect.Width * rect.Height;
                        if (area > bestArea)
                        {
                            bestArea = area;
                            bestElement = el;
                        }
                    }
                    catch { }
                }
            }
            catch { }
            if (bestElement != null)
            {
                return bestElement;
            }
            IntPtr fallback = FindWindow(null, null);
            if (fallback != IntPtr.Zero)
            {
                try { return AutomationElement.FromHandle(fallback); } catch { }
            }
            return AutomationElement.RootElement;
        }

        public static AutomationElement FindTargetElement(string target, string processName, string titleSubstr)
        {
            var root = ResolveRootElement(processName, titleSubstr);
            var byId = root.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, target));
            if (byId != null) return byId;

            var byName = root.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.NameProperty, target));
            if (byName != null) return byName;

            // Case-insensitive substring fallback across descendants (bounded)
            string needle = target.ToLowerInvariant();
            var all = root.FindAll(TreeScope.Descendants, Condition.TrueCondition);
            for (int i = 0; i < all.Count && i < 2000; i++)
            {
                var el = all[i];
                try
                {
                    string id = (el.Current.AutomationId ?? "").ToLowerInvariant();
                    string nm = (el.Current.Name ?? "").ToLowerInvariant();
                    if (id == needle || nm == needle || (!string.IsNullOrEmpty(nm) && nm.Contains(needle)))
                    {
                        return el;
                    }
                }
                catch { }
            }
            throw new InvalidOperationException("UIAutomation target not found: '" + target + "'.");
        }

        public static string InvokeTarget(string target, string processName, string titleSubstr)
        {
            var el = FindTargetElement(target, processName, titleSubstr);
            object patternObj;
            if (el.TryGetCurrentPattern(InvokePattern.Pattern, out patternObj))
            {
                ((InvokePattern)patternObj).Invoke();
                return "invoke-pattern";
            }
            if (el.TryGetCurrentPattern(SelectionItemPattern.Pattern, out patternObj))
            {
                ((SelectionItemPattern)patternObj).Select();
                return "selection-item-pattern";
            }
            if (el.TryGetCurrentPattern(TogglePattern.Pattern, out patternObj))
            {
                ((TogglePattern)patternObj).Toggle();
                return "toggle-pattern";
            }
            var rect = el.Current.BoundingRectangle;
            if (!rect.IsEmpty && rect.Width > 0 && rect.Height > 0)
            {
                int cx = (int)Math.Round(rect.Left + rect.Width / 2.0);
                int cy = (int)Math.Round(rect.Top + rect.Height / 2.0);
                ClickAt(cx, cy);
                return "bounds-click(" + cx + "," + cy + ")";
            }
            throw new InvalidOperationException("Target '" + target + "' has no invokable pattern or visible bounds.");
        }

        public static string TypeIntoTarget(string target, string text, string processName, string titleSubstr)
        {
            if (string.IsNullOrWhiteSpace(target))
            {
                SendUnicodeText(text);
                return "focused-sendinput";
            }
            var el = FindTargetElement(target, processName, titleSubstr);
            object patternObj;
            if (el.TryGetCurrentPattern(ValuePattern.Pattern, out patternObj))
            {
                var vp = (ValuePattern)patternObj;
                if (!vp.Current.IsReadOnly)
                {
                    vp.SetValue(text);
                    return "value-pattern";
                }
            }
            try { el.SetFocus(); } catch { }
            Thread.Sleep(50);
            SendUnicodeText(text);
            return "focus-sendinput";
        }

        public static Dictionary<string, object> BuildAxTree(string processName, string titleSubstr, int maxDepth)
        {
            var root = ResolveRootElement(processName, titleSubstr);
            return WalkNode(root, 0, Math.Max(1, Math.Min(maxDepth, 16)));
        }

        private static Dictionary<string, object> WalkNode(AutomationElement el, int depth, int maxDepth)
        {
            string autoId = "";
            string name = "";
            string ctrlType = "Unknown";
            bool isEnabled = false;
            bool hasFocus = false;
            bool isOffscreen = true;
            int bx = 0, by = 0, bw = 0, bh = 0;

            try { autoId = el.Current.AutomationId ?? ""; } catch { }
            try { name = el.Current.Name ?? ""; } catch { }
            try
            {
                var ct = el.Current.ControlType;
                if (ct != null && ct.ProgrammaticName != null)
                {
                    ctrlType = ct.ProgrammaticName.Replace("ControlType.", "");
                }
            }
            catch { }
            try { isEnabled = el.Current.IsEnabled; } catch { }
            try { hasFocus = el.Current.HasKeyboardFocus; } catch { }
            try { isOffscreen = el.Current.IsOffscreen; } catch { }
            try
            {
                var r = el.Current.BoundingRectangle;
                if (!r.IsEmpty && !double.IsInfinity(r.Left) && !double.IsInfinity(r.Top) && !double.IsInfinity(r.Width) && !double.IsInfinity(r.Height))
                {
                    bx = (int)Math.Round(r.Left);
                    by = (int)Math.Round(r.Top);
                    bw = (int)Math.Round(r.Width);
                    bh = (int)Math.Round(r.Height);
                }
            }
            catch { }

            var children = new List<Dictionary<string, object>>();
            if (depth < maxDepth)
            {
                try
                {
                    var walker = TreeWalker.ControlViewWalker;
                    var child = walker.GetFirstChild(el);
                    int count = 0;
                    while (child != null && count < 128)
                    {
                        children.Add(WalkNode(child, depth + 1, maxDepth));
                        child = walker.GetNextSibling(child);
                        count++;
                    }
                }
                catch { }
            }

            var bounds = new Dictionary<string, object>();
            bounds["x"] = bx;
            bounds["y"] = by;
            bounds["width"] = bw;
            bounds["height"] = bh;

            var node = new Dictionary<string, object>();
            node["automationId"] = autoId;
            node["name"] = name;
            node["controlType"] = ctrlType;
            node["bounds"] = bounds;
            node["isEnabled"] = isEnabled;
            node["hasKeyboardFocus"] = hasFocus;
            node["isOffscreen"] = isOffscreen;
            node["children"] = children;
            return node;
        }
    }
}
'@

    if ($refPaths.Count -gt 0) {
        Add-Type -TypeDefinition $csharp -Language CSharp -ReferencedAssemblies ($refPaths.ToArray())
    } else {
        Add-Type -TypeDefinition $csharp -Language CSharp -ReferencedAssemblies @('System.Drawing', 'UIAutomationClient', 'UIAutomationTypes', 'WindowsBase')
    }
}

function Get-CurrentTheme {
    try {
        $regPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
        $val = (Get-ItemProperty -Path $regPath -Name 'AppsUseLightTheme' -ErrorAction Stop).AppsUseLightTheme
        if ($val -eq 0) { return 'dark' }
        return 'light'
    } catch {
        return 'light'
    }
}

# MARK: - Session 0 -> Interactive Session 1 Bridge

function Test-HasInteractiveDesktopSession {
    try {
        $activeExplorer = Get-Process -Name 'explorer' -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -gt 0 } | Select-Object -First 1
        return ($null -ne $activeExplorer)
    } catch {
        return $false
    }
}

function Test-IsGuiLaunchTarget {
    param([string]$Target)
    if ([string]::IsNullOrWhiteSpace($Target)) { return $false }
    $trimmed = $Target.Trim()
    if ($trimmed -match '\.exe("|\s|$)' -or $trimmed.ToLowerInvariant().EndsWith('.exe')) { return $true }
    if ($trimmed -like 'shell:AppsFolder\*') { return $true }
    if ($trimmed -match '^[A-Za-z][A-Za-z0-9+.-]*://' -and $trimmed -notmatch '^https?://') { return $true }
    return $false
}

function Start-ProcessInInteractiveSession {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string]$Arguments = ''
    )
    if (-not (Test-HasInteractiveDesktopSession)) {
        throw "Cannot launch GUI executable '$FilePath' from non-interactive Session 0 without an active desktop user session (WinUI 3 / Microsoft.UI.Xaml.dll crashes with 0xc000027b in Session 0). Sign into a desktop session (Session 1+) and retry."
    }

    $taskName = "FaberLaunch_$([Guid]::NewGuid().ToString('N').Substring(0, 12))"
    $created = $false
    try {
        $registered = $false
        if (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue) {
            try {
                $userName = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
                $action = if ([string]::IsNullOrWhiteSpace($Arguments)) {
                    New-ScheduledTaskAction -Execute $FilePath
                } else {
                    New-ScheduledTaskAction -Execute $FilePath -Argument $Arguments
                }
                $principal = New-ScheduledTaskPrincipal -UserId $userName -LogonType Interactive -RunLevel Limited
                $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
                Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
                $created = $true
                Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
                $registered = $true
            } catch {
                $registered = $false
                if ($created) {
                    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
                    $created = $false
                }
            }
        }
        if (-not $registered) {
            $startTime = (Get-Date).AddMinutes(1).ToString('HH:mm')
            $taskRun = if ([string]::IsNullOrWhiteSpace($Arguments)) { "`"$FilePath`"" } else { "`"$FilePath`" $Arguments" }
            $null = schtasks /Create /TN "$taskName" /TR "$taskRun" /SC ONCE /ST "$startTime" /IT /F 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to create one-shot interactive scheduled task '$taskName' for Session 1+ launch."
            }
            $created = $true
            $null = schtasks /Run /TN "$taskName" 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to trigger one-shot interactive scheduled task '$taskName'."
            }
        }
        $confirmed = $false
        $lastResult = $null
        for ($i = 0; $i -lt 12; $i++) {
            Start-Sleep -Milliseconds 250
            if (Get-Command Get-ScheduledTaskInfo -ErrorAction SilentlyContinue) {
                $info = Get-ScheduledTaskInfo -TaskName $taskName -ErrorAction SilentlyContinue
                $taskObj = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
                if ($null -ne $info) {
                    $lastResult = [int]$info.LastTaskResult
                    # 267009 = SCHED_S_TASK_RUNNING; 0 = completed cleanly; 267011 = not yet run.
                    if ($lastResult -eq 0 -or $lastResult -eq 267009 -or ($null -ne $taskObj -and $taskObj.State -eq 'Running')) {
                        $confirmed = $true
                        break
                    }
                    if ($lastResult -ne 267011) {
                        throw "Interactive scheduled task '$taskName' failed to launch '$FilePath' (LastTaskResult=$lastResult)."
                    }
                }
            } else {
                $queryOut = (schtasks /Query /TN "$taskName" /V /FO LIST 2>&1) | Out-String
                if ($queryOut -match 'Status:\s+Running' -or $queryOut -match 'Last Result:\s+(0|267009)\b') {
                    $confirmed = $true
                    break
                }
                if ($queryOut -match 'Last Result:\s+(\d+)' -and $Matches[1] -ne '267011') {
                    throw "Interactive scheduled task '$taskName' failed to launch '$FilePath' (Last Result=$($Matches[1]))."
                }
            }
        }
        if (-not $confirmed) {
            throw "Timed out waiting for Task Scheduler to confirm interactive launch of '$FilePath' (LastTaskResult=$lastResult)."
        }
    } finally {
        if ($created) {
            if (Get-Command Unregister-ScheduledTask -ErrorAction SilentlyContinue) {
                Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
            } else {
                $null = schtasks /Delete /TN "$taskName" /F 2>&1
            }
        }
    }
}

function Ensure-Session1RunnerTask {
    $faberDir = Join-Path $env:USERPROFILE '.faber'
    $jobsDir = Join-Path $faberDir 's1-jobs'
    if (-not (Test-Path $faberDir)) { New-Item -ItemType Directory -Path $faberDir -Force | Out-Null }
    if (-not (Test-Path $jobsDir)) { New-Item -ItemType Directory -Path $jobsDir -Force | Out-Null }

    $runnerPath = Join-Path $faberDir 's1-runner.ps1'
    $agentPath = $PSCommandPath
    if ([string]::IsNullOrWhiteSpace($agentPath)) {
        $agentPath = Join-Path $faberDir 'faber-win-agent.ps1'
    }

    $runnerScript = @'
$ErrorActionPreference = 'Continue'
$faberDir = Join-Path $env:USERPROFILE '.faber'
$jobsDir = Join-Path $faberDir 's1-jobs'
$agentPath = Join-Path $faberDir 'faber-win-agent.ps1'

function Quote-WinArg {
    param([string]$Arg)
    if ($null -eq $Arg) { return '""' }
    if ($Arg -eq '' -or $Arg -match '[\s"]') {
        $escaped = $Arg -replace '(\\*)"', '$1$1\"'
        $escaped = $escaped -replace '(\\+)$', '$1$1'
        return '"' + $escaped + '"'
    }
    return $Arg
}

while ($true) {
    $pending = @(Get-ChildItem -Path $jobsDir -Directory -ErrorAction SilentlyContinue | Where-Object {
        (Test-Path (Join-Path $_.FullName 'request.json')) -and
        (-not (Test-Path (Join-Path $_.FullName 'done.ok')))
    } | Sort-Object CreationTimeUtc)

    if ($pending.Count -eq 0) {
        break
    }

    foreach ($job in $pending) {
        $lockPath = Join-Path $job.FullName 'running.lock'
        $lockStream = $null
        try {
            $lockStream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        } catch {
            continue
        }

        try {
            $reqRaw = [System.IO.File]::ReadAllText((Join-Path $job.FullName 'request.json'), [System.Text.Encoding]::UTF8)
            $req = $reqRaw | ConvertFrom-Json
            $argList = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $agentPath, '--no-session-bridge')
            foreach ($a in $req.args) {
                $argList += [string]$a
            }
            $argLine = ($argList | ForEach-Object { Quote-WinArg $_ }) -join ' '

            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = 'powershell.exe'
            $psi.Arguments = $argLine
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true

            $proc = New-Object System.Diagnostics.Process
            $proc.StartInfo = $psi
            [void]$proc.Start()

            $outMem = New-Object System.IO.MemoryStream
            $errMem = New-Object System.IO.MemoryStream
            $outTask = $proc.StandardOutput.BaseStream.CopyToAsync($outMem)
            $errTask = $proc.StandardError.BaseStream.CopyToAsync($errMem)
            $proc.WaitForExit()
            [System.Threading.Tasks.Task]::WaitAll(@($outTask, $errTask))

            [System.IO.File]::WriteAllBytes((Join-Path $job.FullName 'stdout.bin'), $outMem.ToArray())
            [System.IO.File]::WriteAllBytes((Join-Path $job.FullName 'stderr.bin'), $errMem.ToArray())
            [System.IO.File]::WriteAllText((Join-Path $job.FullName 'exitcode.txt'), [string]$proc.ExitCode, [System.Text.Encoding]::UTF8)
            [System.IO.File]::WriteAllText((Join-Path $job.FullName 'done.ok'), 'ok', [System.Text.Encoding]::UTF8)
        } catch {
            $errBytes = [System.Text.Encoding]::UTF8.GetBytes((([ordered]@{ ok = $false; error = $_.Exception.Message }) | ConvertTo-Json -Compress))
            [System.IO.File]::WriteAllBytes((Join-Path $job.FullName 'stdout.bin'), @())
            [System.IO.File]::WriteAllBytes((Join-Path $job.FullName 'stderr.bin'), $errBytes)
            [System.IO.File]::WriteAllText((Join-Path $job.FullName 'exitcode.txt'), '1', [System.Text.Encoding]::UTF8)
            [System.IO.File]::WriteAllText((Join-Path $job.FullName 'done.ok'), 'ok', [System.Text.Encoding]::UTF8)
        } finally {
            if ($lockStream) { $lockStream.Dispose() }
        }
    }
}
'@

    $existingRunner = ''
    if (Test-Path $runnerPath) {
        $existingRunner = [System.IO.File]::ReadAllText($runnerPath, [System.Text.Encoding]::UTF8)
    }
    if ($existingRunner -ne $runnerScript) {
        [System.IO.File]::WriteAllText($runnerPath, $runnerScript, (New-Object System.Text.UTF8Encoding($false)))
    }

    $taskName = 'FaberWinAgentSession1'
    $taskCheck = cmd /c "schtasks /Query /TN ""$taskName"" >nul 2>&1"
    $needsTask = ($LASTEXITCODE -ne 0)
    if (-not $needsTask) {
        $xmlCheck = schtasks /Query /TN "$taskName" /XML 2>$null
        if (-not ($xmlCheck -match 's1-runner\.ps1')) {
            $needsTask = $true
        }
    }
    if ($needsTask) {
        $userSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $escapedRunner = [System.Security.SecurityElement]::Escape($runnerPath)
        $taskXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.3" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <Principals>
    <Principal id="Author">
      <UserId>$userSid</UserId>
      <LogonType>InteractiveToken</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>false</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>true</Hidden>
    <ExecutionTimeLimit>PT5M</ExecutionTimeLimit>
  </Settings>
  <Triggers />
  <Actions Context="Author">
    <Exec>
      <Command>powershell.exe</Command>
      <Arguments>-WindowStyle Hidden -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$escapedRunner"</Arguments>
    </Exec>
  </Actions>
</Task>
"@
        $xmlPath = Join-Path $faberDir 's1-task.xml'
        [System.IO.File]::WriteAllText($xmlPath, $taskXml, [System.Text.Encoding]::Unicode)
        $null = schtasks /Create /TN "$taskName" /XML "$xmlPath" /F 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to register Session 1 Scheduled Task '$taskName'."
        }
    }
    return $jobsDir
}

function Invoke-Session1Bridge {
    param([string[]]$ForwardArgs)

    $jobsDir = Ensure-Session1RunnerTask
    $jobId = [Guid]::NewGuid().ToString('N')
    $jobDir = Join-Path $jobsDir $jobId
    New-Item -ItemType Directory -Path $jobDir -Force | Out-Null

    try {
        $reqJson = (@{ args = @($ForwardArgs) } | ConvertTo-Json -Compress)
        [System.IO.File]::WriteAllText((Join-Path $jobDir 'request.json'), $reqJson, (New-Object System.Text.UTF8Encoding($false)))

        $null = schtasks /Run /TN "FaberWinAgentSession1" 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to trigger Interactive Session 1 task 'FaberWinAgentSession1'."
        }

        $donePath = Join-Path $jobDir 'done.ok'
        $deadline = [DateTime]::UtcNow.AddSeconds(25)
        $lastRunKick = [DateTime]::UtcNow
        while (-not (Test-Path $donePath)) {
            if ([DateTime]::UtcNow -gt $deadline) {
                throw "Timed out waiting for Session 1 execution of 'faber-win-agent.ps1 $($ForwardArgs[0])'."
            }
            if (([DateTime]::UtcNow - $lastRunKick).TotalMilliseconds -ge 600 -and -not (Test-Path (Join-Path $jobDir 'running.lock'))) {
                $null = schtasks /Run /TN "FaberWinAgentSession1" 2>&1
                $lastRunKick = [DateTime]::UtcNow
            }
            Start-Sleep -Milliseconds 30
        }

        $stdoutPath = Join-Path $jobDir 'stdout.bin'
        $stderrPath = Join-Path $jobDir 'stderr.bin'
        $exitPath = Join-Path $jobDir 'exitcode.txt'

        if (Test-Path $stdoutPath) {
            $outBytes = [System.IO.File]::ReadAllBytes($stdoutPath)
            if ($outBytes.Length -gt 0) {
                $sOut = [Console]::OpenStandardOutput()
                $sOut.Write($outBytes, 0, $outBytes.Length)
                $sOut.Flush()
            }
        }
        if (Test-Path $stderrPath) {
            $errBytes = [System.IO.File]::ReadAllBytes($stderrPath)
            if ($errBytes.Length -gt 0) {
                $sErr = [Console]::OpenStandardError()
                $sErr.Write($errBytes, 0, $errBytes.Length)
                $sErr.Flush()
            }
        }
        $rc = 0
        if (Test-Path $exitPath) {
            $rcText = ([System.IO.File]::ReadAllText($exitPath, [System.Text.Encoding]::UTF8)).Trim()
            [void][int]::TryParse($rcText, [ref]$rc)
        }
        exit $rc
    } finally {
        Remove-Item -Path $jobDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# MARK: - Dispatch

$noSessionBridge = $false
$effectiveRawArgs = New-Object System.Collections.Generic.List[string]
if ($RawArgs) {
    foreach ($tok in $RawArgs) {
        if ($tok -eq '--no-session-bridge') {
            $noSessionBridge = $true
        } else {
            $effectiveRawArgs.Add($tok)
        }
    }
}
$RawArgs = $effectiveRawArgs.ToArray()

if (-not $RawArgs -or $RawArgs.Count -eq 0) {
    Fail-Agent "Missing command. Expected: health|logs|theme|open|launch|navigate|capture|ax-tree|tap|type|key|input|start|stop|version"
}

$cmd = $RawArgs[0].ToLowerInvariant()
$rest = @()
if ($RawArgs.Count -gt 1) {
    $rest = $RawArgs[1..($RawArgs.Count - 1)]
}

$session1Commands = @('capture', 'ax-tree', 'open', 'launch', 'navigate', 'tap', 'type', 'key', 'input', 'theme', 'foreground')
if (-not $noSessionBridge -and ($cmd -in $session1Commands)) {
    try {
        $currentSessionId = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
        if ($currentSessionId -eq 0) {
            if (Test-HasInteractiveDesktopSession) {
                Invoke-Session1Bridge -ForwardArgs $RawArgs
            } elseif ($cmd -in @('open', 'launch', 'navigate')) {
                Fail-Agent "Cannot launch GUI app from Session 0 because no interactive desktop session (Session 1+) is active (WinUI 3 / Microsoft.UI.Xaml.dll crashes with 0xc000027b in Session 0). Log into Windows desktop and retry."
            }
        }
    } catch {
        Fail-Agent $_.Exception.Message
    }
}

try {
    switch ($cmd) {
        { $_ -in @('--version', '-v', 'version') } {
            [Console]::Out.WriteLine("faber-win-agent $AgentVersion")
            exit 0
        }

        'logs' {
            try {
                $events = @(Get-WinEvent -LogName Application -MaxEvents 2000 -ErrorAction Stop)
            } catch {
                # An empty log is valid. Access and provider failures must surface.
                if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound,*') { exit 0 }
                throw
            }
            [array]::Reverse($events)
            foreach ($event in $events) {
                $msg = ([string]$event.Message -replace '[\r\n]+', ' ')
                if ($msg.Length -gt 4096) { $msg = $msg.Substring(0, 4096) }
                [Console]::Out.WriteLine(('{0:o} #{1} {2} {3} {4}' -f $event.TimeCreated.ToUniversalTime(), $event.RecordId, $event.LevelDisplayName, $event.ProviderName, $msg))
            }
            exit 0
        }

        'foreground' {
            Ensure-NativeBridge
            $fg = [FaberWinAgent.NativeBridge]::GetForegroundWindowInfo()
            Write-JsonOut ([ordered]@{
                ok                    = $true
                foregroundApp         = $fg['foregroundApp']
                foregroundWindowTitle = $fg['foregroundWindowTitle']
            })
            exit 0
        }

        'health' {
            Ensure-NativeBridge
            $osVer = [System.Environment]::OSVersion.VersionString
            $arch = if ($env:PROCESSOR_ARCHITECTURE) { $env:PROCESSOR_ARCHITECTURE } else { [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() }
            $dpi = [FaberWinAgent.NativeBridge]::GetDpiScale()
            $theme = Get-CurrentTheme
            $dotnetVer = [System.Environment]::Version.ToString()
            $psVer = $PSVersionTable.PSVersion.ToString()
            $fg = [FaberWinAgent.NativeBridge]::GetForegroundWindowInfo()
            Write-JsonOut ([ordered]@{
                ok                    = $true
                agentVersion          = $AgentVersion
                osVersion             = $osVer
                arch                  = $arch
                dpiScale              = $dpi
                theme                 = $theme
                dotnetVersion         = $dotnetVer
                powershellVersion     = $psVer
                hostname              = $env:COMPUTERNAME
                foregroundApp         = $fg['foregroundApp']
                foregroundWindowTitle = $fg['foregroundWindowTitle']
            })
            exit 0
        }

        'theme' {
            $parsed = Parse-Options $rest
            $mode = if ($parsed.Options.ContainsKey('mode')) { [string]$parsed.Options['mode'] } elseif ($parsed.Positional.Count -gt 0) { $parsed.Positional[0] } else { '' }
            $mode = $mode.Trim().ToLowerInvariant()
            if ($mode -notin @('light', 'dark')) {
                Fail-Agent "Invalid theme '$mode'. Expected 'light' or 'dark'."
            }
            $regPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
            if (-not (Test-Path $regPath)) {
                New-Item -Path $regPath -Force | Out-Null
            }
            $value = if ($mode -eq 'light') { 1 } else { 0 }
            Set-ItemProperty -Path $regPath -Name 'AppsUseLightTheme' -Value $value -Type DWord
            Set-ItemProperty -Path $regPath -Name 'SystemUsesLightTheme' -Value $value -Type DWord
            Ensure-NativeBridge
            [FaberWinAgent.NativeBridge]::BroadcastThemeChange()
            Write-JsonOut ([ordered]@{
                ok    = $true
                theme = $mode
            })
            exit 0
        }

        { $_ -in @('open', 'launch', 'navigate') } {
            $parsed = Parse-Options $rest
            $target = if ($parsed.Options.ContainsKey('exe')) {
                [string]$parsed.Options['exe']
            } elseif ($parsed.Options.ContainsKey('app-id')) {
                'shell:AppsFolder\' + [string]$parsed.Options['app-id']
            } elseif ($parsed.Options.ContainsKey('url')) {
                [string]$parsed.Options['url']
            } elseif ($parsed.Positional.Count -gt 0) {
                $parsed.Positional[0]
            } else {
                ''
            }
            if ([string]::IsNullOrWhiteSpace($target)) {
                Fail-Agent "Missing target URI or executable for '$cmd'."
            }
            $fixtureVal = if ($parsed.Options.ContainsKey('fixture') -and -not [string]::IsNullOrWhiteSpace([string]$parsed.Options['fixture'])) {
                [string]$parsed.Options['fixture']
            } else {
                $null
            }
            if ($fixtureVal -and $target -match '^[A-Za-z][A-Za-z0-9+.-]*://') {
                $fragSplit = $target -split '#', 2
                $mainPart = $fragSplit[0]
                $fragPart = if ($fragSplit.Count -gt 1) { '#' + $fragSplit[1] } else { '' }
                $querySplit = $mainPart -split '\?', 2
                $basePart = $querySplit[0]
                $pairs = New-Object System.Collections.Generic.List[string]
                $replaced = $false
                $encodedFixture = 'fixture=' + [System.Uri]::EscapeDataString($fixtureVal)
                if ($querySplit.Count -gt 1 -and -not [string]::IsNullOrEmpty($querySplit[1])) {
                    foreach ($p in ($querySplit[1] -split '&')) {
                        if ([string]::IsNullOrEmpty($p)) { continue }
                        $k = ($p -split '=', 2)[0]
                        if ([System.Uri]::UnescapeDataString($k).ToLowerInvariant() -eq 'fixture') {
                            if (-not $replaced) {
                                $pairs.Add($encodedFixture)
                                $replaced = $true
                            }
                        } else {
                            $pairs.Add($p)
                        }
                    }
                }
                if (-not $replaced) {
                    $pairs.Add($encodedFixture)
                }
                $target = $basePart + '?' + ($pairs -join '&') + $fragPart
            }
            $launchArgs = if ($parsed.Options.ContainsKey('args')) { [string]$parsed.Options['args'] } else { '' }
            $currentSessionId = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
            try {
                if ($currentSessionId -eq 0 -and (Test-IsGuiLaunchTarget $target)) {
                    if ($target -like 'shell:AppsFolder\*') {
                        Start-ProcessInInteractiveSession -FilePath 'explorer.exe' -Arguments $target
                    } else {
                        Start-ProcessInInteractiveSession -FilePath $target -Arguments $launchArgs
                    }
                } elseif ($target -match '^[A-Za-z][A-Za-z0-9+.-]*://') {
                    Start-Process -FilePath $target -ErrorAction Stop
                } elseif ($target -like 'shell:AppsFolder\*') {
                    Start-Process -FilePath 'explorer.exe' -ArgumentList $target -ErrorAction Stop
                } else {
                    if (-not [string]::IsNullOrWhiteSpace($launchArgs)) {
                        Start-Process -FilePath $target -ArgumentList $launchArgs -ErrorAction Stop
                    } else {
                        Start-Process -FilePath $target -ErrorAction Stop
                    }
                }
            } catch {
                Fail-Agent "Failed to $cmd '$target': $($_.Exception.Message)" 1
            }
            Write-JsonOut ([ordered]@{
                ok      = $true
                action  = $cmd
                target  = $target
                fixture = $fixtureVal
            })
            exit 0
        }

        'capture' {
            $parsed = Parse-Options $rest
            Ensure-NativeBridge
            $procName = if ($parsed.Options.ContainsKey('process')) { [string]$parsed.Options['process'] } else { $null }
            $titleSub = if ($parsed.Options.ContainsKey('title')) { [string]$parsed.Options['title'] } else { $null }
            $pngBytes = [FaberWinAgent.NativeBridge]::CapturePng($procName, $titleSub)

            if ($parsed.Options.ContainsKey('out')) {
                $outPath = [string]$parsed.Options['out']
                $parent = Split-Path -Path $outPath -Parent
                if ($parent -and -not (Test-Path $parent)) {
                    New-Item -ItemType Directory -Path $parent -Force | Out-Null
                }
                [System.IO.File]::WriteAllBytes($outPath, $pngBytes)
                Write-JsonOut ([ordered]@{
                    ok         = $true
                    outputPath = $outPath
                    bytes      = $pngBytes.Length
                })
            } elseif ($parsed.Options.ContainsKey('base64')) {
                [Console]::Out.WriteLine([Convert]::ToBase64String($pngBytes))
            } else {
                # Raw binary PNG to stdout
                $stdoutStream = [Console]::OpenStandardOutput()
                $stdoutStream.Write($pngBytes, 0, $pngBytes.Length)
                $stdoutStream.Flush()
            }
            exit 0
        }

        'ax-tree' {
            $parsed = Parse-Options $rest
            Ensure-NativeBridge
            $procName = if ($parsed.Options.ContainsKey('process')) {
                [string]$parsed.Options['process']
            } elseif ($parsed.Options.ContainsKey('app')) {
                [string]$parsed.Options['app']
            } else {
                $null
            }
            $titleSub = if ($parsed.Options.ContainsKey('title')) { [string]$parsed.Options['title'] } else { $null }
            $maxDepth = if ($parsed.Options.ContainsKey('max-depth')) { [int]$parsed.Options['max-depth'] } else { 8 }
            $tree = [FaberWinAgent.NativeBridge]::BuildAxTree($procName, $titleSub, $maxDepth)
            Write-JsonOut $tree
            exit 0
        }

        'tap' {
            $parsed = Parse-Options $rest
            Ensure-NativeBridge
            $procName = if ($parsed.Options.ContainsKey('process')) { [string]$parsed.Options['process'] } else { $null }
            $titleSub = if ($parsed.Options.ContainsKey('title')) { [string]$parsed.Options['title'] } else { $null }
            $target = if ($parsed.Options.ContainsKey('target')) {
                [string]$parsed.Options['target']
            } elseif ($parsed.Options.ContainsKey('automation-id')) {
                [string]$parsed.Options['automation-id']
            } elseif ($parsed.Positional.Count -gt 0) {
                $parsed.Positional[0]
            } else {
                $null
            }

            if ($target -and $target -match '^\s*(-?\d+)\s*,\s*(-?\d+)\s*$') {
                $cx = [int]$Matches[1]
                $cy = [int]$Matches[2]
                [FaberWinAgent.NativeBridge]::ClickAt($cx, $cy)
                Write-JsonOut ([ordered]@{ ok = $true; action = 'tap'; method = 'coords'; x = $cx; y = $cy })
            } elseif ($target) {
                $method = [FaberWinAgent.NativeBridge]::InvokeTarget($target, $procName, $titleSub)
                Write-JsonOut ([ordered]@{ ok = $true; action = 'tap'; target = $target; method = $method })
            } elseif ($parsed.Options.ContainsKey('x') -and $parsed.Options.ContainsKey('y')) {
                $cx = [int]$parsed.Options['x']
                $cy = [int]$parsed.Options['y']
                [FaberWinAgent.NativeBridge]::ClickAt($cx, $cy)
                Write-JsonOut ([ordered]@{ ok = $true; action = 'tap'; method = 'coords'; x = $cx; y = $cy })
            } else {
                Fail-Agent "tap requires --target <automationId|name|x,y> or --x <n> --y <n>."
            }
            exit 0
        }

        'type' {
            $parsed = Parse-Options $rest
            Ensure-NativeBridge
            $procName = if ($parsed.Options.ContainsKey('process')) { [string]$parsed.Options['process'] } else { $null }
            $titleSub = if ($parsed.Options.ContainsKey('title')) { [string]$parsed.Options['title'] } else { $null }
            $target = if ($parsed.Options.ContainsKey('target')) {
                [string]$parsed.Options['target']
            } elseif ($parsed.Options.ContainsKey('automation-id')) {
                [string]$parsed.Options['automation-id']
            } else {
                $null
            }
            $text = if ($parsed.Options.ContainsKey('text')) {
                [string]$parsed.Options['text']
            } elseif ($parsed.Positional.Count -gt 0) {
                $parsed.Positional[0]
            } else {
                $null
            }
            if ($null -eq $text) {
                Fail-Agent "type requires --text <str>."
            }
            $method = [FaberWinAgent.NativeBridge]::TypeIntoTarget($target, $text, $procName, $titleSub)
            Write-JsonOut ([ordered]@{ ok = $true; action = 'type'; target = $target; method = $method; length = $text.Length })
            exit 0
        }

        'key' {
            $parsed = Parse-Options $rest
            Ensure-NativeBridge
            $keyName = if ($parsed.Options.ContainsKey('name')) { [string]$parsed.Options['name'] } elseif ($parsed.Positional.Count -gt 0) { $parsed.Positional[0] } else { '' }
            if ([string]::IsNullOrWhiteSpace($keyName)) {
                Fail-Agent "key requires --name <key>."
            }
            [FaberWinAgent.NativeBridge]::SendVirtualKey($keyName)
            Write-JsonOut ([ordered]@{ ok = $true; action = 'key'; name = $keyName })
            exit 0
        }

        'input' {
            if ($rest.Count -eq 0) { Fail-Agent "input requires a sub-action: click|type|key|drag|resize." }
            $sub = $rest[0].ToLowerInvariant()
            $subRest = if ($rest.Count -gt 1) { $rest[1..($rest.Count - 1)] } else { @() }
            $parsed = Parse-Options $subRest
            Ensure-NativeBridge
            switch ($sub) {
                'click' {
                    $procName = if ($parsed.Options.ContainsKey('process')) { [string]$parsed.Options['process'] } else { $null }
                    $titleSub = if ($parsed.Options.ContainsKey('title')) { [string]$parsed.Options['title'] } else { $null }
                    $target = if ($parsed.Options.ContainsKey('automation-id')) { [string]$parsed.Options['automation-id'] } elseif ($parsed.Options.ContainsKey('target')) { [string]$parsed.Options['target'] } else { $null }
                    if ($target) {
                        $method = [FaberWinAgent.NativeBridge]::InvokeTarget($target, $procName, $titleSub)
                        Write-JsonOut ([ordered]@{ ok = $true; action = 'click'; target = $target; method = $method })
                    } elseif ($parsed.Options.ContainsKey('x') -and $parsed.Options.ContainsKey('y')) {
                        $cx = [int]$parsed.Options['x']
                        $cy = [int]$parsed.Options['y']
                        [FaberWinAgent.NativeBridge]::ClickAt($cx, $cy)
                        Write-JsonOut ([ordered]@{ ok = $true; action = 'click'; x = $cx; y = $cy })
                    } else {
                        Fail-Agent "input click requires --automation-id/--target or --x/--y."
                    }
                }
                'type' {
                    $procName = if ($parsed.Options.ContainsKey('process')) { [string]$parsed.Options['process'] } else { $null }
                    $titleSub = if ($parsed.Options.ContainsKey('title')) { [string]$parsed.Options['title'] } else { $null }
                    $target = if ($parsed.Options.ContainsKey('automation-id')) { [string]$parsed.Options['automation-id'] } elseif ($parsed.Options.ContainsKey('target')) { [string]$parsed.Options['target'] } else { $null }
                    $text = if ($parsed.Options.ContainsKey('text')) { [string]$parsed.Options['text'] } else { '' }
                    $method = [FaberWinAgent.NativeBridge]::TypeIntoTarget($target, $text, $procName, $titleSub)
                    Write-JsonOut ([ordered]@{ ok = $true; action = 'type'; target = $target; method = $method })
                }
                'key' {
                    $name = if ($parsed.Options.ContainsKey('name')) { [string]$parsed.Options['name'] } else { '' }
                    [FaberWinAgent.NativeBridge]::SendVirtualKey($name)
                    Write-JsonOut ([ordered]@{ ok = $true; action = 'key'; name = $name })
                }
                'drag' {
                    $x1 = [int]$parsed.Options['x1']
                    $y1 = [int]$parsed.Options['y1']
                    $x2 = [int]$parsed.Options['x2']
                    $y2 = [int]$parsed.Options['y2']
                    $dur = if ($parsed.Options.ContainsKey('duration-ms')) { [int]$parsed.Options['duration-ms'] } else { 250 }
                    [FaberWinAgent.NativeBridge]::Drag($x1, $y1, $x2, $y2, $dur)
                    Write-JsonOut ([ordered]@{ ok = $true; action = 'drag'; x1 = $x1; y1 = $y1; x2 = $x2; y2 = $y2; durationMs = $dur })
                }
                'resize' {
                    $procName = if ($parsed.Options.ContainsKey('process')) { [string]$parsed.Options['process'] } else { $null }
                    $titleSub = if ($parsed.Options.ContainsKey('title')) { [string]$parsed.Options['title'] } else { $null }
                    $w = [int]$parsed.Options['width']
                    $h = [int]$parsed.Options['height']
                    [FaberWinAgent.NativeBridge]::ResizeWindow($procName, $titleSub, $w, $h)
                    Write-JsonOut ([ordered]@{ ok = $true; action = 'resize'; width = $w; height = $h })
                }
                default {
                    Fail-Agent "Unknown input sub-action '$sub'."
                }
            }
            exit 0
        }

        'start' {
            $parsed = Parse-Options $rest
            Ensure-NativeBridge
            $sessionId = if ($parsed.Options.ContainsKey('session')) { [string]$parsed.Options['session'] } else { 'windows-session' }
            $dpi = [FaberWinAgent.NativeBridge]::GetDpiScale()
            $fg = [FaberWinAgent.NativeBridge]::GetForegroundWindowInfo()
            Write-JsonOut ([ordered]@{
                ok                    = $true
                action                = 'start'
                session               = $sessionId
                agentVersion          = $AgentVersion
                dpiScale              = $dpi
                theme                 = Get-CurrentTheme
                foregroundApp         = $fg['foregroundApp']
                foregroundWindowTitle = $fg['foregroundWindowTitle']
            })
            exit 0
        }

        'stop' {
            $parsed = Parse-Options $rest
            $sessionId = if ($parsed.Options.ContainsKey('session')) { [string]$parsed.Options['session'] } else { 'windows-session' }
            Write-JsonOut ([ordered]@{
                ok      = $true
                action  = 'stop'
                session = $sessionId
            })
            exit 0
        }

        'serve' {
            # Persistent JSON-RPC 2.0 worker: compiles NativeBridge once and serves stdio or named pipe.
            $parsed = Parse-Options $rest
            Ensure-NativeBridge
            $requestsServed = 0

            $dispatchRpcLine = {
                param([string]$Line)
                try {
                    $req = $Line | ConvertFrom-Json -ErrorAction Stop
                } catch {
                    return @{
                        json = (([ordered]@{ jsonrpc = '2.0'; id = $null; error = [ordered]@{ code = -32700; message = 'Parse error'; errorCode = 'PROTOCOL_ERROR' } }) | ConvertTo-Json -Depth 16 -Compress)
                        stop = $false
                    }
                }
                $id = $req.id
                $method = ([string]$req.method).Trim().ToLowerInvariant()
                $params = $req.params
                $script:requestsServed++
                try {
                    switch ($method) {
                        'ping' {
                            $res = [ordered]@{ ok = $true; pong = $true; agentVersion = $AgentVersion; serveProtocol = 'json-rpc-2.0'; requestsServed = $script:requestsServed }
                        }
                        'foreground' {
                            $fg = [FaberWinAgent.NativeBridge]::GetForegroundWindowInfo()
                            $res = [ordered]@{
                                ok                    = $true
                                foregroundApp         = $fg['foregroundApp']
                                foregroundWindowTitle = $fg['foregroundWindowTitle']
                            }
                        }
                        'health' {
                            $fg = [FaberWinAgent.NativeBridge]::GetForegroundWindowInfo()
                            $res = [ordered]@{
                                ok = $true; agentVersion = $AgentVersion; serveProtocol = 'json-rpc-2.0'
                                osVersion = [System.Environment]::OSVersion.VersionString
                                arch = if ($env:PROCESSOR_ARCHITECTURE) { $env:PROCESSOR_ARCHITECTURE } else { 'UNKNOWN' }
                                dpiScale = [FaberWinAgent.NativeBridge]::GetDpiScale()
                                theme = Get-CurrentTheme
                                dotnetVersion = [System.Environment]::Version.ToString()
                                powershellVersion = $PSVersionTable.PSVersion.ToString()
                                hostname = $env:COMPUTERNAME
                                foregroundApp = $fg['foregroundApp']
                                foregroundWindowTitle = $fg['foregroundWindowTitle']
                                requestsServed = $script:requestsServed
                            }
                        }
                        'capture' {
                            $pName = if ($params -and $params.process) { [string]$params.process } else { $null }
                            $tSub = if ($params -and $params.title) { [string]$params.title } else { $null }
                            $bytes = [FaberWinAgent.NativeBridge]::CapturePng($pName, $tSub)
                            $res = [ordered]@{ ok = $true; format = 'png'; bytes = $bytes.Length; base64 = [Convert]::ToBase64String($bytes) }
                        }
                        'ax-tree' {
                            $pName = if ($params -and $params.process) {
                                [string]$params.process
                            } elseif ($params -and $params.app) {
                                [string]$params.app
                            } else {
                                $null
                            }
                            $tSub = if ($params -and $params.title) { [string]$params.title } else { $null }
                            $depth = if ($params -and $params.maxDepth) { [int]$params.maxDepth } else { 8 }
                            $res = [FaberWinAgent.NativeBridge]::BuildAxTree($pName, $tSub, $depth)
                        }
                        { $_ -in @('tap', 'click') } {
                            $pName = if ($params -and $params.process) { [string]$params.process } else { $null }
                            $tSub = if ($params -and $params.title) { [string]$params.title } else { $null }
                            $target = if ($params -and $params.target) { [string]$params.target } elseif ($params -and $params.automationId) { [string]$params.automationId } else { $null }
                            if ($target -and $target -match '^\s*(-?\d+)\s*,\s*(-?\d+)\s*$') {
                                $cx = [int]$Matches[1]; $cy = [int]$Matches[2]
                                [FaberWinAgent.NativeBridge]::ClickAt($cx, $cy)
                                $res = [ordered]@{ ok = $true; action = 'tap'; method = 'coords'; x = $cx; y = $cy }
                            } elseif ($target) {
                                $m = [FaberWinAgent.NativeBridge]::InvokeTarget($target, $pName, $tSub)
                                $res = [ordered]@{ ok = $true; action = 'tap'; target = $target; method = $m }
                            } elseif ($params -and $null -ne $params.x -and $null -ne $params.y) {
                                $cx = [int]$params.x; $cy = [int]$params.y
                                [FaberWinAgent.NativeBridge]::ClickAt($cx, $cy)
                                $res = [ordered]@{ ok = $true; action = 'tap'; method = 'coords'; x = $cx; y = $cy }
                            } else {
                                throw "tap requires target or x/y."
                            }
                        }
                        'type' {
                            if (-not $params -or $null -eq $params.text) { throw "type requires text." }
                            $pName = if ($params.process) { [string]$params.process } else { $null }
                            $tSub = if ($params.title) { [string]$params.title } else { $null }
                            $target = if ($params.target) { [string]$params.target } elseif ($params.automationId) { [string]$params.automationId } else { $null }
                            $m = [FaberWinAgent.NativeBridge]::TypeIntoTarget($target, [string]$params.text, $pName, $tSub)
                            $res = [ordered]@{ ok = $true; action = 'type'; method = $m }
                        }
                        'key' {
                            if (-not $params -or -not $params.name) { throw "key requires name." }
                            [FaberWinAgent.NativeBridge]::SendVirtualKey([string]$params.name)
                            $res = [ordered]@{ ok = $true; action = 'key'; name = [string]$params.name }
                        }
                        'theme' {
                            $mode = if ($params -and $params.mode) { ([string]$params.mode).Trim().ToLowerInvariant() } else { '' }
                            if ($mode -notin @('light', 'dark')) { throw "Invalid theme '$mode'." }
                            $regPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
                            if (-not (Test-Path $regPath)) { New-Item -Path $regPath -Force | Out-Null }
                            $value = if ($mode -eq 'light') { 1 } else { 0 }
                            Set-ItemProperty -Path $regPath -Name 'AppsUseLightTheme' -Value $value -Type DWord
                            Set-ItemProperty -Path $regPath -Name 'SystemUsesLightTheme' -Value $value -Type DWord
                            [FaberWinAgent.NativeBridge]::BroadcastThemeChange()
                            $res = [ordered]@{ ok = $true; theme = $mode }
                        }
                        'shutdown' {
                            return @{
                                json = (([ordered]@{ jsonrpc = '2.0'; id = $id; result = [ordered]@{ ok = $true; shuttingDown = $true } }) | ConvertTo-Json -Depth 16 -Compress)
                                stop = $true
                            }
                        }
                        default {
                            return @{
                                json = (([ordered]@{ jsonrpc = '2.0'; id = $id; error = [ordered]@{ code = -32601; message = "Unknown method '$method'"; errorCode = 'PROTOCOL_ERROR' } }) | ConvertTo-Json -Depth 16 -Compress)
                                stop = $false
                            }
                        }
                    }
                    return @{
                        json = (([ordered]@{ jsonrpc = '2.0'; id = $id; result = $res }) | ConvertTo-Json -Depth 64 -Compress)
                        stop = $false
                    }
                } catch {
                    return @{
                        json = (([ordered]@{ jsonrpc = '2.0'; id = $id; error = [ordered]@{ code = -32002; message = $_.Exception.Message; errorCode = 'GUEST_ERROR' } }) | ConvertTo-Json -Depth 16 -Compress)
                        stop = $false
                    }
                }
            }

            if ($parsed.Options.ContainsKey('pipe')) {
                $rawPipe = [string]$parsed.Options['pipe']
                $pipeName = if ($rawPipe -like '\\.\pipe\*') { $rawPipe.Substring(9) } else { $rawPipe }
                if ([string]::IsNullOrWhiteSpace($pipeName) -or $pipeName.Contains('..') -or -not ($pipeName -match '^[A-Za-z0-9._-]+$')) {
                    Fail-Agent "Invalid named pipe name '$rawPipe'."
                }
                while ($true) {
                    $pipe = New-Object System.IO.Pipes.NamedPipeServerStream($pipeName, [System.IO.Pipes.PipeDirection]::InOut, 1, [System.IO.Pipes.PipeTransmissionMode]::Byte, [System.IO.Pipes.PipeOptions]::CurrentUserOnly)
                    try {
                        $pipe.WaitForConnection()
                        $reader = New-Object System.IO.StreamReader($pipe, [System.Text.Encoding]::UTF8, $false, 65536, $true)
                        $writer = New-Object System.IO.StreamWriter($pipe, (New-Object System.Text.UTF8Encoding($false)), 65536, $true)
                        $writer.AutoFlush = $true
                        $stopServer = $false
                        while ($null -ne ($line = $reader.ReadLine())) {
                            if ([string]::IsNullOrWhiteSpace($line)) { continue }
                            $out = & $dispatchRpcLine $line
                            $writer.WriteLine($out.json)
                            if ($out.stop) { $stopServer = $true; break }
                        }
                        if ($stopServer) { break }
                    } finally {
                        $pipe.Dispose()
                    }
                }
                exit 0
            }

            while ($null -ne ($line = [Console]::In.ReadLine())) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                $out = & $dispatchRpcLine $line
                [Console]::Out.WriteLine($out.json)
                if ($out.stop) { break }
            }
            exit 0
        }

        default {
            Fail-Agent "Unknown command '$cmd'."
        }
    }
} catch {
    Fail-Agent $_.Exception.Message
}
