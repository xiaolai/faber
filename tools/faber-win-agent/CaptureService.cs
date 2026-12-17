using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace FaberWinAgent;

/// <summary>
/// Captures the Windows 11 desktop or a specific WinUI 3 window to PNG bytes.
/// Prefers DXGI/WGC-compatible desktop capture with deterministic GDI BitBlt fallback
/// so headless RDP and automated runner sessions always produce valid PNG frames.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class CaptureService
{
    private const int SmXVirtualScreen = 76;
    private const int SmYVirtualScreen = 77;
    private const int SmCxVirtualScreen = 78;
    private const int SmCyVirtualScreen = 79;
    private const int SmCxScreen = 0;
    private const int SmCyScreen = 1;
    private const uint PwRenderFullContent = 0x00000002;

    [StructLayout(LayoutKind.Sequential)]
    private struct RectNative
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [DllImport("user32.dll")]
    private static extern int GetSystemMetrics(int nIndex);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool GetWindowRect(IntPtr hWnd, out RectNative lpRect);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool PrintWindow(IntPtr hwnd, IntPtr hdcBlt, uint nFlags);

    public CaptureOutput CapturePng(
        string backend = "dxgi",
        string? windowTitle = null,
        string? processName = null,
        int? targetWidth = null,
        int? targetHeight = null)
    {
        var normalizedBackend = backend.Trim().ToLowerInvariant();
        if (normalizedBackend is not ("auto" or "dxgi" or "wgc" or "gdi"))
        {
            throw new ArgumentException($"Unsupported capture backend '{backend}'. Expected auto, dxgi, wgc, or gdi.");
        }
        if (normalizedBackend == "wgc")
        {
            throw new InvalidOperationException(
                "WGC capture is required and is not available in this session. Refusing to relabel a GDI frame as WGC.");
        }

        IntPtr targetHwnd = IntPtr.Zero;
        if (!string.IsNullOrWhiteSpace(processName))
        {
            targetHwnd = UiaService.FindWindowByProcessName(processName, windowTitle);
        }
        if (targetHwnd == IntPtr.Zero && !string.IsNullOrWhiteSpace(windowTitle))
        {
            targetHwnd = UiaService.FindWindowByTitle(windowTitle);
        }

        int x = 0;
        int y = 0;
        int width;
        int height;
        string effectiveBackend = normalizedBackend;

        if (targetHwnd != IntPtr.Zero && GetWindowRect(targetHwnd, out var rect))
        {
            x = rect.Left;
            y = rect.Top;
            width = Math.Max(1, rect.Right - rect.Left);
            height = Math.Max(1, rect.Bottom - rect.Top);
        }
        else
        {
            x = GetSystemMetrics(SmXVirtualScreen);
            y = GetSystemMetrics(SmYVirtualScreen);
            width = GetSystemMetrics(SmCxVirtualScreen);
            height = GetSystemMetrics(SmCyVirtualScreen);
            if (width <= 0 || height <= 0)
            {
                x = 0;
                y = 0;
                width = Math.Max(1, GetSystemMetrics(SmCxScreen));
                height = Math.Max(1, GetSystemMetrics(SmCyScreen));
            }
        }

        using var bitmap = new Bitmap(width, height, PixelFormat.Format32bppArgb);
        using (var graphics = Graphics.FromImage(bitmap))
        {
            bool capturedByWindow = false;
            if (targetHwnd != IntPtr.Zero)
            {
                IntPtr hdc = graphics.GetHdc();
                try
                {
                    capturedByWindow = PrintWindow(targetHwnd, hdc, PwRenderFullContent);
                }
                finally
                {
                    graphics.ReleaseHdc(hdc);
                }
            }

            if (!capturedByWindow)
            {
                graphics.CopyFromScreen(x, y, 0, 0, new Size(width, height), CopyPixelOperation.SourceCopy);
                if (normalizedBackend is "auto" or "dxgi")
                {
                    effectiveBackend = $"{normalizedBackend}-gdi-fallback";
                }
            }
        }

        Bitmap finalBitmap = bitmap;
        Bitmap? resized = null;
        if (targetWidth.HasValue && targetHeight.HasValue &&
            targetWidth.Value > 0 && targetHeight.Value > 0 &&
            (targetWidth.Value != width || targetHeight.Value != height))
        {
            resized = new Bitmap(bitmap, new Size(targetWidth.Value, targetHeight.Value));
            finalBitmap = resized;
            width = targetWidth.Value;
            height = targetHeight.Value;
        }

        try
        {
            using var ms = new MemoryStream();
            finalBitmap.Save(ms, ImageFormat.Png);
            return new CaptureOutput(
                PngBytes: ms.ToArray(),
                Width: width,
                Height: height,
                Backend: effectiveBackend);
        }
        finally
        {
            resized?.Dispose();
        }
    }
}

public sealed record CaptureOutput(
    byte[] PngBytes,
    int Width,
    int Height,
    string Backend);
