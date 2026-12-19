import FaberProtocol
import Foundation

/// One persistent page per preview column. The helper dispatches independent
/// sessions concurrently and serializes changes to the same page.
public actor ParityPreviewDriver {
    public init() {}

    public func perform(_ command: ParityCommand) async throws -> ParitySurface? {
        #if FABER_APP_STORE
        throw WebTransportFault.unavailable("Playwright preview is excluded from the App Store build.")
        #else
        // Actor reentry during a helper request must not let a close erase a newer open.
        let running = bridge?.isRunning == true
        let plan = BrowserRuntime.helper(busy: inFlight.contains(command.session), running: running,
            known: sessions.contains(command.session), opening: command.action == .open,
            closing: command.action == .close)
        guard plan != .busy else {
            throw WebTransportFault.unavailable("Preview session is busy. Retry after the current request finishes.")
        }
        inFlight.insert(command.session)
        defer { inFlight.remove(command.session) }
        if !running {
            bridge = nil
            sessions.removeAll()
        }
        switch plan {
        case .closed: return nil
        case .missing, .busy: throw WebTransportFault.unavailable(Self.reopen)
        case .launch:
            let launch = try override ?? Self.launch(environment: ProcessInfo.processInfo.environment)
            bridge = try PlaywrightBridge(launch: launch)
            fallthrough
        case .open: sessions.insert(command.session)
        case .dispatch: break
        }
        guard let helper = bridge else { throw WebTransportFault.unavailable(Self.reopen) }
        defer {
            if helper === bridge && sessions.isEmpty { bridge = nil }
        }
        let data: Data
        do {
            data = try await helper.request(command)
            if command.action == .close && helper === bridge { sessions.remove(command.session) }
        } catch {
            if helper === bridge && (command.action == .open || command.action == .navigate) {
                sessions.remove(command.session)
            }
            let ended = await helper.outputEnded
            if !helper.isRunning || ended {
                if bridge === helper { bridge = nil }
                if command.action == .close { return nil }
                if command.action != .open { throw WebTransportFault.unavailable(Self.reopen) }
                throw WebTransportFault.unavailable(Self.isLocal ? Self.localSetup : Self.containerSetup)
            }
            throw error
        }
        return try JSONDecoder().decode(Reply.self, from: data).surface
        #endif
    }

    #if !FABER_APP_STORE
    private struct Reply: Decodable { var surface: ParitySurface? }
    private var bridge: PlaywrightBridge?
    private var sessions = Set<String>()
    private var inFlight = Set<String>()
    private var override: PlaywrightBridge.Launch?
    private static var isLocal: Bool { ProcessInfo.processInfo.environment["FABER_PARITY_LOCAL_PREVIEW"] == "1" }
    private static let reopen = "Preview session ended. Reopen Web Parity."
    private static let localSetup = "Install Node.js, Playwright and its matching WebKit, Chromium and Firefox binaries on the QA machine."
    private static let containerSetup = "Start Docker Desktop and run docker build -t faber-playwright:local tools/parity-preview, then reopen Web Parity."

    init(testLaunch: PlaywrightBridge.Launch) {
        override = testLaunch
    }

    static func launch(environment: [String: String]) throws -> PlaywrightBridge.Launch {
        let env = environment.filter { ["HOME", "PATH", "TMPDIR", "LANG"].contains($0.key) }
        if environment["FABER_PARITY_LOCAL_PREVIEW"] == "1" {
            guard let node = PlaywrightBridge.resolveNodeExecutable(installedOnly: true) else {
                throw WebTransportFault.unavailable(localSetup)
            }
            let explicit = environment["NODE_PATH"]?.split(separator: ":").map(String.init).first {
                $0.hasPrefix("/") && FileManager.default.fileExists(atPath: "\($0)/playwright/package.json")
            }
            guard let modules = explicit ?? PlaywrightBridge.resolvePlaywrightNodeModules(nearNode: node, installedOnly: true) else {
                throw WebTransportFault.unavailable(localSetup)
            }
            var localEnv = env
            localEnv["PLAYWRIGHT_BROWSERS_PATH"] = environment["PLAYWRIGHT_BROWSERS_PATH"]
            return .init(executable: node, arguments: ["-e", script, "\(modules)/playwright", "qa"], environment: localEnv)
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let tools = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"]
        guard let docker = tools.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw WebTransportFault.unavailable(containerSetup)
        }
        let socket = "\(home)/.docker/run/docker.sock"
        return containerLaunch(docker: docker, socket: FileManager.default.fileExists(atPath: socket) ? socket : "/var/run/docker.sock", env: env)
    }

    static func containerLaunch(docker: String, socket: String, env: [String: String]) -> PlaywrightBridge.Launch {
        .init(executable: docker, arguments: [
            "--host", "unix://\(socket)", "run", "--pull=never", "--rm", "--init", "-i",
            "--add-host", "faber-gateway.test=host-gateway",
            "--user", "pwuser", "--shm-size=1g", "faber-playwright:local",
            "node", "-e", script, "playwright", "container",
        ], environment: env)
    }

    static let script = "const pw = require(process.argv[1]);\n" + operations
    static let operations = #"""
    const local = process.argv[2] === 'qa';
    const pages = new Map(), queues = new Map();
    const guestHost = 'faber-gateway.test';
    const loopback = host => ['localhost', '127.0.0.1', '[::1]'].includes(host);
    function target(value) {
        const url = new URL(value);
        if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password ||
            (local && !loopback(url.hostname))) throw new Error('invalid target');
        return url;
    }
    function reported(value, host) {
        if (!host || !value) return value;
        const url = new URL(value);
        if (url.hostname === guestHost) url.hostname = host;
        return url.href;
    }
    async function close(session) {
        const entry = pages.get(session);
        pages.delete(session);
        if (entry) await entry.browser.close().catch(() => {});
    }
    async function open(cmd, viewport, colorScheme) {
        const browser = await pw[cmd.browser].launch({ headless: true, timeout: 10000 });
        try {
            const context = await browser.newContext({
                viewport, colorScheme, deviceScaleFactor: 1, acceptDownloads: false,
                locale: cmd.locale === 'system' ? undefined : cmd.locale,
                serviceWorkers: local ? 'block' : 'allow',
            });
            context.setDefaultTimeout(6000);
            if (local) {
                // QA pages and their subresources stay on loopback.
                await context.route('**/*', route => {
                    try { target(route.request().url()); } catch { return route.abort(); }
                    return route.continue();
                });
            }
            const page = await context.newPage();
            page.on('popup', popup => popup.close().catch(() => {}));
            const entry = { browser, page, engine: cmd.browser, locale: cmd.locale, theme: cmd.theme };
            pages.set(cmd.session, entry);
            return entry;
        } catch (error) {
            await browser.close().catch(() => {});
            throw error;
        }
    }
    async function perform(cmd) {
        const { session, action, width, height } = cmd;
        if (action === 'close') { await close(session); return null; }
        const url = target(cmd.url);
        const colorScheme = cmd.theme === 'system' ? null : cmd.theme;
        const viewport = { width, height };
        let entry = pages.get(session);
        if (entry && entry.engine !== cmd.browser) throw new Error('engine mismatch');
        if (entry && (!entry.browser.isConnected() || entry.page.isClosed())) {
            await close(session);
            entry = null;
        }
        if (!entry && action !== 'open') throw new Error('missing preview');
        if (entry && entry.locale !== cmd.locale) {
            if (action !== 'open' && action !== 'navigate') throw new Error('invalid locale change');
            await close(session);
            entry = null;
        }
        if (!entry) entry = await open(cmd, viewport, colorScheme);
        const { page, browser } = entry;
        const size = page.viewportSize();
        if (size.width !== width || size.height !== height) await page.setViewportSize(viewport);
        if (entry.theme !== cmd.theme) {
            await page.emulateMedia({ colorScheme });
            entry.theme = cmd.theme;
        }
        let response;
        if (action === 'open' || action === 'navigate') {
            entry.host = !local && loopback(url.hostname) ? url.hostname : null;
            if (entry.host) url.hostname = guestHost;
            response = await page.goto(url.href, { waitUntil: 'domcontentloaded' });
        } else if (action === 'reload') {
            response = await page.reload({ waitUntil: 'domcontentloaded' });
        } else if (action === 'scroll') {
            if (!Number.isFinite(cmd.scroll) || cmd.scroll < 0 || cmd.scroll > 1) throw new Error('invalid scroll');
            await page.evaluate(fraction => {
                const root = document.scrollingElement || document.documentElement;
                window.scrollTo({ top: fraction * Math.max(0, root.scrollHeight - window.innerHeight), behavior: 'instant' });
            }, cmd.scroll);
        }
        if (local) target(page.url());
        if (response) entry.httpWarning = response.status() >= 400 ? 'HTTP ' + response.status() : null;
        const warnings = entry.httpWarning ? [entry.httpWarning] : [];
        // Capture the current page, including HMR and client-side routing. No
        // navigation or network-idle wait during a periodic refresh.
        const measure = () => \#(ParityDOM.measure);
        const before = await page.evaluate(measure);
        const png = await page.screenshot({ type: 'png', scale: 'css' });
        const frame = await page.evaluate(measure);
        if (JSON.stringify(before) !== JSON.stringify(frame)) {
            frame.elements = [];
            warnings.push('Page changed during capture. Refresh before annotating.');
        }
        if (action === 'scroll' && Math.abs(cmd.scroll - frame.scroll) > 0.01 + Number.EPSILON) {
            const percent = value => (value * 100).toFixed(1) + '%';
            warnings.push('Requested scroll ' + percent(cmd.scroll) + ', reached ' + percent(frame.scroll) + '.');
        }
        frame.url = reported(frame.url, entry.host);
        for (const el of frame.elements) if (el.href) el.href = reported(el.href, entry.host);
        return { ...frame, png: png.toString('base64'), version: browser.version(), warnings };
    }

    const rl = require('node:readline').createInterface({ input: process.stdin });
    rl.on('line', line => {
        const { id, command } = JSON.parse(line);
        const { session, browser } = command;
        const next = (queues.get(session) || Promise.resolve()).then(async () => {
            // Bound even a wedged page evaluation. Exiting drops the helper
            // and all its browser processes instead of replaying an action.
            const deadline = setTimeout(() => process.exit(2), 25000);
            try {
                const surface = await perform(command);
                process.stdout.write(JSON.stringify({ id, ok: true, surface }) + '\n');
            } catch (error) {
                if (command.action === 'open' || command.action === 'navigate') await close(session);
                const message = error.message === 'invalid target'
                    ? 'Use an HTTP(S) URL without credentials. QA mode only accepts loopback.'
                    : error.message === 'missing preview'
                    ? 'Preview session ended. Reopen Web Parity.'
                    : browser + ' preview failed during ' + command.action + '. Check the page and matching Playwright browser installation.';
                process.stdout.write(JSON.stringify({ id, ok: false, message }) + '\n');
            } finally {
                clearTimeout(deadline);
                if (queues.get(session) === next) queues.delete(session);
            }
        });
        queues.set(session, next);
    });
    let stopping = false;
    async function shutdown() {
        if (stopping) return;
        stopping = true;
        setTimeout(() => process.exit(1), 2500).unref();
        await Promise.allSettled([...queues.values()]);
        await Promise.allSettled([...pages.keys()].map(close));
        process.stdout.end(() => process.exit(0));
    }
    rl.once('close', shutdown);
    process.once('SIGTERM', shutdown);
    """#
    #endif
}
