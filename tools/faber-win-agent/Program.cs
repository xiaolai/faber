using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text.Json;

namespace FaberWinAgent;

[SupportedOSPlatform("windows")]
public static class Program
{
    private const string AgentVersion = "1.0.0";

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = false,
    };

    public static int Main(string[] args)
    {
        if (args.Length == 0 || args[0] is "-h" or "--help" or "help")
        {
            WriteJson(new
            {
                ok = true,
                agent = "faber-win-agent",
                version = AgentVersion,
                commands = new[]
                {
                    "health", "status", "serve", "start", "stop", "open", "launch", "navigate",
                    "capture", "tap", "click", "type", "key", "input", "theme", "ax-tree", "inspect-tree",
                },
            });
            return 0;
        }

        if (args[0] is "--version" or "-v" or "version")
        {
            Console.WriteLine($"faber-win-agent {AgentVersion}");
            return 0;
        }

        try
        {
            var command = args[0].Trim().ToLowerInvariant();
            var rest = args.Skip(1).ToArray();

            return command switch
            {
                "health" or "status" => HandleStatus(),
                "serve" => ServeMode.Run(rest, AgentVersion),
                "start" => HandleStart(rest),
                "stop" => HandleStop(rest),
                "open" => HandleOpen(rest),
                "launch" => HandleLaunch(rest),
                "navigate" => HandleNavigate(rest),
                "capture" => HandleCapture(rest),
                "tap" or "click" => HandleClick(rest),
                "type" => HandleType(rest),
                "key" => HandleKey(rest),
                "input" => HandleInput(rest),
                "theme" => HandleTheme(rest),
                "ax-tree" => HandleAXTree(rest),
                "inspect-tree" => HandleInspectTree(rest),
                _ => Fail($"Unknown command '{command}'."),
            };
        }
        catch (Exception ex)
        {
            return Fail(ex.Message);
        }
    }

    private static int HandleStatus()
    {
        var theme = new ThemeService();
        var sessionsDir = GetSessionsDirectory();
        var activeSessions = Directory.Exists(sessionsDir)
            ? Directory.GetFiles(sessionsDir, "*.json").Select(Path.GetFileNameWithoutExtension).ToArray()
            : Array.Empty<string>();

        WriteJson(new
        {
            ok = true,
            agent = "faber-win-agent",
            agentVersion = AgentVersion,
            version = AgentVersion,
            os = RuntimeInformation.OSDescription,
            osVersion = Environment.OSVersion.VersionString,
            arch = RuntimeInformation.OSArchitecture.ToString(),
            dpiScale = 1.0,
            theme = theme.GetCurrentTheme(),
            dotnetVersion = Environment.Version.ToString(),
            hostname = Environment.MachineName,
            backends = new[] { "dxgi", "wgc", "gdi" },
            uia = "UIA3",
            sessions = activeSessions,
            timestamp = DateTime.UtcNow.ToString("O"),
        });
        return 0;
    }

    private static int HandleStart(string[] args)
    {
        var opts = ParseOptions(args);
        var sessionId = opts.GetValueOrDefault("session") ?? $"windows-{Guid.NewGuid().ToString("N")[..8]}";
        var width = ParseInt(opts.GetValueOrDefault("width"), 1440);
        var height = ParseInt(opts.GetValueOrDefault("height"), 900);
        var transport = opts.GetValueOrDefault("transport") ?? "freerdp";

        var sessionsDir = GetSessionsDirectory();
        Directory.CreateDirectory(sessionsDir);
        var sessionFile = Path.Combine(sessionsDir, $"{SanitizeId(sessionId)}.json");
        var payload = new
        {
            ok = true,
            action = "start",
            sessionId,
            width,
            height,
            transport,
            startedAt = DateTime.UtcNow.ToString("O"),
        };
        File.WriteAllText(sessionFile, JsonSerializer.Serialize(payload, JsonOptions));
        WriteJson(payload);
        return 0;
    }

    private static int HandleStop(string[] args)
    {
        var opts = ParseOptions(args);
        var sessionId = opts.GetValueOrDefault("session")
            ?? throw new ArgumentException("stop requires --session <id>.");
        var sessionFile = Path.Combine(GetSessionsDirectory(), $"{SanitizeId(sessionId)}.json");
        bool existed = File.Exists(sessionFile);
        if (existed)
        {
            File.Delete(sessionFile);
        }

        WriteJson(new
        {
            ok = true,
            action = "stop",
            sessionId,
            existed,
        });
        return 0;
    }

    private static int HandleLaunch(string[] args)
    {
        var opts = ParseOptions(args);
        var exe = opts.GetValueOrDefault("exe");
        var appId = opts.GetValueOrDefault("app-id");
        var url = opts.GetValueOrDefault("url");
        var extraArgs = opts.GetValueOrDefault("args") ?? string.Empty;

        ProcessStartInfo psi;
        string target;
        if (!string.IsNullOrWhiteSpace(exe))
        {
            target = exe;
            psi = new ProcessStartInfo(exe, extraArgs) { UseShellExecute = true };
        }
        else if (!string.IsNullOrWhiteSpace(appId))
        {
            target = $"shell:AppsFolder\\{appId}";
            psi = new ProcessStartInfo("explorer.exe", target) { UseShellExecute = true };
        }
        else if (!string.IsNullOrWhiteSpace(url))
        {
            target = url;
            psi = new ProcessStartInfo(url) { UseShellExecute = true };
        }
        else
        {
            throw new ArgumentException("launch requires --exe <path>, --app-id <aumid>, or --url <uri>.");
        }

        var proc = Process.Start(psi);
        WriteJson(new
        {
            ok = true,
            action = "launch",
            target,
            pid = proc?.Id,
        });
        return 0;
    }

    private static int HandleNavigate(string[] args)
    {
        var opts = ParseOptions(args);
        var url = opts.GetValueOrDefault("url") ?? FirstPositional(args)
            ?? throw new ArgumentException("navigate requires --url <uri>.");
        var fixture = opts.GetValueOrDefault("fixture");

        var targetUrl = url;
        if (!string.IsNullOrWhiteSpace(fixture) && !targetUrl.Contains("fixture=", StringComparison.OrdinalIgnoreCase))
        {
            var sep = targetUrl.Contains('?') ? "&" : "?";
            targetUrl = $"{targetUrl}{sep}fixture={Uri.EscapeDataString(fixture)}";
        }

        Process.Start(new ProcessStartInfo(targetUrl) { UseShellExecute = true });
        WriteJson(new
        {
            ok = true,
            action = "navigate",
            url = targetUrl,
            fixture,
        });
        return 0;
    }

    private static int HandleOpen(string[] args)
    {
        var opts = ParseOptions(args);
        var urlOrTarget = opts.GetValueOrDefault("url") ?? FirstPositional(args)
            ?? throw new ArgumentException("open requires a target URI or executable.");
        var fixture = opts.GetValueOrDefault("fixture");
        var extraArgs = opts.GetValueOrDefault("args") ?? string.Empty;

        var targetUrl = urlOrTarget;
        if (!string.IsNullOrWhiteSpace(fixture) &&
            targetUrl.Contains("://", StringComparison.Ordinal) &&
            !targetUrl.Contains("fixture=", StringComparison.OrdinalIgnoreCase))
        {
            var sep = targetUrl.Contains('?') ? "&" : "?";
            targetUrl = $"{targetUrl}{sep}fixture={Uri.EscapeDataString(fixture)}";
        }
        var psi = string.IsNullOrWhiteSpace(extraArgs)
            ? new ProcessStartInfo(targetUrl) { UseShellExecute = true }
            : new ProcessStartInfo(targetUrl, extraArgs) { UseShellExecute = true };
        var proc = Process.Start(psi);
        WriteJson(new { ok = true, action = "open", target = targetUrl, pid = proc?.Id });
        return 0;
    }

    private static int HandleCapture(string[] args)
    {
        var opts = ParseOptions(args);
        var backend = opts.GetValueOrDefault("backend") ?? "dxgi";
        var format = (opts.GetValueOrDefault("format") ?? "png").ToLowerInvariant();
        if (format != "png")
        {
            throw new ArgumentException($"Unsupported capture format '{format}'. Expected 'png'.");
        }

        var windowTitle = opts.GetValueOrDefault("title") ?? opts.GetValueOrDefault("window");
        var processName = opts.GetValueOrDefault("process");
        int? width = opts.TryGetValue("width", out var wStr) ? ParseInt(wStr, 0) : null;
        int? height = opts.TryGetValue("height", out var hStr) ? ParseInt(hStr, 0) : null;
        bool toStdout = opts.ContainsKey("stdout");
        bool rawBase64 = opts.ContainsKey("base64");
        var outPath = opts.GetValueOrDefault("out");

        var service = new CaptureService();
        var capture = service.CapturePng(backend, windowTitle, processName, width, height);

        if (toStdout)
        {
            using var stdout = Console.OpenStandardOutput();
            stdout.Write(capture.PngBytes, 0, capture.PngBytes.Length);
            stdout.Flush();
            return 0;
        }

        if (rawBase64 && string.IsNullOrWhiteSpace(outPath))
        {
            Console.WriteLine(Convert.ToBase64String(capture.PngBytes));
            return 0;
        }

        if (!string.IsNullOrWhiteSpace(outPath))
        {
            var full = Path.GetFullPath(outPath);
            var dir = Path.GetDirectoryName(full);
            if (!string.IsNullOrEmpty(dir))
            {
                Directory.CreateDirectory(dir);
            }
            File.WriteAllBytes(full, capture.PngBytes);
            WriteJson(new
            {
                ok = true,
                action = "capture",
                backend = capture.Backend,
                format = "png",
                width = capture.Width,
                height = capture.Height,
                bytes = capture.PngBytes.Length,
                outputPath = full,
            });
            return 0;
        }

        WriteJson(new
        {
            ok = true,
            action = "capture",
            backend = capture.Backend,
            format = "png",
            width = capture.Width,
            height = capture.Height,
            bytes = capture.PngBytes.Length,
            base64 = Convert.ToBase64String(capture.PngBytes),
        });
        return 0;
    }

    private static int HandleClick(string[] args)
    {
        var opts = ParseOptions(args);
        int? x = opts.TryGetValue("x", out var xs) ? ParseInt(xs, 0) : null;
        int? y = opts.TryGetValue("y", out var ys) ? ParseInt(ys, 0) : null;
        var automationId = opts.GetValueOrDefault("automation-id") ?? opts.GetValueOrDefault("target") ?? FirstPositional(args);
        var processName = opts.GetValueOrDefault("process");
        var res = new UiaService().Click(x, y, automationId, processName);
        WriteJson(res);
        return 0;
    }

    private static int HandleType(string[] args)
    {
        var opts = ParseOptions(args);
        var text = opts.GetValueOrDefault("text") ?? FirstPositional(args)
            ?? throw new ArgumentException("type requires --text <text>.");
        var automationId = opts.GetValueOrDefault("automation-id") ?? opts.GetValueOrDefault("target");
        var processName = opts.GetValueOrDefault("process");
        var res = new UiaService().TypeText(text, automationId, processName);
        WriteJson(res);
        return 0;
    }

    private static int HandleKey(string[] args)
    {
        var opts = ParseOptions(args);
        var name = opts.GetValueOrDefault("name") ?? FirstPositional(args)
            ?? throw new ArgumentException("key requires --name <key>.");
        WriteJson(new UiaService().SendKey(name));
        return 0;
    }

    private static int HandleInput(string[] args)
    {
        if (args.Length == 0)
        {
            throw new ArgumentException("input requires a subcommand: click, type, key, drag, or resize.");
        }
        var sub = args[0].Trim().ToLowerInvariant();
        var rest = args.Skip(1).ToArray();
        var opts = ParseOptions(rest);
        var uia = new UiaService();

        switch (sub)
        {
            case "click":
                return HandleClick(rest);
            case "type":
                return HandleType(rest);
            case "key":
            {
                var name = opts.GetValueOrDefault("name") ?? FirstPositional(rest)
                    ?? throw new ArgumentException("input key requires --name <key>.");
                WriteJson(uia.SendKey(name));
                return 0;
            }
            case "drag":
            {
                int x1 = ParseInt(opts.GetValueOrDefault("x1"), 0);
                int y1 = ParseInt(opts.GetValueOrDefault("y1"), 0);
                int x2 = ParseInt(opts.GetValueOrDefault("x2"), 0);
                int y2 = ParseInt(opts.GetValueOrDefault("y2"), 0);
                int duration = ParseInt(opts.GetValueOrDefault("duration-ms"), 250);
                WriteJson(uia.Drag(x1, y1, x2, y2, duration));
                return 0;
            }
            case "resize":
            {
                int width = ParseInt(opts.GetValueOrDefault("width"), 1440);
                int height = ParseInt(opts.GetValueOrDefault("height"), 900);
                var title = opts.GetValueOrDefault("window");
                WriteJson(uia.ResizeWindow(width, height, title));
                return 0;
            }
            default:
                return Fail($"Unknown input subcommand '{sub}'.");
        }
    }

    private static int HandleTheme(string[] args)
    {
        var opts = ParseOptions(args);
        var mode = opts.GetValueOrDefault("mode") ?? FirstPositional(args)
            ?? throw new ArgumentException("theme requires 'dark' or 'light' (or --mode <dark|light>).");
        var res = new ThemeService().SetTheme(mode);
        WriteJson(res);
        return 0;
    }

    private static int HandleAXTree(string[] args)
    {
        var opts = ParseOptions(args);
        var windowTitle = opts.GetValueOrDefault("title") ?? opts.GetValueOrDefault("window");
        var processName = opts.GetValueOrDefault("process");
        int? pid = opts.TryGetValue("pid", out var pidStr) ? ParseInt(pidStr, 0) : null;
        int depth = ParseInt(opts.GetValueOrDefault("max-depth") ?? opts.GetValueOrDefault("depth"), 6);
        var tree = new UiaService().InspectLiveAXNode(windowTitle, processName, pid, depth);
        Console.WriteLine(JsonSerializer.Serialize(tree, JsonOptions));
        return 0;
    }

    private static int HandleInspectTree(string[] args)
    {
        var opts = ParseOptions(args);
        var windowTitle = opts.GetValueOrDefault("title") ?? opts.GetValueOrDefault("window");
        var processName = opts.GetValueOrDefault("process");
        int? pid = opts.TryGetValue("pid", out var pidStr) ? ParseInt(pidStr, 0) : null;
        int depth = ParseInt(opts.GetValueOrDefault("max-depth") ?? opts.GetValueOrDefault("depth"), 4);
        var outPath = opts.GetValueOrDefault("out");

        var report = new UiaService().InspectTree(windowTitle, pid, depth, processName);
        var json = JsonSerializer.Serialize(report, JsonOptions);
        if (!string.IsNullOrWhiteSpace(outPath))
        {
            var full = Path.GetFullPath(outPath);
            var dir = Path.GetDirectoryName(full);
            if (!string.IsNullOrEmpty(dir))
            {
                Directory.CreateDirectory(dir);
            }
            File.WriteAllText(full, json);
        }
        Console.WriteLine(json);
        return 0;
    }

    private static Dictionary<string, string> ParseOptions(string[] args)
    {
        var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        for (int i = 0; i < args.Length; i++)
        {
            var token = args[i];
            if (!token.StartsWith("--", StringComparison.Ordinal))
            {
                continue;
            }
            var key = token[2..];
            if (i + 1 < args.Length && !args[i + 1].StartsWith("--", StringComparison.Ordinal))
            {
                dict[key] = args[++i];
            }
            else
            {
                dict[key] = "true";
            }
        }
        return dict;
    }

    private static string? FirstPositional(string[] args)
    {
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i].StartsWith("--", StringComparison.Ordinal))
            {
                if (i + 1 < args.Length && !args[i + 1].StartsWith("--", StringComparison.Ordinal))
                {
                    i++;
                }
                continue;
            }
            return args[i];
        }
        return null;
    }

    private static int ParseInt(string? raw, int fallback) =>
        int.TryParse(raw, out int value) ? value : fallback;

    private static string SanitizeId(string raw) =>
        new(raw.Where(c => char.IsLetterOrDigit(c) || c is '-' or '_').ToArray());

    private static string GetSessionsDirectory() =>
        Path.Combine(Path.GetTempPath(), "faber-win-agent", "sessions");

    private static void WriteJson(object payload) =>
        Console.WriteLine(JsonSerializer.Serialize(payload, JsonOptions));

    private static int Fail(string message)
    {
        WriteJson(new { ok = false, error = message });
        return 1;
    }
}
