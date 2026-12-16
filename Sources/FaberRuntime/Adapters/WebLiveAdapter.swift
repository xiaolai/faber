import Foundation

/// Tier 1 Web live surface adapter driven by Playwright (Node.js) for route navigation,
/// `prefers-color-scheme` theme emulation, viewport/posture resizing, interaction, and screenshot capture.
public struct WebLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .web
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = normalizedHostLabel(host)
        let nodeProbe = prober.probeTool("node", versionArgs: ["--version"], host: host)
        let playwrightProbe = probePlaywright(host: host, prober: prober)
        let available = nodeProbe.available && playwrightProbe.available
        let note: String? = available
            ? "Playwright + Node.js ready for headless browser route navigation and capture."
            : "Install Node.js and Playwright (`npm i -D playwright`) to enable live Web execution."
        return LiveCapabilityStatus(
            platform: .web,
            tier: platform.tier,
            available: available,
            implemented: true,
            host: hostLabel,
            tools: [nodeProbe, playwrightProbe],
            devices: available ? ["chromium", "webkit"] : [],
            notes: note
        )
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        let hostLabel = try resolvedHostLabel(options.host)
        let posture = options.posture ?? .desktop
        let defaultSize = posture.defaultViewport
        let width = options.viewportWidth ?? defaultSize.width
        let height = options.viewportHeight ?? defaultSize.height
        let baseURL = options.baseURL ?? "http://127.0.0.1:3000"
        _ = try RuntimeInputSanitizer.validateDeepLink(baseURL)

        var metadata: [String: String] = [
            "baseURL": baseURL,
            "viewportWidth": "\(width)",
            "viewportHeight": "\(height)",
            "browser": options.device ?? "chromium",
        ]
        if let posture = options.posture {
            metadata["posture"] = posture.rawValue
        }

        return LiveSession(
            sessionId: "web-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .web,
            device: options.device ?? "chromium",
            posture: posture,
            host: hostLabel,
            status: "ready",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        _ = try resolvedHostLabel(host)
        return LiveActionReceipt(
            ok: true,
            platform: .web,
            sessionId: sessionId,
            action: "stop",
            detail: "Stopped Web live session '\(sessionId)'.",
            commands: []
        )
    }

    public func navigate(
        route: RouteDefinition,
        deepLink: String,
        fixture: String?,
        theme: LiveTheme?,
        session: LiveSession?
    ) throws -> LiveActionReceipt {
        let url = try resolveWebURL(deepLink: deepLink, session: session)
        let host = sessionHost(session)
        let viewport = resolveViewport(session: session)
        let spec = try buildPlaywrightActionCommand(
            url: url,
            theme: theme ?? .light,
            viewportWidth: viewport.width,
            viewportHeight: viewport.height,
            actionPayload: ["kind": "navigate", "routeId": route.id, "fixture": fixture ?? ""],
            outputPath: nil,
            host: host
        )
        try executor.executeChecked(spec)
        return LiveActionReceipt(
            ok: true,
            platform: .web,
            sessionId: session?.sessionId,
            action: "navigate",
            detail: "Navigated Web surface to '\(url)' (theme=\((theme ?? .light).rawValue)).",
            commands: [spec.displayString]
        )
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        let host = sessionHost(session)
        let viewport: (width: Int, height: Int)
        if case .posture(let newPosture) = action {
            viewport = newPosture.defaultViewport
            return LiveActionReceipt(
                ok: true,
                platform: .web,
                sessionId: session?.sessionId,
                action: "posture",
                detail: "Updated Web viewport posture to '\(newPosture.rawValue)' (\(viewport.width)x\(viewport.height)).",
                commands: []
            )
        }

        if case .wait(let ms) = action {
            return executeWaitAction(milliseconds: ms, session: session, surfaceLabel: "Web surface")
        }

        let url = try resolveWebURL(deepLink: session?.metadata["currentURL"] ?? session?.metadata["baseURL"] ?? "http://127.0.0.1:3000", session: session)
        viewport = resolveViewport(session: session)
        let payload = try buildInputPayload(action)
        let theme = session?.metadata["theme"].flatMap(LiveTheme.parse) ?? .light

        let spec = try buildPlaywrightActionCommand(
            url: url,
            theme: theme,
            viewportWidth: viewport.width,
            viewportHeight: viewport.height,
            actionPayload: payload,
            outputPath: nil,
            host: host
        )
        try executor.executeChecked(spec)
        return LiveActionReceipt(
            ok: true,
            platform: .web,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: "Executed Web '\(action.actionName)' action.",
            commands: [spec.displayString]
        )
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let host = sessionHost(session)
        let url = try resolveWebURL(
            deepLink: session?.metadata["currentURL"] ?? session?.metadata["baseURL"] ?? "http://127.0.0.1:3000",
            session: session
        )
        let viewport = resolveViewport(session: session)
        let theme = session?.metadata["theme"].flatMap(LiveTheme.parse) ?? .light
        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let spec = try buildPlaywrightActionCommand(
            url: url,
            theme: theme,
            viewportWidth: viewport.width,
            viewportHeight: viewport.height,
            actionPayload: ["kind": "capture"],
            outputPath: outputPath,
            host: host
        )
        try executor.executeChecked(spec)
        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        guard bytes > pngSignature.count,
              let head = try? Data(contentsOf: outURL, options: [.mappedIfSafe]),
              head.starts(with: pngSignature) else {
            throw LiveRuntimeError.ioFailed("Web capture for '\(url)' did not produce a valid PNG file at '\(outputPath)' (bytes=\(bytes)).")
        }
        return LiveCaptureReceipt(
            ok: true,
            platform: .web,
            routeId: session?.metadata["routeId"],
            theme: theme,
            fixture: session?.metadata["fixture"],
            outputPath: outputPath,
            bytes: bytes,
            commands: [spec.displayString],
            note: "Captured Web frame for '\(url)' (\(viewport.width)x\(viewport.height), theme=\(theme.rawValue))."
        )
    }

    // MARK: - Command Builders (Public for Deterministic Unit Tests)

    public func buildPlaywrightActionCommand(
        url: String,
        theme: LiveTheme,
        viewportWidth: Int,
        viewportHeight: Int,
        actionPayload: [String: String],
        outputPath: String?,
        host: String?
    ) throws -> RuntimeCommandSpec {
        let safeURL = try RuntimeInputSanitizer.validateDeepLink(url)
        var config: [String: Any] = [
            "url": safeURL,
            "colorScheme": theme.rawValue,
            "viewport": ["width": viewportWidth, "height": viewportHeight],
            "action": actionPayload,
        ]
        if let outputPath {
            config["outputPath"] = outputPath
        }
        let jsonData = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
        let jsonString = String(data: jsonData, encoding: .utf8) ?? "{}"

        // Fixed, non-interpolated Node script that parses JSON solely from process.argv[1].
        let script = """
        const cfg = JSON.parse(process.argv[1]);
        (async () => {
          const { chromium } = require('playwright');
          const browser = await chromium.launch({ headless: true });
          try {
            const context = await browser.newContext({
              viewport: cfg.viewport,
              colorScheme: cfg.colorScheme
            });
            const page = await context.newPage();
            await page.goto(cfg.url, { waitUntil: 'load', timeout: 20000 });
            if (cfg.outputPath && typeof page.waitForLoadState === 'function') {
              await page.waitForLoadState('networkidle', { timeout: 3000 }).catch(() => {});
              await page.waitForTimeout(250);
            }
            const act = cfg.action || {};
            if (act.kind === 'tap') {
              if (act.target) { await page.locator(act.target).first().click(); }
              else if (act.x && act.y) { await page.mouse.click(Number(act.x), Number(act.y)); }
            } else if (act.kind === 'type') {
              if (act.target) { await page.locator(act.target).first().fill(act.text || ''); }
              else { await page.keyboard.type(act.text || ''); }
            } else if (act.kind === 'key') {
              await page.keyboard.press(act.name || 'Enter');
            } else if (act.kind === 'swipe') {
              const x1 = Number(act.x1 || 0), y1 = Number(act.y1 || 0);
              const x2 = Number(act.x2 || 0), y2 = Number(act.y2 || 0);
              const dur = Math.min(30000, Math.max(0, Number(act.durationMs ?? 250)));
              const steps = Math.max(1, Math.min(60, Math.round(dur / 16) || 1));
              await page.mouse.move(x1, y1);
              await page.mouse.down();
              const startTime = Date.now();
              for (let i = 1; i <= steps; i++) {
                const remaining = startTime + (dur * i) / steps - Date.now();
                if (remaining > 0) { await page.waitForTimeout(remaining); }
                const t = i / steps;
                await page.mouse.move(x1 + (x2 - x1) * t, y1 + (y2 - y1) * t);
              }
              await page.mouse.up();
            }
            if (cfg.outputPath) {
              await page.screenshot({ path: cfg.outputPath, fullPage: true });
            }
          } finally {
            await browser.close();
          }
        })().catch((err) => { console.error(err.message || err); process.exit(1); });
        """

        let localSpec = RuntimeCommandSpec(
            executable: "node",
            arguments: ["-e", script, jsonString]
        )
        return try SSHCommandBuilder.wrap(localSpec, host: host)
    }

    // MARK: - Private Helpers

    private func probePlaywright(host: String?, prober: ToolProber) -> LiveToolProbe {
        let direct = prober.probeTool("playwright", versionArgs: ["--version"], host: host)
        if direct.available {
            return direct
        }
        // Fallback: check if `node -e "require.resolve('playwright')"` succeeds
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(
                    executable: "node",
                    arguments: ["-e", "console.log(require('playwright/package.json').version)"]
                ),
                host: host
            )
            let out = try executor.execute(spec)
            let ver = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            if out.exitCode == 0, !ver.isEmpty {
                return LiveToolProbe(tool: "playwright", available: true, path: "node:playwright", version: ver)
            }
        } catch {}
        return LiveToolProbe(tool: "playwright", available: false)
    }

    private func resolveWebURL(deepLink: String, session: LiveSession?) throws -> String {
        let trimmed = try RuntimeInputSanitizer.validateDeepLink(deepLink)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return trimmed
        }
        let rawBase = session?.metadata["baseURL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (rawBase?.isEmpty == false) ? rawBase! : "http://127.0.0.1:3000"
        return RouteManifest.resolveURL(deepLink: trimmed, againstWebBaseURL: base)
    }

    private func resolveViewport(session: LiveSession?) -> (width: Int, height: Int) {
        if let wStr = session?.metadata["viewportWidth"], let hStr = session?.metadata["viewportHeight"],
           let w = Int(wStr), let h = Int(hStr), w > 0, h > 0 {
            return (w, h)
        }
        return (session?.posture ?? .desktop).defaultViewport
    }

    private func buildInputPayload(_ action: LiveInputAction) throws -> [String: String] {
        switch action {
        case .tap(let x, let y, let target):
            var dict = ["kind": "tap"]
            if let target, !target.isEmpty { dict["target"] = target }
            if let x, let y {
                dict["x"] = "\(x)"
                dict["y"] = "\(y)"
            }
            guard dict["target"] != nil || (dict["x"] != nil && dict["y"] != nil) else {
                throw LiveRuntimeError.invalidInput("Web tap requires either --target or both --x and --y.")
            }
            return dict
        case .type(let text, let target):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            var dict = ["kind": "type", "text": clean]
            if let target, !target.isEmpty { dict["target"] = target }
            return dict
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateTextInput(name)
            return ["kind": "key", "name": clean]
        case .swipe(let x1, let y1, let x2, let y2, let durationMs):
            return [
                "kind": "swipe",
                "x1": "\(x1)", "y1": "\(y1)",
                "x2": "\(x2)", "y2": "\(y2)",
                "durationMs": "\(durationMs ?? 250)",
            ]
        case .posture(let p):
            return ["kind": "posture", "posture": p.rawValue]
        case .wait(let ms):
            return ["kind": "wait", "durationMs": "\(ms)"]
        }
    }

    private func resolvedHostLabel(_ host: String?) throws -> String {
        guard let clean = normalizedRemoteHost(host) else {
            return "local"
        }
        return try RuntimeInputSanitizer.validateRemoteHost(clean)
    }
}
