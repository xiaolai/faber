#if !FABER_APP_STORE
import FaberProtocol
import Foundation
import Testing
@testable import FaberRuntime

@Suite("Isolated Web Parity preview")
struct ParityPreviewDriverTests {
    @Test func containerHasNoProfileMountsOrImplicitPull() {
        let launch = ParityPreviewDriver.containerLaunch(docker: "/bin/docker", socket: "/docker.sock", env: [:])
        let args = launch.arguments
        #expect(Array(args.prefix(3)) == ["--host", "unix:///docker.sock", "run"])
        #expect(args.contains("--pull=never") && args.contains("--rm") && args.contains("--init"))
        #expect(args.contains("pwuser") && args.contains("faber-playwright:local"))
        #expect(!args.contains("-v") && !args.contains("--mount") && !args.contains("--privileged"))
        let gateway = args.firstIndex(of: "--add-host").map { args.dropFirst($0 + 1).first }
        #expect(gateway == "faber-gateway.test=host-gateway")
        #expect(args.last == "container")
    }

    @Test func independentPagesRetainTheirEngineAndMapLoopback() async throws {
        guard let driver = Self.recording() else { return }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for browser in ParityBrowser.allCases {
                group.addTask {
                    var cmd = Self.command(browser: browser)
                    let first = try #require(try await driver.perform(cmd))
                    #expect(first.version == browser.rawValue)
                    #expect(first.url == cmd.url)
                    #expect(first.elements.first?.href == "http://localhost:8123/next")
                    #expect(first.elements.first?.text == "faber-gateway.test:1:0:dark:de-DE")
                    #expect(first.elements.count == 2)
                    #expect(first.elements.last?.text == "")
                    #expect(first.elements.last?.href == nil)
                    #expect(first.png.count == 200_000)
                    cmd.action = .capture
                    let next = try #require(try await driver.perform(cmd))
                    #expect(next.elements == first.elements)
                    #expect(next.png != first.png)
                    cmd.action = .reload
                    let reloaded = try #require(try await driver.perform(cmd))
                    #expect(reloaded.elements.first?.text == "faber-gateway.test:1:1:dark:de-DE")
                    cmd.action = .close
                    #expect(try await driver.perform(cmd) == nil)
                }
            }
            try await group.waitForAll()
        }
    }

    @Test func rejectDisagreeingEngineAndInvalidScroll() async throws {
        guard let node = PlaywrightBridge.resolveNodeExecutable() else { return }
        let fake = Self.fake.replacingOccurrences(of: "name: () => name", with: "name: () => 'firefox'")
        let driver = ParityPreviewDriver(testLaunch: .init(executable: node,
            arguments: ["-e", fake + "\n" + ParityPreviewDriver.operations, "fake", "container"], environment: [:]))
        await #expect(throws: WebTransportFault.self) { try await driver.perform(Self.command()) }
        var command = Self.command(browser: .firefox)
        _ = try await driver.perform(command)
        command.action = .scroll
        command.scroll = 1.01
        await #expect(throws: WebTransportFault.self) { try await driver.perform(command) }
        command.action = .close
        _ = try await driver.perform(command)
    }

    @Test func navigationSettingsScrollAndLiveUpdates() async throws {
        guard let driver = Self.recording() else { return }
        var cmd = Self.command()
        _ = try await driver.perform(cmd)
        cmd.action = .navigate
        cmd.url = "https://example.test/missing"
        cmd.theme = "light"
        cmd.width = 900
        cmd.height = 710
        let updated = try #require(try await driver.perform(cmd))
        #expect(updated.width == 900 && updated.height == 710)
        #expect(updated.elements.first?.text == "example.test:2:0:light:de-DE")
        #expect(updated.warnings == ["HTTP 404"])
        cmd.action = .scroll
        cmd.scroll = 0.72
        let scrolled = try #require(try await driver.perform(cmd))
        #expect(scrolled.scroll == 0.72 && scrolled.warnings == updated.warnings)
        cmd.action = .capture
        cmd.scroll = nil
        cmd.width = 780
        cmd.height = 500
        cmd.theme = "dark"
        let resized = try #require(try await driver.perform(cmd))
        #expect(resized.width == 780 && resized.height == 500)
        #expect(resized.url == scrolled.url && resized.scroll == scrolled.scroll)
        #expect(resized.elements.first?.text == "example.test:2:0:dark:de-DE")
        cmd.action = .navigate
        cmd.url = "https://example.test/hmr"
        cmd.locale = "fr"
        let refreshed = try #require(try await driver.perform(cmd))
        #expect(refreshed.elements.isEmpty && !refreshed.png.isEmpty)
        #expect(refreshed.warnings.count == 1 && refreshed.warnings[0].contains("changed"))
        cmd.action = .capture
        let stable = try #require(try await driver.perform(cmd))
        #expect(stable.elements.first?.text == "example.test:1:0:dark:fr")
        #expect(stable.warnings.isEmpty)
    }

    @Test func reportsScrollMissesBeyondOnePercentIncludingShortPages() async throws {
        guard let driver = Self.recording() else { return }
        var cmd = Self.command()
        cmd.url = "https://example.test/snap"
        _ = try await driver.perform(cmd)
        cmd.action = .scroll
        cmd.scroll = 0.51
        let near = try #require(try await driver.perform(cmd))
        #expect(near.scroll == 0.5 && near.warnings.isEmpty)
        cmd.scroll = 0.52
        let missed = try #require(try await driver.perform(cmd))
        #expect(missed.scroll == 0.5 && missed.warnings == ["Requested scroll 52.0%, reached 50.0%."])
        cmd.action = .navigate
        cmd.url = "https://example.test/short"
        cmd.scroll = nil
        _ = try await driver.perform(cmd)
        cmd.action = .scroll
        cmd.scroll = 0.8
        let short = try #require(try await driver.perform(cmd))
        #expect(short.scroll == 0 && short.warnings == ["Requested scroll 80.0%, reached 0.0%."])
    }

    @Test func onlyLoopbackAllowedInQAAndDeadSessionCanReopen() async throws {
        guard let driver = Self.recording(local: true) else { return }
        var cmd = Self.command()
        cmd.url = "https://example.test/"
        await #expect(throws: WebTransportFault.self) { try await driver.perform(cmd) }
        cmd.url = "http://localhost:8123/dead"
        let surface = try #require(try await driver.perform(cmd))
        #expect(surface.elements.first?.text == "localhost:1:0:dark:de-DE")
        cmd.action = .capture
        await #expect(throws: WebTransportFault.self) { try await driver.perform(cmd) }
        cmd = Self.command()
        #expect(try await driver.perform(cmd)?.url == cmd.url)
    }

    @Test func replacementHelperRequiresExplicitOpenForOldSessions() async throws {
        guard let driver = Self.recording() else { return }
        var stale = Self.command()
        _ = try await driver.perform(stale)
        var crash = Self.command(browser: .chromium)
        crash.url = "https://example.test/exit-helper"
        await #expect(throws: WebTransportFault.self) { try await driver.perform(crash) }
        var peer = Self.command(browser: .chromium)
        _ = try await driver.perform(peer)
        stale.action = .navigate
        await #expect(throws: WebTransportFault.self) { try await driver.perform(stale) }
        stale.action = .close
        #expect(try await driver.perform(stale) == nil)
        stale.action = .open
        #expect(try await driver.perform(stale)?.url == stale.url)
        peer.action = .capture
        #expect(try await driver.perform(peer)?.url == peer.url)
    }

    @Test func failedLocaleNavigationClosesTheReplacementBrowser() async throws {
        guard let driver = Self.recording() else { return }
        // Keep the helper alive so a leaked browser cannot disappear with the process.
        _ = try await driver.perform(Self.command(browser: .chromium))
        var cmd = Self.command()
        _ = try await driver.perform(cmd)
        cmd.action = .capture
        cmd.locale = "fr"
        await #expect(throws: WebTransportFault.self) { try await driver.perform(cmd) }
        cmd.locale = "de-DE"
        #expect(try await driver.perform(cmd)?.url == cmd.url)

        cmd.action = .navigate
        cmd.locale = "fr"
        cmd.url = "https://example.test/fail-navigation"
        await #expect(throws: WebTransportFault.self) { try await driver.perform(cmd) }
        _ = try await driver.perform(Self.command(browser: .firefox))
        cmd.action = .capture
        await #expect(throws: WebTransportFault.self) { try await driver.perform(cmd) }
        cmd = Self.command()
        #expect(try await driver.perform(cmd)?.url == cmd.url)
    }

    @Test func earlyHelperExitFailsImmediately() async throws {
        guard let node = PlaywrightBridge.resolveNodeExecutable() else { return }
        let driver = ParityPreviewDriver(testLaunch: .init(executable: node, arguments: ["-e", "process.exit(2)"], environment: [:]))
        let start = ContinuousClock.now
        await #expect(throws: WebTransportFault.self) { try await driver.perform(Self.command()) }
        #expect(start.duration(to: .now) < .seconds(5))
    }

    private static func command(browser: ParityBrowser = .webkit) -> ParityCommand {
        .init(session: browser.rawValue, browser: browser, action: .open, url: "http://localhost:8123/",
              width: 450, height: 720, theme: "dark", locale: "de-DE")
    }

    private static func recording(local: Bool = false) -> ParityPreviewDriver? {
        guard let node = PlaywrightBridge.resolveNodeExecutable() else { return nil }
        let script = fake + "\n" + ParityPreviewDriver.operations
        return ParityPreviewDriver(testLaunch: .init(executable: node,
            arguments: ["-e", script, "fake", local ? "qa" : "container"], environment: [:]))
    }

    // Execute the production helper and DOM measurement against recording
    // objects. No Playwright module, browser executable, socket or network.
    private static let fake = #"""
    let failedBrowserAlive = () => false;
    const pw = Object.fromEntries(['webkit','chromium','firefox'].map(name => [name, {
        async launch(options) {
            if (!options.headless || failedBrowserAlive()) throw Error();
            let alive = true;
            return {
                browserType: () => ({name: () => name}), version: () => name, isConnected: () => alive, close: async () => { alive = false; },
                async newContext({viewport, colorScheme, locale}) {
                    let url, visits = 0, reloads = 0, y = 0, index = 0;
                    const page = {
                        on() {}, isClosed: () => false, viewportSize: () => viewport,
                        async setViewportSize(value) { viewport = value; },
                        async emulateMedia(value) { colorScheme = value.colorScheme; },
                        async goto(value) {
                            url = new URL(value); visits++;
                            if (url.pathname === '/exit-helper') process.exit(2);
                            if (url.pathname === '/fail-navigation') {
                                failedBrowserAlive = () => alive;
                                throw Error();
                            }
                            if (url.pathname === '/dead') alive = false;
                            return { status: () => url.pathname === '/missing' ? 404 : 200 };
                        },
                        async reload() { reloads++; },
                        url: () => url.href,
                        async screenshot() {
                            if (url.pathname === '/hmr' && index === 0) y += 1;
                            return Buffer.alloc(200000, ++index);
                        },
                        async evaluate(fn, arg) {
                            const link = {
                                id: 'link', localName: 'a', childElementCount: 0,
                                getAttribute: () => null, hasAttribute: () => false, closest: () => null,
                                querySelector: () => null, matches: s => s === 'a[href]:not([download])', href: '/next',
                                innerText: [url.hostname, visits, reloads, colorScheme, locale].join(':'),
                                getBoundingClientRect: () => ({x:0,y:0,width:50,height:20,left:0,right:50,top:0,bottom:20}),
                            };
                            Object.assign(globalThis, {
                                innerWidth: viewport.width, innerHeight: viewport.height, scrollY: y,
                                location: url, window: { innerHeight: viewport.height, scrollTo: v => { y = url.pathname === '/snap' ? 500 : v.top; } },
                                document: {
                                    scrollingElement: { scrollHeight: viewport.height + (url.pathname === '/short' ? 0 : 1000), clientHeight: 50 },
                                    querySelectorAll: () => [link, {
                                        ...link, id: 'parent', childElementCount: 1,
                                        querySelector: s => s.includes('[contenteditable]') ? {} : null,
                                        get innerText() { throw new Error('read editable descendant'); },
                                    }],
                                },
                                getComputedStyle: () => ({visibility:'visible'}),
                            });
                            return fn(arg);
                        },
                    };
                    return { setDefaultTimeout() {}, async route() {}, newPage: async () => page };
                },
            };
        },
    }]));
    """#
}
#endif
