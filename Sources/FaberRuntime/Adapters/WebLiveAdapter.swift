import FaberProtocol
import Darwin
import Foundation

/// Tier 1 Web live surface adapter driven by Playwright (Node.js) via a persistent local browser
/// daemon (`~/.faber/web-daemon/`) supporting `chromium` and `webkit`, `prefers-color-scheme` theme emulation,
/// viewport/posture resizing, semantic target resolution, DOM/ARIA `ax-tree`, interaction, and screenshot capture.
public struct WebLiveAdapter: LiveSurfaceAdapter {
    public let platform: LivePlatform = .web
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor
    public let daemonDirectory: URL
    public let usePersistentDaemon: Bool

    public static var defaultDaemonDirectory: URL {
        FaberPaths.webDaemonDirectory
    }

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        daemonDirectory: URL? = nil,
        usePersistentDaemon: Bool = true
    ) {
        self.executor = executor
        self.daemonDirectory = (daemonDirectory ?? Self.defaultDaemonDirectory).standardizedFileURL
        self.usePersistentDaemon = usePersistentDaemon
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = normalizedHostLabel(host)
        let nodeProbe = prober.probeTool("node", versionArgs: ["--version"], host: host)
        let playwrightProbe = probePlaywright(host: host, prober: prober)
        let available = nodeProbe.available && playwrightProbe.available
        let daemonRunning = (host == nil) && readDaemonState() != nil
        let note: String? = available
            ? "Playwright + Node.js ready (chromium & webkit, \(daemonRunning ? "persistent daemon active" : "persistent daemon on-demand"))."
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

    public static func resolveWebRemoteKind(
        host: String?,
        metadata: [String: String]
    ) -> WebRemoteKind? {
        if let raw = metadata["webRemoteKind"], let parsed = WebRemoteKind.parse(raw) {
            return parsed
        }
        guard let host, !host.isEmpty, host != "local" else { return nil }
        return .remoteBrowser
    }

    public func effectiveSSHHost(for session: LiveSession?) -> String? {
        let rawHost = sessionHost(session)
        guard let rawHost else { return nil }
        if Self.resolveWebRemoteKind(host: rawHost, metadata: session?.metadata ?? [:]) == .remoteURL {
            // `remote_url` runs Playwright locally against the remote LAN URL (no SSH wrapper).
            return nil
        }
        return rawHost
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        guard options.launchArgs?.isEmpty != false else {
            throw LiveRuntimeError.invalidInput("Web runner does not support custom launchArgs.")
        }
        let hostLabel = try resolvedHostLabel(options.host)
        let posture = options.posture ?? .desktop
        let defaultSize = posture.defaultViewport
        let width = options.viewportWidth ?? defaultSize.width
        let height = options.viewportHeight ?? defaultSize.height
        let baseURL = options.baseURL ?? "http://127.0.0.1:3000"
        _ = try RuntimeInputSanitizer.validateDeepLink(baseURL)

        let resolved = try Self.resolvePreviewBrowser(options.device)

        var metadata: [String: String] = [
            "baseURL": baseURL,
            "viewportWidth": "\(width)",
            "viewportHeight": "\(height)",
            "browser": resolved.engine,
            "engineLabel": resolved.engineLabel,
            "captureMode": "preview",
        ]
        if let posture = options.posture {
            metadata["posture"] = posture.rawValue
        }
        if let webKind = MachinesRegistry.loadOrDefault().document.resolvedWebRemoteKind() {
            metadata["webRemoteKind"] = webKind.rawValue
        } else if hostLabel != "local" {
            metadata["webRemoteKind"] = WebRemoteKind.remoteBrowser.rawValue
        }

        return LiveSession(
            sessionId: "web-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .web,
            device: resolved.engine,
            posture: posture,
            host: hostLabel,
            status: "ready",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        let stoppedDaemon = try terminateLocalDaemonIfRunning(local: cleanHost == nil)
        return LiveActionReceipt(
            ok: true,
            platform: .web,
            sessionId: sessionId,
            action: "stop",
            detail: stoppedDaemon
                ? "Stopped Web live session '\(sessionId)' and persistent Playwright daemon."
                : "Stopped Web live session '\(sessionId)'.",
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
        let host = effectiveSSHHost(for: session)
        let viewport = resolveViewport(session: session)
        let browser = try resolveBrowser(session: session)
        let spec = try buildPlaywrightActionCommand(
            url: url,
            theme: theme ?? .light,
            viewportWidth: viewport.width,
            viewportHeight: viewport.height,
            browser: browser,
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
            detail: "Navigated Web surface to '\(url)' (browser=\(browser), theme=\((theme ?? .light).rawValue)).",
            commands: [spec.displayString]
        )
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        let host = effectiveSSHHost(for: session)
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
        let browser = try resolveBrowser(session: session)
        let payload = try buildInputPayload(action)
        let theme = session?.metadata["theme"].flatMap(LiveTheme.parse) ?? .light

        let spec = try buildPlaywrightActionCommand(
            url: url,
            theme: theme,
            viewportWidth: viewport.width,
            viewportHeight: viewport.height,
            browser: browser,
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
            detail: "Executed Web '\(action.actionName)' action (\(browser)).",
            commands: [spec.displayString]
        )
    }

    public func axTree(
        maxDepth: Int? = nil,
        session: LiveSession?
    ) throws -> LiveAXTreeReceipt {
        let host = effectiveSSHHost(for: session)
        let url = try resolveWebURL(
            deepLink: session?.metadata["currentURL"] ?? session?.metadata["baseURL"] ?? "http://127.0.0.1:3000",
            session: session
        )
        let viewport = resolveViewport(session: session)
        let theme = session?.metadata["theme"].flatMap(LiveTheme.parse) ?? .light
        let browser = try resolveBrowser(session: session)
        let clampedDepth = max(1, min(16, maxDepth ?? 8))
        let spec = try buildPlaywrightActionCommand(
            url: url,
            theme: theme,
            viewportWidth: viewport.width,
            viewportHeight: viewport.height,
            browser: browser,
            actionPayload: ["kind": "ax-tree", "maxDepth": "\(clampedDepth)"],
            outputPath: nil,
            host: host
        )
        let out = try executor.executeChecked(spec)
        let root = try Self.parseAXTreeJSON(out.stdout, maxDepth: clampedDepth)
        return LiveAXTreeReceipt(
            ok: true,
            platform: .web,
            host: normalizedHostLabel(host),
            process: browser,
            title: url,
            tree: root,
            commands: [spec.displayString]
        )
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let host = effectiveSSHHost(for: session)
        let url = try resolveWebURL(
            deepLink: session?.metadata["currentURL"] ?? session?.metadata["baseURL"] ?? "http://127.0.0.1:3000",
            session: session
        )
        let viewport = resolveViewport(session: session)
        let theme = session?.metadata["theme"].flatMap(LiveTheme.parse) ?? .light
        let browser = try resolveBrowser(session: session)
        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let spec = try buildPlaywrightActionCommand(
            url: url,
            theme: theme,
            viewportWidth: viewport.width,
            viewportHeight: viewport.height,
            browser: browser,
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
        browser: String? = nil,
        actionPayload: [String: String],
        outputPath: String?,
        host: String?
    ) throws -> RuntimeCommandSpec {
        let safeURL = try RuntimeInputSanitizer.validateDeepLink(url)
        let resolved = try Self.resolvePreviewBrowser(browser)
        let normalizedBrowser = resolved.engine
        let enableDaemon = usePersistentDaemon && (host == nil)
        var config: [String: Any] = [
            "url": safeURL,
            "colorScheme": theme.rawValue,
            "viewport": ["width": viewportWidth, "height": viewportHeight],
            "deviceScaleFactor": 2,
            "browser": normalizedBrowser,
            "engineLabel": resolved.engineLabel,
            "action": actionPayload,
            "daemonDir": daemonDirectory.path,
            "persistent": enableDaemon,
            "ownerPid": Int(getpid()),
        ]
        if let outputPath {
            config["outputPath"] = outputPath
        }
        let jsonData = try JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
        let jsonString = String(data: jsonData, encoding: .utf8) ?? "{}"

        // Fixed, non-interpolated Node client supporting persistent Playwright daemon reuse
        // (for real local Playwright sessions) with automatic inline fallback for mocked/remote runs.
        let script = """
        const cfg = JSON.parse(process.argv[1]);
        const fs = require('fs');
        const path = require('path');
        const http = require('http');
        const crypto = require('crypto');
        const { spawn } = require('child_process');

        async function resolveTargetLocator(page, target) {
          const css = page.locator(target).first();
          try { if (await css.count() > 0) return css; } catch {}
          for (const role of ['button', 'link', 'textbox', 'menuitem', 'tab', 'checkbox', 'switch']) {
            const byRole = page.getByRole(role, { name: target }).first();
            try { if (await byRole.count() > 0) return byRole; } catch {}
          }
          for (const candidate of [
            page.getByLabel(target).first(),
            page.getByPlaceholder(target).first(),
            page.getByText(target).first(),
          ]) {
            try { if (await candidate.count() > 0) return candidate; } catch {}
          }
          return css;
        }

        async function collectAXTree(page, maxDepth) {
          const depthLimit = Math.max(1, Math.min(16, Number(maxDepth || 8)));
          return await page.evaluate((limit) => {
            function roleFor(el) {
              const explicit = el.getAttribute('role');
              if (explicit) return explicit;
              const tag = (el.tagName || '').toLowerCase();
              const map = { button: 'button', a: 'link', input: 'textbox', textarea: 'textbox', select: 'combobox', nav: 'navigation', main: 'main', header: 'banner', footer: 'contentinfo', h1: 'heading', h2: 'heading', h3: 'heading' };
              return map[tag] || tag || 'element';
            }
            function nameFor(el) {
              return (el.getAttribute('aria-label') || el.getAttribute('alt') || el.getAttribute('placeholder') || el.getAttribute('title') || (el.innerText || '').trim().split('\\n')[0] || '').slice(0, 120);
            }
            function walk(el, depth) {
              const rect = el.getBoundingClientRect ? el.getBoundingClientRect() : { x: 0, y: 0, width: 0, height: 0 };
              const children = [];
              if (depth < limit && el.children) {
                for (let i = 0; i < el.children.length && children.length < 48; i++) {
                  const child = walk(el.children[i], depth + 1);
                  if (child.bounds.width > 0 || child.bounds.height > 0 || child.children.length > 0 || child.name) {
                    children.push(child);
                  }
                }
              }
              return {
                automationId: el.id || el.getAttribute('data-testid') || el.getAttribute('name') || '',
                name: nameFor(el),
                controlType: roleFor(el),
                bounds: { x: Math.round(rect.x), y: Math.round(rect.y), width: Math.round(rect.width), height: Math.round(rect.height) },
                isEnabled: !el.disabled && el.getAttribute('aria-disabled') !== 'true',
                hasKeyboardFocus: document.activeElement === el,
                children
              };
            }
            return walk(document.body || document.documentElement, 1);
          }, depthLimit);
        }

        async function executeOnPage(page, cfg, forceGoto) {
          if (forceGoto || (cfg.action && cfg.action.kind === 'navigate')) {
            await page.goto(cfg.url, { waitUntil: 'load', timeout: 20000 });
          }
          if (cfg.outputPath && typeof page.waitForLoadState === 'function') {
            await page.waitForLoadState('networkidle', { timeout: 3000 }).catch(() => {});
            await page.waitForTimeout(150);
          }
          const act = cfg.action || {};
          if (act.kind === 'tap') {
            if (act.target) {
              const loc = await resolveTargetLocator(page, act.target);
              await loc.click({ timeout: 5000 });
            } else if (act.x && act.y) {
              await page.mouse.click(Number(act.x), Number(act.y));
            }
          } else if (act.kind === 'type') {
            if (act.target) {
              const loc = await resolveTargetLocator(page, act.target);
              await loc.fill(act.text || '', { timeout: 5000 });
            } else {
              await page.keyboard.type(act.text || '');
            }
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
          } else if (act.kind === 'scroll' && page.mouse && typeof page.mouse.wheel === 'function') {
            await page.mouse.wheel(Number(act.dx || 0), Number(act.dy || 0));
          } else if (act.kind === 'ax-tree') {
            const tree = await collectAXTree(page, act.maxDepth || 8);
            return { tree };
          }
          if (cfg.outputPath) {
            await page.screenshot({ path: cfg.outputPath, fullPage: true });
          }
          return { ok: true };
        }

        \(Self.daemonRequest)

        function daemonSource() {
          return [
            "const http = require('http');",
            "const fs = require('fs');",
            "const path = require('path');",
            "const crypto = require('crypto');",
            "const pw = require('playwright');",
            "const daemonDir = process.argv[2];",
            "const statePath = path.join(daemonDir, 'daemon.json');",
            "const token = crypto.randomBytes(16).toString('hex');",
            "let state = { browser: null, browserName: null, context: null, page: null, colorScheme: null, viewport: null, currentUrl: null, requestedUrl: null };",
            "let idleTimer = null;",
            "function bumpIdle() { if (idleTimer) clearTimeout(idleTimer); idleTimer = setTimeout(async () => { try { if (state.browser) await state.browser.close(); } catch {} try { fs.unlinkSync(statePath); } catch {} process.exit(0); }, 900000); }",
            resolveTargetLocator.toString(),
            collectAXTree.toString(),
            executeOnPage.toString(),
            "async function ensurePage(cfg) {",
            "  const bName = cfg.browser === 'webkit' ? 'webkit' : 'chromium';",
            "  if (!state.browser || state.browserName !== bName || !state.browser.isConnected()) {",
            "    if (state.browser) await state.browser.close().catch(() => {});",
            "    state.browser = await pw[bName].launch({ headless: true });",
            "    state.browserName = bName;",
            "    state.context = null; state.page = null; state.currentUrl = null; state.requestedUrl = null;",
            "  }",
            "  const vpChanged = !state.viewport || state.viewport.width !== cfg.viewport.width || state.viewport.height !== cfg.viewport.height;",
            "  if (!state.context || state.colorScheme !== cfg.colorScheme) {",
            "    if (state.context) await state.context.close().catch(() => {});",
            "    state.context = await state.browser.newContext({ viewport: cfg.viewport, colorScheme: cfg.colorScheme, deviceScaleFactor: cfg.deviceScaleFactor || 2 });",
            "    state.page = await state.context.newPage();",
            "    state.colorScheme = cfg.colorScheme; state.viewport = cfg.viewport; state.currentUrl = null; state.requestedUrl = null;",
            "  } else if (vpChanged && state.page) {",
            "    await state.page.setViewportSize(cfg.viewport);",
            "    state.viewport = cfg.viewport;",
            "  }",
            "  const needGoto = !state.requestedUrl || state.requestedUrl !== cfg.url || (cfg.action && cfg.action.kind === 'navigate');",
            "  const result = await executeOnPage(state.page, cfg, needGoto);",
            "  state.requestedUrl = cfg.url;",
            "  state.currentUrl = state.page.url ? (state.page.url() || cfg.url) : cfg.url;",
            "  return result;",
            "}",
            "let queue = Promise.resolve();",
            "const server = http.createServer((req, res) => {",
            "  if (req.headers.authorization !== 'Bearer ' + token) { res.writeHead(401); res.end('{}'); return; }",
            "  bumpIdle();",
            "  if (req.url === '/health') { res.writeHead(200, {'Content-Type':'application/json'}); res.end(JSON.stringify({ ok: true, pid: process.pid })); return; }",
            "  if (req.url === '/shutdown') { res.writeHead(200, {'Content-Type':'application/json'}); res.end(JSON.stringify({ ok: true })); setTimeout(async () => { if (state.browser) await state.browser.close().catch(() => {}); try { fs.unlinkSync(statePath); } catch {} process.exit(0); }, 20); return; }",
            "  let body = ''; req.on('data', c => body += c);",
            "  req.on('end', () => {",
            "    queue = queue.then(async () => {",
            "      const cfg = JSON.parse(body || '{}');",
            "      const result = await ensurePage(cfg);",
            "      res.writeHead(200, {'Content-Type':'application/json'});",
            "      res.end(JSON.stringify(result || { ok: true }));",
            "    }).catch((err) => {",
            "      res.writeHead(500, {'Content-Type':'application/json'});",
            "      res.end(JSON.stringify({ error: err.message || String(err) }));",
            "    });",
            "  });",
            "});",
            "server.listen(0, '127.0.0.1', () => {",
            "  fs.mkdirSync(daemonDir, { recursive: true });",
            "  const ownerPid = Number(process.env.FABER_OWNER_PID || 0) || null;",
            "  const info = { pid: process.pid, ownerPid, port: server.address().port, token, version: 1 };",
            "  fs.writeFileSync(statePath, JSON.stringify(info));",
            "  bumpIdle();",
            "});"
          ].join('\\n');
        }

        function outcomeUnknown(message) {
          return {
            ok: false,
            code: 'OUTCOME_UNKNOWN',
            retry: 'never',
            dispatch: 'unknown',
            effect: 'unknown',
            error: message
          };
        }

        async function execOnce(info, cfg) {
          let resp;
          try {
            resp = await httpReq(info.port, info.token, '/exec', cfg);
          } catch (err) {
            return outcomeUnknown(String(err && err.message || err));
          }
          if (!resp || resp.status !== 200) {
            const detail = (resp && resp.json && (resp.json.error || resp.json.message)) || 'Daemon exec error';
            return outcomeUnknown(String(detail));
          }
          return resp.json;
        }

        async function execViaDaemon(cfg) {
          const daemonDir = cfg.daemonDir;
          const statePath = path.join(daemonDir, 'daemon.json');
          const scriptPath = path.join(daemonDir, 'faber-web-daemon.cjs');
          let info = null;
          try { info = JSON.parse(fs.readFileSync(statePath, 'utf8')); } catch {}
          if (info && info.port && info.token) {
            let healthy = false;
            try {
              const h = await httpReq(info.port, info.token, '/health', null);
              healthy = h.status === 200 && h.json && h.json.ok === true;
            } catch {}
            if (healthy) {
              return await execOnce(info, cfg);
            }
          }
          fs.mkdirSync(daemonDir, { recursive: true });
          fs.writeFileSync(scriptPath, daemonSource());
          const daemonEnv = Object.assign({}, process.env, { FABER_OWNER_PID: String(cfg.ownerPid || process.ppid || 0) });
          const child = spawn(process.execPath, [scriptPath, daemonDir], { detached: true, stdio: 'ignore', env: daemonEnv });
          child.unref();
          for (let attempt = 0; attempt < 40; attempt++) {
            await new Promise(r => setTimeout(r, 75));
            try {
              info = JSON.parse(fs.readFileSync(statePath, 'utf8'));
            } catch { info = null; }
            if (!(info && info.port && info.token)) continue;
            let healthy = false;
            try {
              const h = await httpReq(info.port, info.token, '/health', null);
              healthy = h.status === 200 && h.json && h.json.ok === true;
            } catch { healthy = false; }
            if (!healthy) continue;
            return await execOnce(info, cfg);
          }
          return null;
        }

        (async () => {
          const pw = require('playwright');
          const bName = cfg.browser;
          if (bName !== 'chromium' && bName !== 'webkit') {
            throw new Error('USAGE_ERROR: Unsupported Playwright preview engine: ' + String(bName));
          }
          const engine = pw[bName];
          if (!engine) {
            throw new Error('Playwright preview engine unavailable: ' + bName);
          }
          const canPersist = Boolean(cfg.persistent && cfg.daemonDir && engine && typeof engine.executablePath === 'function');
          if (canPersist) {
            const daemonResult = await execViaDaemon(cfg);
            if (daemonResult) {
              if (daemonResult.code === 'OUTCOME_UNKNOWN') {
                console.error(JSON.stringify(daemonResult));
                process.exit(1);
              }
              if (daemonResult.tree) console.log(JSON.stringify(daemonResult.tree));
              return;
            }
          }
          const browser = await engine.launch({ headless: true });
          try {
            const context = await browser.newContext({
              viewport: cfg.viewport,
              colorScheme: cfg.colorScheme,
              deviceScaleFactor: cfg.deviceScaleFactor || 2
            });
            const page = await context.newPage();
            const result = await executeOnPage(page, cfg, true);
            if (result && result.tree) {
              console.log(JSON.stringify(result.tree));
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

    public static func parseAXTreeJSON(_ data: Data, maxDepth: Int = 8) throws -> LiveAXNode {
        let rawText = String(data: data, encoding: .utf8) ?? ""
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") else {
            throw LiveRuntimeError.ioFailed("Web ax-tree output did not contain a JSON tree object.")
        }
        let jsonData = Data(trimmed[start...end].utf8)
        do {
            let decoded = try JSONDecoder().decode(LiveAXNode.self, from: jsonData)
            return decoded.clipped(toMaxDepth: maxDepth)
        } catch {
            throw LiveRuntimeError.ioFailed("Failed to decode Web ax-tree JSON: \(error.localizedDescription)")
        }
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

    /// Strict browser selector for the Playwright preview adapter.
    /// Legacy calls omitting `browser` (nil or empty) retain the preview default (`chromium`)
    /// with an explicit engine label. Explicit unknown or branded product names are NEVER
    /// silently coerced to Chromium.
    public static func resolvePreviewBrowser(
        _ raw: String?
    ) throws -> (engine: String, engineLabel: String, defaulted: Bool) {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = trimmed.lowercased()
        switch AdapterWorkflow.previewEngine(
            blank: lower.isEmpty, chromium: lower == "chromium", webkit: lower == "webkit",
            branded: ["safari", "chrome", "firefox", "web-safari", "web-chrome", "web-firefox"].contains(lower)
        ) {
        case .defaulted: return ("chromium", "playwright-chromium", true)
        case .chromium: return ("chromium", "playwright-chromium", false)
        case .webkit: return ("webkit", "playwright-webkit", false)
        case .branded:
            throw LiveRuntimeError.invalidInput(
                "USAGE_ERROR: Branded browser '\(trimmed)' requires formal W3C WebDriver verification (safaridriver/chromedriver/geckodriver) and is never silently mapped to Playwright Chromium."
            )
        case .unknown:
            throw LiveRuntimeError.invalidInput(
                "USAGE_ERROR: Unknown browser '\(trimmed)'. Allowed Playwright preview engines: chromium, webkit. Formal desktop products: safari, chrome, firefox via W3C WebDriver."
            )
        }
    }

    private func resolveBrowser(session: LiveSession?) throws -> String {
        let candidate = session?.metadata["browser"] ?? session?.device
        return try Self.resolvePreviewBrowser(candidate).engine
    }

    private struct WebDaemonState: Codable {
        let pid: Int32
        let port: Int
        let token: String
    }

    private func readDaemonState() -> WebDaemonState? {
        let stateURL = daemonDirectory.appendingPathComponent("daemon.json", isDirectory: false)
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(WebDaemonState.self, from: data),
              state.pid > 0,
              Darwin.kill(state.pid, 0) == 0 else {
            return nil
        }
        return state
    }

    private static let daemonRequest = """
        function httpReq(port, token, reqPath, body) {
          return new Promise((resolve, reject) => {
            const data = body ? JSON.stringify(body) : '';
            const req = http.request({
              hostname: '127.0.0.1',
              port,
              path: reqPath,
              method: body ? 'POST' : 'GET',
              headers: {
                'Authorization': 'Bearer ' + token,
                'Content-Type': 'application/json',
                'Content-Length': Buffer.byteLength(data),
              },
              timeout: 25000,
            }, (res) => {
              let raw = '';
              res.on('data', (c) => { raw += c; });
              res.on('end', () => {
                try { resolve({ status: res.statusCode, json: JSON.parse(raw || '{}') }); }
                catch { resolve({ status: res.statusCode, json: { error: raw } }); }
              });
            });
            req.on('error', reject);
            req.on('timeout', () => { req.destroy(new Error('Daemon request timed out')); });
            if (data) req.write(data);
            req.end();
          });
        }
        """

    private func terminateLocalDaemonIfRunning(local: Bool) throws -> Bool {
        let stateURL = daemonDirectory.appendingPathComponent("daemon.json", isDirectory: false)
        let stored = local && usePersistentDaemon && FileManager.default.fileExists(atPath: stateURL.path)
        let data = stored ? try Data(contentsOf: stateURL) : nil
        let state = try data.map { try JSONDecoder().decode(WebDaemonState.self, from: $0) }
        let alive = state.map { $0.pid > 0 && (Darwin.kill($0.pid, 0) == 0 || errno != ESRCH) } ?? false
        switch AdapterWorkflow.daemonStop(local: local, persistent: usePersistentDaemon, stored: stored, alive: alive) {
        case .ignore: return false
        case .stale:
            if try Data(contentsOf: stateURL) == data { try FileManager.default.removeItem(at: stateURL) }
            return false
        case .shutdown: break
        }
        guard let state, (1...65535).contains(state.port), !state.token.isEmpty else {
            throw LiveRuntimeError.ioFailed("Invalid local Playwright daemon state.")
        }
        // A PID can be reused. Only the daemon can acknowledge and retire its own state.
        let script = """
        const fs = require('fs');
        const http = require('http');
        \(Self.daemonRequest)
        (async () => {
          const file = process.argv[1];
          const info = JSON.parse(fs.readFileSync(file, 'utf8'));
          if (info.pid !== Number(process.argv[2]) || info.port !== Number(process.argv[3])) process.exit(1);
          const h = await httpReq(info.port, info.token, '/health', null);
          if (h.status !== 200 || h.json.ok !== true || h.json.pid !== info.pid) process.exit(1);
          const r = await httpReq(info.port, info.token, '/shutdown', null);
          if (r.status !== 200 || r.json.ok !== true) process.exit(1);
          for (let i = 0; i < 100 && fs.existsSync(file); i++) {
            await new Promise(resolve => setTimeout(resolve, 30));
          }
          console.log('ack');
        })().catch(() => process.exit(1));
        """
        let reply = try executor.execute(RuntimeCommandSpec(
            executable: "node", arguments: ["-e", script, stateURL.path, String(state.pid), String(state.port)]
        ))
        guard AdapterWorkflow.daemonConfirm(
            ack: reply.exitCode == 0 && reply.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "ack",
            retired: !FileManager.default.fileExists(atPath: stateURL.path)
        ) else {
            throw LiveRuntimeError.ioFailed("Could not confirm shutdown of the local Playwright daemon.")
        }
        return true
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

    /// Issues a bounded loopback `/shutdown` request to the persistent Playwright `web-daemon`
    /// stored inside `daemonDir` if it is owned by `ownerPID` (or unowned/legacy).
    @discardableResult
    public static func shutdownOwnedDaemon(
        in daemonDir: URL,
        ownerPID: Int32? = nil,
        timeout: TimeInterval = 2.0
    ) -> Bool {
        let stateURL = daemonDir.appendingPathComponent("daemon.json", isDirectory: false)
        guard let data = try? Data(contentsOf: stateURL),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let port = (obj["port"] as? NSNumber)?.intValue, (1...65535).contains(port),
              let token = obj["token"] as? String, !token.isEmpty else {
            return false
        }
        if let ownerPID,
           let recordedOwner = (obj["ownerPid"] as? NSNumber)?.int32Value,
           recordedOwner > 0,
           recordedOwner != ownerPID {
            return false
        }
        let pid = (obj["pid"] as? NSNumber)?.int32Value
        guard let url = URL(string: "http://127.0.0.1:\(port)/shutdown") else {
            return false
        }
        var request = URLRequest(url: url, timeoutInterval: max(0.25, timeout))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let sem = DispatchSemaphore(value: 0)
        final class BoolBox: @unchecked Sendable { var value = false }
        let okBox = BoolBox()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = max(0.25, timeout)
        config.timeoutIntervalForResource = max(0.25, timeout)
        let session = URLSession(configuration: config)
        session.dataTask(with: request) { _, response, _ in
            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                okBox.value = true
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + max(0.25, timeout))
        session.invalidateAndCancel()
        if let pid, pid > 0 {
            let deadline = Date().addingTimeInterval(min(1.0, max(0.2, timeout)))
            while Darwin.kill(pid, 0) == 0 && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if Darwin.kill(pid, 0) != 0 && errno == ESRCH {
                try? FileManager.default.removeItem(at: stateURL)
            }
        } else if okBox.value {
            try? FileManager.default.removeItem(at: stateURL)
        }
        return okBox.value
    }
}
