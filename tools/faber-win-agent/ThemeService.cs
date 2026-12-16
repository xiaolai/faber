using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using Microsoft.Win32;

namespace FaberWinAgent;

[SupportedOSPlatform("windows")]
public sealed class ThemeService
{
    private const string PersonalizeKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
    private const uint WmSettingChange = 0x001A;
    private const uint SmtoAbortIfHung = 0x0002;
    private static readonly IntPtr HwndBroadcast = new(0xFFFF);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr SendMessageTimeout(
        IntPtr hWnd,
        uint msg,
        UIntPtr wParam,
        string lParam,
        uint fuFlags,
        uint uTimeout,
        out UIntPtr lpdwResult);

    public string GetCurrentTheme()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(PersonalizeKeyPath, writable: false);
            var val = key?.GetValue("AppsUseLightTheme");
            if (val is int i)
            {
                return i == 0 ? "dark" : "light";
            }
        }
        catch
        {
            // Fall through to unknown if registry is inaccessible.
        }
        return "unknown";
    }

    public ThemeResult SetTheme(string mode)
    {
        var normalized = mode.Trim().ToLowerInvariant();
        if (normalized is not ("dark" or "light"))
        {
            throw new ArgumentException($"Unsupported theme mode '{mode}'. Expected 'dark' or 'light'.");
        }

        int regValue = normalized == "light" ? 1 : 0;
        using var key = Registry.CurrentUser.CreateSubKey(PersonalizeKeyPath, writable: true)
            ?? throw new InvalidOperationException($"Unable to open HKCU\\{PersonalizeKeyPath}.");

        key.SetValue("AppsUseLightTheme", regValue, RegistryValueKind.DWord);
        key.SetValue("SystemUsesLightTheme", regValue, RegistryValueKind.DWord);

        SendMessageTimeout(
            HwndBroadcast,
            WmSettingChange,
            UIntPtr.Zero,
            "ImmersiveColorSet",
            SmtoAbortIfHung,
            2000,
            out _);

        return new ThemeResult(
            Ok: true,
            Mode: normalized,
            AppsUseLightTheme: regValue,
            SystemUsesLightTheme: regValue,
            BroadcastSent: true);
    }
}

public sealed record ThemeResult(
    bool Ok,
    string Mode,
    int AppsUseLightTheme,
    int SystemUsesLightTheme,
    bool BroadcastSent);
