using System.IO.Pipes;
using System.Net;
using System.Net.Sockets;
using System.Runtime.Versioning;
using System.Text;
using System.Text.Json;

namespace FaberWinAgent;

/// <summary>
/// Persistent warm JSON-RPC 2.0 server eliminating repeated .NET CLR startup overhead.
/// Supports --stdio, --pipe &lt;name&gt;, and strictly loopback-only --tcp &lt;host:port&gt;.
/// </summary>
[SupportedOSPlatform("windows")]
public static class ServeMode
{
    private const int MaxFrameBytes = 16 * 1024 * 1024;
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        WriteIndented = false,
    };

    private static readonly UiaService SharedUia = new();
    private static readonly CaptureService SharedCapture = new();
    private static readonly ThemeService SharedTheme = new();
    private static long _requestsServed;

    public static int Run(string[] args, string agentVersion)
    {
        string? pipeName = GetOption(args, "pipe");
        string? tcpSpec = GetOption(args, "tcp");
        bool useStdio = args.Contains("--stdio", StringComparer.OrdinalIgnoreCase)
            || (string.IsNullOrWhiteSpace(pipeName) && string.IsNullOrWhiteSpace(tcpSpec));

        using var cts = new CancellationTokenSource();
        Console.CancelKeyPress += (_, e) =>
        {
            e.Cancel = true;
            cts.Cancel();
        };

        if (!string.IsNullOrWhiteSpace(pipeName))
        {
            return RunNamedPipe(pipeName.Trim(), agentVersion, cts.Token);
        }

        if (!string.IsNullOrWhiteSpace(tcpSpec))
        {
            return RunLoopbackTcp(tcpSpec.Trim(), agentVersion, cts.Token);
        }

        if (useStdio)
        {
            using var reader = new StreamReader(Console.OpenStandardInput(), Encoding.UTF8, false, 65536, leaveOpen: true);
            using var writer = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false), 65536, leaveOpen: true) { AutoFlush = true };
            ServeStream(reader, writer, agentVersion, cts.Token);
            return 0;
        }

        return 2;
    }

    private static int RunNamedPipe(string rawName, string agentVersion, CancellationToken ct)
    {
        var pipeName = rawName.StartsWith(@"\\.\pipe\", StringComparison.OrdinalIgnoreCase)
            ? rawName[@"\\.\pipe\".Length..]
            : rawName;
        if (string.IsNullOrWhiteSpace(pipeName) || pipeName.Contains("..", StringComparison.Ordinal) ||
            !pipeName.All(c => char.IsLetterOrDigit(c) || c is '-' or '_' or '.'))
        {
            Console.Error.WriteLine(JsonSerializer.Serialize(new { ok = false, error = "Invalid named pipe name." }, JsonOptions));
            return 2;
        }

        while (!ct.IsCancellationRequested)
        {
            using var server = new NamedPipeServerStream(
                pipeName,
                PipeDirection.InOut,
                1,
                PipeTransmissionMode.Byte,
                PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
            try
            {
                server.WaitForConnectionAsync(ct).GetAwaiter().GetResult();
            }
            catch (OperationCanceledException)
            {
                break;
            }
            using var reader = new StreamReader(server, Encoding.UTF8, false, 65536, leaveOpen: true);
            using var writer = new StreamWriter(server, new UTF8Encoding(false), 65536, leaveOpen: true) { AutoFlush = true };
            if (ServeStream(reader, writer, agentVersion, ct))
            {
                break;
            }
        }
        return 0;
    }

    private static int RunLoopbackTcp(string endpointSpec, string agentVersion, CancellationToken ct)
    {
        var lastColon = endpointSpec.LastIndexOf(':');
        if (lastColon <= 0 || !int.TryParse(endpointSpec[(lastColon + 1)..], out var port) || port is < 1 or > 65535)
        {
            Console.Error.WriteLine(JsonSerializer.Serialize(new { ok = false, error = "Expected --tcp <loopback-host:port>." }, JsonOptions));
            return 2;
        }
        var host = endpointSpec[..lastColon].Trim('[', ']');
        if (!IsLoopbackHost(host))
        {
            Console.Error.WriteLine(JsonSerializer.Serialize(new
            {
                ok = false,
                error = "Refused non-loopback bind address. Only 127.0.0.1, ::1, or localhost is allowed.",
            }, JsonOptions));
            return 2;
        }

        var ip = string.Equals(host, "::1", StringComparison.OrdinalIgnoreCase)
            ? IPAddress.IPv6Loopback
            : IPAddress.Loopback;
        var listener = new TcpListener(ip, port);
        listener.Start(4);
        try
        {
            while (!ct.IsCancellationRequested)
            {
                using var client = listener.AcceptTcpClientAsync(ct).GetAwaiter().GetResult();
                client.NoDelay = true;
                using var stream = client.GetStream();
                using var reader = new StreamReader(stream, Encoding.UTF8, false, 65536, leaveOpen: true);
                using var writer = new StreamWriter(stream, new UTF8Encoding(false), 65536, leaveOpen: true) { AutoFlush = true };
                if (ServeStream(reader, writer, agentVersion, ct))
                {
                    break;
                }
            }
        }
        catch (OperationCanceledException)
        {
            // Graceful shutdown
        }
        finally
        {
            listener.Stop();
        }
        return 0;
    }

    private static bool ServeStream(StreamReader reader, StreamWriter writer, string agentVersion, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            string? line = reader.ReadLine();
            if (line is null)
            {
                return false;
            }
            if (string.IsNullOrWhiteSpace(line))
            {
                continue;
            }
            if (Encoding.UTF8.GetByteCount(line) > MaxFrameBytes)
            {
                writer.WriteLine(ErrorJson(null, -32600, "Request exceeds frame limit.", "PROTOCOL_ERROR"));
                return false;
            }
            var (responseJson, shouldStop) = Dispatch(line, agentVersion);
            writer.WriteLine(responseJson);
            if (shouldStop)
            {
                return true;
            }
        }
        return true;
    }

    private static (string Response, bool ShouldStop) Dispatch(string line, string agentVersion)
    {
        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(line);
        }
        catch (JsonException)
        {
            return (ErrorJson(null, -32700, "Parse error: invalid JSON.", "PROTOCOL_ERROR"), false);
        }

        using (doc)
        {
            var root = doc.RootElement;
            object? id = root.TryGetProperty("id", out var idEl)
                ? idEl.ValueKind switch
                {
                    JsonValueKind.Number => idEl.TryGetInt64(out var n) ? n : idEl.GetDouble(),
                    JsonValueKind.String => idEl.GetString(),
                    _ => null,
                }
                : null;

            if (!root.TryGetProperty("method", out var methodEl) || methodEl.ValueKind != JsonValueKind.String)
            {
                return (ErrorJson(id, -32600, "Invalid Request: missing method.", "PROTOCOL_ERROR"), false);
            }
            var method = methodEl.GetString()!.Trim().ToLowerInvariant();
            var parameters = root.TryGetProperty("params", out var pEl) && pEl.ValueKind == JsonValueKind.Object
                ? pEl
                : default;

            var served = Interlocked.Increment(ref _requestsServed);
            try
            {
                return method switch
                {
                    "ping" => (ResultJson(id, new
                    {
                        ok = true,
                        pong = true,
                        agent = "faber-win-agent",
                        agentVersion,
                        serveProtocol = "json-rpc-2.0",
                        requestsServed = served,
                    }), false),

                    "health" or "status" => (ResultJson(id, new
                    {
                        ok = true,
                        agent = "faber-win-agent",
                        agentVersion,
                        version = agentVersion,
                        serveProtocol = "json-rpc-2.0",
                        os = System.Runtime.InteropServices.RuntimeInformation.OSDescription,
                        osVersion = Environment.OSVersion.VersionString,
                        arch = System.Runtime.InteropServices.RuntimeInformation.OSArchitecture.ToString(),
                        dpiScale = 1.0,
                        theme = SharedTheme.GetCurrentTheme(),
                        dotnetVersion = Environment.Version.ToString(),
                        hostname = Environment.MachineName,
                        requestsServed = served,
                        backends = new[] { "dxgi", "wgc", "gdi" },
                        uia = "UIA3",
                    }), false),

                    "capture" => (HandleCapture(id, parameters), false),
                    "tap" or "click" => (HandleClick(id, parameters), false),
                    "type" => (HandleType(id, parameters), false),
                    "key" => (HandleKey(id, parameters), false),
                    "theme" => (HandleTheme(id, parameters), false),
                    "ax-tree" => (HandleAXTree(id, parameters), false),
                    "inspect-tree" => (HandleInspectTree(id, parameters), false),
                    "shutdown" => (ResultJson(id, new { ok = true, shuttingDown = true }), true),
                    _ => (ErrorJson(id, -32601, $"Unknown method '{method}'.", "PROTOCOL_ERROR"), false),
                };
            }
            catch (ArgumentException ex)
            {
                return (ErrorJson(id, -32602, ex.Message, "INVALID_REQUEST"), false);
            }
            catch (Exception ex)
            {
                return (ErrorJson(id, -32002, ex.Message, "GUEST_ERROR"), false);
            }
        }
    }

    private static string HandleCapture(object? id, JsonElement p)
    {
        var backend = GetString(p, "backend") ?? "dxgi";
        var windowTitle = GetString(p, "title") ?? GetString(p, "window");
        var processName = GetString(p, "process");
        var width = GetInt(p, "width");
        var height = GetInt(p, "height");
        var capture = SharedCapture.CapturePng(backend, windowTitle, processName, width, height);
        return ResultJson(id, new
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
    }

    private static string HandleClick(object? id, JsonElement p)
    {
        var x = GetInt(p, "x");
        var y = GetInt(p, "y");
        var target = GetString(p, "automationId") ?? GetString(p, "target");
        var process = GetString(p, "process");
        return ResultJson(id, SharedUia.Click(x, y, target, process));
    }

    private static string HandleType(object? id, JsonElement p)
    {
        var text = GetString(p, "text") ?? throw new ArgumentException("type requires 'text'.");
        var target = GetString(p, "automationId") ?? GetString(p, "target");
        var process = GetString(p, "process");
        return ResultJson(id, SharedUia.TypeText(text, target, process));
    }

    private static string HandleKey(object? id, JsonElement p)
    {
        var name = GetString(p, "name") ?? throw new ArgumentException("key requires 'name'.");
        return ResultJson(id, SharedUia.SendKey(name));
    }

    private static string HandleTheme(object? id, JsonElement p)
    {
        var mode = GetString(p, "mode") ?? throw new ArgumentException("theme requires 'mode'.");
        return ResultJson(id, SharedTheme.SetTheme(mode));
    }

    private static string HandleAXTree(object? id, JsonElement p)
    {
        var title = GetString(p, "title") ?? GetString(p, "window");
        var process = GetString(p, "process");
        var pid = GetInt(p, "pid");
        var depth = GetInt(p, "maxDepth") ?? GetInt(p, "depth") ?? 6;
        return ResultJson(id, SharedUia.InspectLiveAXNode(title, process, pid, depth));
    }

    private static string HandleInspectTree(object? id, JsonElement p)
    {
        var title = GetString(p, "title") ?? GetString(p, "window");
        var process = GetString(p, "process");
        var pid = GetInt(p, "pid");
        var depth = GetInt(p, "maxDepth") ?? GetInt(p, "depth") ?? 4;
        return ResultJson(id, SharedUia.InspectTree(title, pid, depth, process));
    }

    private static bool IsLoopbackHost(string host) =>
        host.Equals("127.0.0.1", StringComparison.OrdinalIgnoreCase)
        || host.Equals("::1", StringComparison.OrdinalIgnoreCase)
        || host.Equals("localhost", StringComparison.OrdinalIgnoreCase);

    private static string? GetOption(string[] args, string name)
    {
        var flag = $"--{name}";
        for (int i = 0; i < args.Length - 1; i++)
        {
            if (args[i].Equals(flag, StringComparison.OrdinalIgnoreCase))
            {
                return args[i + 1];
            }
        }
        return null;
    }

    private static string? GetString(JsonElement obj, string prop) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(prop, out var el) && el.ValueKind == JsonValueKind.String
            ? el.GetString()
            : null;

    private static int? GetInt(JsonElement obj, string prop)
    {
        if (obj.ValueKind != JsonValueKind.Object || !obj.TryGetProperty(prop, out var el)) return null;
        if (el.ValueKind == JsonValueKind.Number && el.TryGetInt32(out var val)) return val;
        if (el.ValueKind == JsonValueKind.String && int.TryParse(el.GetString(), out var parsed)) return parsed;
        return null;
    }

    private static string ResultJson(object? id, object result) =>
        JsonSerializer.Serialize(new { jsonrpc = "2.0", id, result }, JsonOptions);

    private static string ErrorJson(object? id, int code, string message, string errorCode) =>
        JsonSerializer.Serialize(new { jsonrpc = "2.0", id, error = new { code, message, errorCode } }, JsonOptions);
}
