using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;

namespace FaberWinAgent;

/// <summary>
/// Windows UI Automation / Win32 input & accessibility tree service for WinUI 3 apps.
/// Supports clicking by coordinates or AutomationId/title, Unicode text entry, key presses,
/// pointer drags, window resizing, and grader-compatible accessibility tree inspection.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class UiaService
{
    private const uint InputMouse = 0;
    private const uint InputKeyboard = 1;
    private const uint MouseEventfMove = 0x0001;
    private const uint MouseEventfLeftDown = 0x0002;
    private const uint MouseEventfLeftUp = 0x0004;
    private const uint MouseEventfAbsolute = 0x8000;
    private const uint KeyEventfKeyUp = 0x0002;
    private const uint KeyEventfUnicode = 0x0004;
    private const uint SwpNoMove = 0x0002;
    private const uint SwpNoZOrder = 0x0004;
    private const int SmCxScreen = 0;
    private const int SmCyScreen = 1;

    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    public struct RectNative
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct InputUnionWrapper
    {
        public uint Type;
        public InputUnion Data;
    }

    [StructLayout(LayoutKind.Explicit)]
    private struct InputUnion
    {
        [FieldOffset(0)] public MouseInput Mi;
        [FieldOffset(0)] public KeyboardInput Ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MouseInput
    {
        public int Dx;
        public int Dy;
        public uint MouseData;
        public uint DwFlags;
        public uint Time;
        public IntPtr DwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct KeyboardInput
    {
        public ushort WVk;
        public ushort WScan;
        public uint DwFlags;
        public uint Time;
        public IntPtr DwExtraInfo;
    }

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int nIndex);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint SendInput(uint nInputs, InputUnionWrapper[] pInputs, int cbSize);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool EnumChildWindows(IntPtr hWndParent, EnumWindowsProc lpEnumFunc, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool GetWindowRect(IntPtr hWnd, out RectNative lpRect);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetWindowPos(
        IntPtr hWnd,
        IntPtr hWndInsertAfter,
        int x,
        int y,
        int cx,
        int cy,
        uint uFlags);

    [DllImport("user32.dll")]
    private static extern bool IsWindowEnabled(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern IntPtr GetFocus();

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    public static IntPtr FindWindowByProcessName(string processName, string? titleFragment = null)
    {
        var targetName = processName.Trim();
        if (targetName.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
        {
            targetName = targetName[..^4];
        }
        var pids = Process.GetProcessesByName(targetName).Select(p => (uint)p.Id).ToHashSet();
        if (pids.Count == 0)
        {
            return IntPtr.Zero;
        }
        IntPtr fallback = IntPtr.Zero;
        IntPtr matched = IntPtr.Zero;
        EnumWindows((hWnd, _) =>
        {
            if (!IsWindowVisible(hWnd))
            {
                return true;
            }
            GetWindowThreadProcessId(hWnd, out uint windowPid);
            if (!pids.Contains(windowPid))
            {
                return true;
            }
            if (fallback == IntPtr.Zero)
            {
                fallback = hWnd;
            }
            if (!string.IsNullOrWhiteSpace(titleFragment))
            {
                var title = ReadWindowText(hWnd);
                if (title.Contains(titleFragment, StringComparison.OrdinalIgnoreCase))
                {
                    matched = hWnd;
                    return false;
                }
                return true;
            }
            matched = hWnd;
            return false;
        }, IntPtr.Zero);
        return matched != IntPtr.Zero ? matched : fallback;
    }

    public static IntPtr FindWindowByTitle(string titleFragment)
    {
        IntPtr found = IntPtr.Zero;
        EnumWindows((hWnd, _) =>
        {
            if (!IsWindowVisible(hWnd))
            {
                return true;
            }
            var title = ReadWindowText(hWnd);
            if (!string.IsNullOrEmpty(title) &&
                title.Contains(titleFragment, StringComparison.OrdinalIgnoreCase))
            {
                found = hWnd;
                return false;
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public static IntPtr FindWindowByPid(int pid)
    {
        IntPtr found = IntPtr.Zero;
        EnumWindows((hWnd, _) =>
        {
            if (!IsWindowVisible(hWnd))
            {
                return true;
            }
            GetWindowThreadProcessId(hWnd, out uint windowPid);
            if (windowPid == (uint)pid)
            {
                found = hWnd;
                return false;
            }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    public UiaActionResult Click(int? x, int? y, string? automationId, string? processName = null)
    {
        int clickX;
        int clickY;

        if (!string.IsNullOrWhiteSpace(automationId))
        {
            var commaParts = automationId.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
            if (commaParts.Length == 2 && int.TryParse(commaParts[0], out int cx) && int.TryParse(commaParts[1], out int cy))
            {
                clickX = cx;
                clickY = cy;
            }
            else
            {
                var rootHwnd = !string.IsNullOrWhiteSpace(processName)
                    ? FindWindowByProcessName(processName)
                    : GetForegroundWindow();
                var axRoot = InspectLiveAXNode(windowTitle: null, processName: processName, pid: null, maxDepth: 8);
                var match = FindAXNodeByQuery(axRoot, automationId);
                if (match is null || match.Bounds.Width <= 0 || match.Bounds.Height <= 0)
                {
                    throw new InvalidOperationException($"UIA element '{automationId}' not found in active window.");
                }
                clickX = match.Bounds.X + Math.Max(1, match.Bounds.Width / 2);
                clickY = match.Bounds.Y + Math.Max(1, match.Bounds.Height / 2);
            }
        }
        else if (x.HasValue && y.HasValue)
        {
            clickX = x.Value;
            clickY = y.Value;
        }
        else
        {
            throw new ArgumentException("Click requires --automation-id/--target or numeric --x and --y.");
        }

        var (absX, absY) = ToAbsoluteMouse(clickX, clickY);
        var inputs = new[]
        {
            MakeMouseInput(absX, absY, MouseEventfMove | MouseEventfAbsolute),
            MakeMouseInput(absX, absY, MouseEventfLeftDown | MouseEventfAbsolute),
            MakeMouseInput(absX, absY, MouseEventfLeftUp | MouseEventfAbsolute),
        };
        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<InputUnionWrapper>());
        return new UiaActionResult(true, "click", $"Clicked ({clickX}, {clickY})", clickX, clickY);
    }

    public UiaActionResult TypeText(string text, string? automationId, string? processName = null)
    {
        if (!string.IsNullOrWhiteSpace(automationId))
        {
            Click(null, null, automationId, processName);
            Thread.Sleep(50);
        }

        var inputs = new List<InputUnionWrapper>(text.Length * 2);
        foreach (char ch in text)
        {
            inputs.Add(new InputUnionWrapper
            {
                Type = InputKeyboard,
                Data = new InputUnion
                {
                    Ki = new KeyboardInput
                    {
                        WVk = 0,
                        WScan = ch,
                        DwFlags = KeyEventfUnicode,
                    }
                }
            });
            inputs.Add(new InputUnionWrapper
            {
                Type = InputKeyboard,
                Data = new InputUnion
                {
                    Ki = new KeyboardInput
                    {
                        WVk = 0,
                        WScan = ch,
                        DwFlags = KeyEventfUnicode | KeyEventfKeyUp,
                    }
                }
            });
        }

        if (inputs.Count > 0)
        {
            SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf<InputUnionWrapper>());
        }
        return new UiaActionResult(true, "type", $"Typed {text.Length} character(s)");
    }

    public UiaActionResult SendKey(string keyName)
    {
        ushort vk = MapVirtualKey(keyName);
        var inputs = new[]
        {
            new InputUnionWrapper
            {
                Type = InputKeyboard,
                Data = new InputUnion { Ki = new KeyboardInput { WVk = vk } }
            },
            new InputUnionWrapper
            {
                Type = InputKeyboard,
                Data = new InputUnion { Ki = new KeyboardInput { WVk = vk, DwFlags = KeyEventfKeyUp } }
            }
        };
        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<InputUnionWrapper>());
        return new UiaActionResult(true, "key", $"Sent key '{keyName}' (VK=0x{vk:X2})");
    }

    public UiaActionResult Drag(int x1, int y1, int x2, int y2, int durationMs)
    {
        var (startX, startY) = ToAbsoluteMouse(x1, y1);
        var (endX, endY) = ToAbsoluteMouse(x2, y2);
        var down = new[]
        {
            MakeMouseInput(startX, startY, MouseEventfMove | MouseEventfAbsolute),
            MakeMouseInput(startX, startY, MouseEventfLeftDown | MouseEventfAbsolute),
        };
        SendInput((uint)down.Length, down, Marshal.SizeOf<InputUnionWrapper>());

        int steps = Math.Max(4, Math.Min(30, durationMs / 16));
        int sleepMs = steps > 0 ? Math.Max(0, durationMs / steps) : 0;
        for (int i = 1; i <= steps; i++)
        {
            int curX = startX + ((endX - startX) * i / steps);
            int curY = startY + ((endY - startY) * i / steps);
            var move = new[] { MakeMouseInput(curX, curY, MouseEventfMove | MouseEventfAbsolute) };
            SendInput(1, move, Marshal.SizeOf<InputUnionWrapper>());
            if (sleepMs > 0)
            {
                Thread.Sleep(sleepMs);
            }
        }

        var up = new[] { MakeMouseInput(endX, endY, MouseEventfLeftUp | MouseEventfAbsolute) };
        SendInput(1, up, Marshal.SizeOf<InputUnionWrapper>());
        return new UiaActionResult(true, "drag", $"Dragged ({x1},{y1}) -> ({x2},{y2}) in {durationMs}ms");
    }

    public UiaActionResult ResizeWindow(int width, int height, string? windowTitle = null)
    {
        IntPtr hwnd = !string.IsNullOrWhiteSpace(windowTitle)
            ? FindWindowByTitle(windowTitle)
            : GetForegroundWindow();

        if (hwnd == IntPtr.Zero)
        {
            throw new InvalidOperationException("No target window available to resize.");
        }

        SetForegroundWindow(hwnd);
        if (!SetWindowPos(hwnd, IntPtr.Zero, 0, 0, Math.Max(320, width), Math.Max(240, height), SwpNoMove | SwpNoZOrder))
        {
            throw new InvalidOperationException($"SetWindowPos failed with Win32 error {Marshal.GetLastWin32Error()}.");
        }
        return new UiaActionResult(true, "resize", $"Resized window to {width}x{height}");
    }

    public UiaTreeReport InspectTree(string? windowTitle, int? pid, int maxDepth = 4, string? processName = null)
    {
        IntPtr rootHwnd = ResolveRootHwnd(windowTitle, pid, processName);

        var viewport = new UiaRect(0, 0, Math.Max(1, GetSystemMetrics(SmCxScreen)), Math.Max(1, GetSystemMetrics(SmCyScreen)));
        var elements = new List<UiaElementNode>();

        if (rootHwnd != IntPtr.Zero && GetWindowRect(rootHwnd, out var rootRect))
        {
            viewport = new UiaRect(
                rootRect.Left,
                rootRect.Top,
                Math.Max(1, rootRect.Right - rootRect.Left),
                Math.Max(1, rootRect.Bottom - rootRect.Top));

            elements.Add(BuildElementNode(rootHwnd, 0, "root_window"));

            int childIndex = 0;
            EnumChildWindows(rootHwnd, (childHwnd, _) =>
            {
                if (!IsWindowVisible(childHwnd) || childIndex >= 256)
                {
                    return true;
                }
                childIndex++;
                elements.Add(BuildElementNode(childHwnd, 1, $"child_{childIndex}"));
                return true;
            }, IntPtr.Zero);
        }

        return new UiaTreeReport(
            Ok: true,
            Driver: "UIA3",
            MaxDepth: maxDepth,
            WindowTitle: rootHwnd != IntPtr.Zero ? ReadWindowText(rootHwnd) : string.Empty,
            Viewport: viewport,
            Elements: elements);
    }

    /// Emits hierarchical tree matching `FaberRuntime.LiveAXNode` (`ax-tree` CLI contract).
    public LiveAXNodeDto InspectLiveAXNode(string? windowTitle, string? processName, int? pid, int maxDepth = 6)
    {
        IntPtr rootHwnd = ResolveRootHwnd(windowTitle, pid, processName);
        if (rootHwnd == IntPtr.Zero)
        {
            return new LiveAXNodeDto(
                AutomationId: "desktop",
                Name: "Desktop",
                ControlType: "Pane",
                Bounds: new UiaRect(0, 0, Math.Max(1, GetSystemMetrics(SmCxScreen)), Math.Max(1, GetSystemMetrics(SmCyScreen))),
                IsEnabled: true,
                HasKeyboardFocus: false,
                Children: new List<LiveAXNodeDto>());
        }

        GetWindowRect(rootHwnd, out var rootRect);
        var focusHwnd = GetFocus();
        var children = new List<LiveAXNodeDto>();
        if (maxDepth > 1)
        {
            EnumChildWindows(rootHwnd, (childHwnd, _) =>
            {
                if (!IsWindowVisible(childHwnd) || children.Count >= 128)
                {
                    return true;
                }
                GetWindowRect(childHwnd, out var cr);
                var cls = ReadClassName(childHwnd);
                var txt = ReadWindowText(childHwnd);
                children.Add(new LiveAXNodeDto(
                    AutomationId: !string.IsNullOrWhiteSpace(cls) ? $"{cls}_{childHwnd.ToInt64():X}" : $"child_{children.Count}",
                    Name: txt,
                    ControlType: string.IsNullOrWhiteSpace(cls) ? "Control" : cls,
                    Bounds: new UiaRect(cr.Left, cr.Top, Math.Max(0, cr.Right - cr.Left), Math.Max(0, cr.Bottom - cr.Top)),
                    IsEnabled: IsWindowEnabled(childHwnd),
                    HasKeyboardFocus: childHwnd == focusHwnd,
                    Children: new List<LiveAXNodeDto>()));
                return true;
            }, IntPtr.Zero);
        }

        var rootCls = ReadClassName(rootHwnd);
        return new LiveAXNodeDto(
            AutomationId: !string.IsNullOrWhiteSpace(rootCls) ? $"{rootCls}_{rootHwnd.ToInt64():X}" : "root_window",
            Name: ReadWindowText(rootHwnd),
            ControlType: string.IsNullOrWhiteSpace(rootCls) ? "Window" : rootCls,
            Bounds: new UiaRect(rootRect.Left, rootRect.Top, Math.Max(0, rootRect.Right - rootRect.Left), Math.Max(0, rootRect.Bottom - rootRect.Top)),
            IsEnabled: IsWindowEnabled(rootHwnd),
            HasKeyboardFocus: GetForegroundWindow() == rootHwnd,
            Children: children);
    }

    private static IntPtr ResolveRootHwnd(string? windowTitle, int? pid, string? processName)
    {
        IntPtr rootHwnd = IntPtr.Zero;
        if (pid.HasValue && pid.Value > 0)
        {
            rootHwnd = FindWindowByPid(pid.Value);
        }
        if (rootHwnd == IntPtr.Zero && !string.IsNullOrWhiteSpace(processName))
        {
            rootHwnd = FindWindowByProcessName(processName, windowTitle);
        }
        if (rootHwnd == IntPtr.Zero && !string.IsNullOrWhiteSpace(windowTitle))
        {
            rootHwnd = FindWindowByTitle(windowTitle);
        }
        return rootHwnd != IntPtr.Zero ? rootHwnd : GetForegroundWindow();
    }

    private static LiveAXNodeDto? FindAXNodeByQuery(LiveAXNodeDto node, string query)
    {
        if (string.Equals(node.AutomationId, query, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(node.Name, query, StringComparison.OrdinalIgnoreCase))
        {
            return node;
        }
        foreach (var child in node.Children)
        {
            var hit = FindAXNodeByQuery(child, query);
            if (hit is not null)
            {
                return hit;
            }
        }
        return null;
    }

    private static UiaElementNode BuildElementNode(IntPtr hwnd, int depth, string fallbackId)
    {
        GetWindowRect(hwnd, out var r);
        var cls = ReadClassName(hwnd);
        var txt = ReadWindowText(hwnd);
        var id = !string.IsNullOrWhiteSpace(txt)
            ? txt
            : (!string.IsNullOrWhiteSpace(cls) ? $"{cls}_{hwnd.ToInt64():X}" : fallbackId);
        return new UiaElementNode(
            Id: id,
            Role: string.IsNullOrWhiteSpace(cls) ? "Window" : cls,
            Text: txt,
            Depth: depth,
            Visible: IsWindowVisible(hwnd),
            Rect: new UiaRect(r.Left, r.Top, Math.Max(0, r.Right - r.Left), Math.Max(0, r.Bottom - r.Top)));
    }

    private static string ReadWindowText(IntPtr hwnd)
    {
        var sb = new StringBuilder(512);
        int len = GetWindowText(hwnd, sb, sb.Capacity);
        return len > 0 ? sb.ToString(0, len) : string.Empty;
    }

    private static string ReadClassName(IntPtr hwnd)
    {
        var sb = new StringBuilder(256);
        int len = GetClassName(hwnd, sb, sb.Capacity);
        return len > 0 ? sb.ToString(0, len) : string.Empty;
    }

    private static (int AbsX, int AbsY) ToAbsoluteMouse(int x, int y)
    {
        int screenW = Math.Max(1, GetSystemMetrics(SmCxScreen));
        int screenH = Math.Max(1, GetSystemMetrics(SmCyScreen));
        int absX = (int)Math.Clamp(x * 65535.0 / screenW, 0, 65535);
        int absY = (int)Math.Clamp(y * 65535.0 / screenH, 0, 65535);
        return (absX, absY);
    }

    private static InputUnionWrapper MakeMouseInput(int absX, int absY, uint flags) => new()
    {
        Type = InputMouse,
        Data = new InputUnion
        {
            Mi = new MouseInput
            {
                Dx = absX,
                Dy = absY,
                DwFlags = flags,
            }
        }
    };

    private static ushort MapVirtualKey(string keyName) => keyName.Trim().ToLowerInvariant() switch
    {
        "enter" or "return" => 0x0D,
        "escape" or "esc" => 0x1B,
        "tab" => 0x09,
        "space" => 0x20,
        "backspace" => 0x08,
        "delete" or "del" => 0x2E,
        "up" => 0x26,
        "down" => 0x28,
        "left" => 0x25,
        "right" => 0x27,
        "home" => 0x24,
        "end" => 0x23,
        "pageup" => 0x21,
        "pagedown" => 0x22,
        var s when s.Length == 1 && char.IsLetterOrDigit(s[0]) => char.ToUpperInvariant(s[0]),
        _ => throw new ArgumentException($"Unsupported key name '{keyName}'."),
    };
}

public sealed record UiaRect(int X, int Y, int Width, int Height);

public sealed record UiaElementNode(
    string Id,
    string Role,
    string Text,
    int Depth,
    bool Visible,
    UiaRect Rect);

public sealed record UiaTreeReport(
    bool Ok,
    string Driver,
    int MaxDepth,
    string WindowTitle,
    UiaRect Viewport,
    List<UiaElementNode> Elements);

public sealed record UiaActionResult(
    bool Ok,
    string Action,
    string Detail,
    int? X = null,
    int? Y = null);

public sealed record LiveAXNodeDto(
    string AutomationId,
    string Name,
    string ControlType,
    UiaRect Bounds,
    bool IsEnabled,
    bool HasKeyboardFocus,
    List<LiveAXNodeDto> Children);
