import FaberProtocol
import Foundation
import Testing
@testable import FaberRuntime

@Suite("Web reference, overlay and console parity")
struct WebObservationTests {
    @Test func completeURLProof() {
        let origin = "http://fixture.test:3000"
        let encoded = origin + "/a?q=%26#detail"
        for href in [origin, origin + "/"] {
            #expect(WebDriver.confirmsURL(origin, observed: "/", digest: WebDriver.urlDigest(href)))
        }
        let digest = WebDriver.urlDigest(encoded)
        #expect(WebDriver.confirmsURL(encoded, observed: "/a", digest: digest))
        #expect(!WebDriver.confirmsURL(encoded, observed: origin, digest: digest))
        #expect(!WebDriver.confirmsURL(encoded, observed: encoded, digest: WebDriver.urlDigest(origin)))
        #expect(!WebDriver.confirmsURL(encoded, observed: origin + "/a?q=&#detail"))
    }

    private actor Page: WebContextTransport {
        private(set) var actions = [ActRequest.Action]()
        var value: WebPageSnapshot
        private var failAfterInput = false

        init() {
            let input = RawAccessibilityNode(role: "textbox", name: "Email", nativeId: "contact",
                x: 10, y: 12, width: 30, height: 14, hitX: 8, hitY: 10, hitWidth: 40, hitHeight: 20,
                interactive: true, enabled: true, visible: true)
            let main = RawAccessibilityNode(role: "main", name: "", x: 0, y: 0, width: 160, height: 100,
                interactive: false, enabled: true, children: [input])
            var other = input
            other.name = "Name"
            other.nativeId = "name"
            other.x = 70
            other.hitX = 62
            value = WebPageSnapshot(nodes: [main, other], png: InMemoryWebTransport.solidPNG(width: 320, height: 200),
                href: "https://fixture.test/", devicePixelRatio: 2, quietFrames: 2)
        }

        func change(_ update: @Sendable (inout WebPageSnapshot) -> Void) { update(&value) }
        func loseFollowup() { failAfterInput = true }
        func open(session: String, url: String, width: Int, height: Int) async throws {}
        func launches() async -> Int { 1 }
        func dispatches() async -> Int { actions.count }
        func cookies(session: String) async throws -> [String: String] { [:] }
        func snapshot(session: String) async throws -> WebPageSnapshot {
            if failAfterInput && !actions.isEmpty { throw WebTransportFault.unavailable("fixture") }
            defer { value.console = []; value.droppedConsoleLines = 0 }
            return value
        }
        func perform(session: String, action: ActRequest.Action) async throws -> WebPageSnapshot {
            actions.append(action)
            return value
        }
    }

    private struct Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let page = Page()
        let driver: WebDriver

        init() async throws {
            driver = WebDriver(transport: page, artifacts: directory)
            try await driver.open(session: "web", url: "https://fixture.test/", width: 160, height: 100)
        }

        func inspect(interactive: Bool = true, depth: UInt? = nil, after: UInt64? = nil) async throws -> InspectObservation {
            try await driver.inspect(InspectRequest(session: "web", epoch: 1, interactive: interactive, depth: depth,
                som: true, logs: after.map { .init(after: $0, limit: 2) }, timeoutMs: 1_000))
        }

        func act(_ observation: InspectObservation, _ action: ActRequest.Action, id: String = UUID().uuidString,
                 thenInspect: Bool = false) async throws -> ActReceipt {
            try await driver.act(ActRequest(session: "web", epoch: 1, snapshot: observation.snapshot, actionId: id,
                action: action, timeoutMs: 1_000, thenInspect: thenInspect))
        }

        func clean() { try? FileManager.default.removeItem(at: directory) }
    }

    @Test func onlyStableCurrentSettingsSettle() async throws {
        let fixture = try await Fixture()
        defer { fixture.clean() }
        let names = ["fixture", "locale", "contrast", "textScale"]
        let fields: [String: JSONValue] = ["fixture": .string("typical"), "locale": .string("en-US"),
                                          "contrast": .string("normal"), "textScale": .integer(1)]
        func pending(_ observation: InspectObservation) async -> [String] {
            await fixture.driver.unverified(names, fields: fields, observation: observation)
        }
        let absent = try await fixture.inspect()
        #expect(await pending(absent) == names)
        await fixture.page.change {
            $0.observedSettings = ["fixture": "typical", "locale": "en-US", "contrast": "normal", "textScale": "1.0"]
        }
        let stable = try await fixture.inspect()
        #expect(await pending(stable).isEmpty)
        await fixture.page.change { $0.observedSettings["fixture"] = "empty" }
        let changed = try await fixture.inspect()
        #expect(await pending(changed) == ["fixture"])
        #expect(await pending(stable) == names)
        await fixture.page.change { $0.quietFrames = 0 }
        let unsettled = try await fixture.inspect()
        #expect(await pending(unsettled) == names)
    }

    @Test("Exact observed URL is digest-only and opt-in")
    func observedURLDigest() async throws {
        let fixture = try await Fixture()
        defer { fixture.clean() }
        let href = "https://fixture.test/settings?state=sample-private-value"
        await fixture.page.change { $0.href = href }
        let legacy = try await fixture.inspect()
        #expect(legacy.observedURLSHA256 == nil)
        #expect(!String(decoding: try JSONEncoder().encode(legacy), as: UTF8.self).contains("observedURLSHA256"))
        let request = try InspectRequest(session: "web", epoch: 1, timeoutMs: 1000, includeURLDigest: true)
        let obs = try await fixture.driver.inspect(request)
        #expect(obs.routeObserved == "/settings")
        #expect(obs.observedURLSHA256 == WebDriver.urlDigest(href))
        #expect(obs.observedURLSHA256 != WebDriver.urlDigest("https://fixture.test/settings"))
        let data = try JSONEncoder().encode(obs)
        #expect(!String(decoding: data, as: UTF8.self).contains("sample-private-value"))
        #expect(try JSONDecoder().decode(InspectObservation.self, from: data) == obs)
    }

    @Test("Filters and Set-of-Mark use full-tree refs and act uses the logical hit center")
    func filteredRefs() async throws {
        let f = try await Fixture()
        defer { f.clean() }
        let single = try await f.inspect(depth: 1)
        #expect(single.nodes.map(\.ref) == ["@e3"])
        #expect(await f.driver.lastPills.map(\.ref) == ["@e3"])
        await #expect(throws: AgentFailure.self) { try await f.act(single, .init(op: .tap, ref: "@e2")) }
        _ = try await f.act(single, .init(op: .tap, ref: "@e3"))
        let all = try await f.inspect()
        #expect(all.nodes.map(\.ref) == ["@e2", "@e3"])
        #expect(all.viewport?.width == 160)
        #expect(all.frame.som?.px == [320, 200])
        _ = try await f.act(all, .init(op: .type, ref: "@e2", text: "hello"))
        _ = try await f.act(all, .init(op: .scroll, target: "contact", delta: [0, 20]))
        _ = try await f.act(all, .init(op: .tap, norm: [1, 1]))
        let rejected = try await f.act(all, .init(op: .tap, xy: [160, 10]))
        #expect(rejected.dispatch == .rejected)
        #expect(await f.page.actions.map(\.xy) == [[82, 20], [28, 20], [28, 20], [159.5, 99.5]])
        let empty = try await f.inspect(depth: 0)
        #expect(empty.nodes.isEmpty && empty.frame.som == nil)
        #expect(await f.driver.lastPills.isEmpty)
    }

    @Test("Reject changed identity, visibility, readiness and geometry before dispatch",
          arguments: ["role", "name", "id", "parent", "replacedAncestor", "disabled", "hidden", "passive", "hit", "zero", "scale", "frame", "epoch"])
    func stale(_ change: String) async throws {
        let f = try await Fixture()
        defer { f.clean() }
        let seen = try await f.inspect()
        await f.page.change { page in
            switch change {
            case "role": page.nodes[0].children[0].role = "button"
            case "name": page.nodes[0].children[0].name = "Replacement"
            case "id": page.nodes[0].children[0].nativeId = "different"
            case "parent":
                let child = page.nodes[0].children.removeFirst()
                page.nodes.insert(child, at: 1)
            case "replacedAncestor": page.nodes[0].nativeId = "replacement-dialog"
            case "disabled": page.nodes[0].children[0].enabled = false
            case "hidden": page.nodes[0].children[0].visible = false
            case "passive": page.nodes[0].children[0].interactive = false
            case "hit": page.nodes[0].children[0].hitX = 11
            case "zero": page.nodes[0].children[0].hitWidth = 0
            case "scale": page.devicePixelRatio = 1
            case "frame": page.png = InMemoryWebTransport.solidPNG(width: 321, height: 200)
            default: break
            }
        }
        if change == "epoch" { await f.driver.syncEpoch(2, for: "web") }
        do {
            _ = try await f.act(seen, .init(op: .tap, ref: "@e2"))
            Issue.record("stale ref was dispatched")
        } catch let failure as AgentFailure {
            #expect(failure.code == .staleRef && failure.dispatch == .notSent)
        }
        #expect(await f.page.actions.isEmpty)
    }

    @Test("A missing target, ambiguous target or passive ref never falls back to the first button")
    func missingTarget() async throws {
        let f = try await Fixture()
        defer { f.clean() }
        await f.page.change { $0.nodes[1].name = "Email" }
        let seen = try await f.inspect(interactive: false)
        for target in ["Email", "missing"] {
            await #expect(throws: AgentFailure.self) { try await f.act(seen, .init(op: .tap, target: target)) }
        }
        await #expect(throws: AgentFailure.self) { try await f.act(seen, .init(op: .tap, ref: "@e1")) }
        #expect(await f.page.actions.isEmpty)
    }

    @Test("Transport overflow, repeated lines, redaction and stale preflight logs survive pagination")
    func cursor() async throws {
        let f = try await Fixture()
        defer { f.clean() }
        await f.page.change { page in
            page.console = [.init(level: "log", message: "before")]
        }
        let seen = try await f.inspect()
        await f.page.change { page in
            page.droppedConsoleLines = 7
            let repeated = WebConsoleLine(level: "log", message: "again")
            page.console = [repeated, repeated, .init(level: "error", message: InMemoryWebTransport.sampleBearer)]
            page.nodes[0].children[0].enabled = false
        }
        await #expect(throws: AgentFailure.self) { try await f.act(seen, .init(op: .tap, ref: "@e2")) }
        let first = try #require(try await f.inspect(after: 0).logs)
        #expect(first.lost == 8 && first.next == 10)
        #expect(first.lines.map(\.message) == ["again", "again"])
        let second = try #require(try await f.inspect(after: first.next).logs)
        #expect(second.next == 11 && second.lost == 0)
        #expect(second.lines.map(\.message) == ["Bearer [REDACTED]"])
        #expect(try await f.inspect(after: second.next).logs?.lines.isEmpty == true)
    }

    @Test("Reusing an action ID cannot return a different session's cached observation")
    func actionIdentity() async throws {
        let f = try await Fixture()
        defer { f.clean() }
        let seen = try await f.inspect()
        let tap = try ActRequest.Action(op: .tap, ref: "@e2")
        let first = try await f.act(seen, tap, id: "shared", thenInspect: true)
        #expect(first.observation != nil)
        #expect(try await f.act(seen, tap, id: "shared", thenInspect: true) == first)
        try await f.driver.open(session: "other", url: "https://fixture.test/other", width: 160, height: 100)
        let second = try await f.driver.inspect(.init(session: "other", epoch: 1, timeoutMs: 1_000))
        do {
            _ = try await f.driver.act(.init(session: "other", epoch: 1, snapshot: second.snapshot, actionId: "shared",
                                             action: tap, timeoutMs: 1_000, thenInspect: true))
            Issue.record("Unexpected receipt for reused action ID")
        } catch let failure as AgentFailure {
            #expect(failure.code == .outcomeUnknown)
        }
        #expect(await f.page.actions.count == 1)
    }

    @Test("Losing a post-action inspection never permits another dispatch")
    func noReplay() async throws {
        let f = try await Fixture()
        defer { f.clean() }
        let seen = try await f.inspect()
        await f.page.loseFollowup()
        for _ in 0..<2 {
            do {
                _ = try await f.act(seen, .init(op: .tap, ref: "@e2"), id: "once", thenInspect: true)
                Issue.record("missing unknown outcome")
            } catch let failure as AgentFailure {
                #expect(failure.code == .outcomeUnknown && failure.retry == .never)
            }
        }
        #expect(await f.page.actions.count == 1)
    }

    @Test("Normalized observations preserve explicit font evidence and absent Web measurements")
    func optionalEvidence() throws {
        let root = RawAccessibilityNode(role: "window", name: "", x: 0, y: 0, width: 160, height: 100,
                                        interactive: false, enabled: true, fontCJKVerified: false)
        let encoded = try JSONEncoder().encode(AXNormalizer.normalize([root]))
        let node = try #require(try JSONDecoder().decode([InspectNode].self, from: encoded).first)
        #expect(node.fontCJKVerified == false)
        #expect(node.overflowX == nil && node.overflowY == nil)
        #expect(node.isInline == nil && node.decorative == nil && node.rowGroup == nil)
    }

    #if !FABER_APP_STORE
    @Test("Playwright helper dispatches through a recording page and caps its pending console")
    func bridgeOperations() throws {
        guard let node = PlaywrightBridge.resolveNodeExecutable() else { return }
        let script = PlaywrightBridge.pageOperations + #"""
        const assert = require('node:assert/strict');
        (async () => {
          const events = [], handlers = {};
          const record = name => (...args) => events.push([name, ...args]);
          const page = {
            on: (name, callback) => handlers[name] = callback,
            evaluate: (fn, point) => fn(point),
            mouse: {click: record('click'), move: record('move'), wheel: record('wheel'), down: record('down'), up: record('up')},
            keyboard: {type: record('type'), press: record('press')},
            waitForTimeout: record('wait'), goBack: record('back')
          };
          const drain = captureConsole(page);
          for (let i = 0; i < 2002; i++) handlers.console({type: () => 'log', text: () => String(i)});
          handlers.pageerror('error');
          const batch = drain();
          assert.equal(batch.droppedConsoleLines, 3);
          assert.equal(batch.console.length, 2000);
          assert.equal(batch.console[0].message, '3');
          assert.equal(batch.console.at(-1).level, 'pageerror');
          assert.deepEqual(drain(), {console: [], droppedConsoleLines: 0});
          const response = status => ({status: () => status, request: () => ({method: () => 'GET'}),
            url: () => 'https://fixture.test/missing?q=hidden#hidden'});
          handlers.response(response(399));
          handlers.response(response(400));
          handlers.response(response(503));
          handlers.pageerror('Bearer ' + 'x'.repeat(10000));
          handlers.console({type: () => 'log', text: () => 'A' + '漢'.repeat(5000)});
          handlers.console({type: () => 'info', text: () => 'https://fixture.test/o?q=hidden'});
          const safe = drain().console;
          assert.equal(safe.length, 5);
          assert.deepEqual(safe[0], {level:'http', message:'HTTP 400 GET /missing'});
          assert.equal(safe[1].message, 'HTTP 503 GET /missing');
          assert.equal(safe[2].message, 'Bearer [REDACTED]');
          assert.equal(safe[3].message, 'A' + '漢'.repeat(1365));
          assert.equal(safe[4].message, 'https://fixture.test/o');
          assert.equal(logText('漢'.repeat(2000)), '漢'.repeat(1365));
          global.document = {elementFromPoint: () => null};
          assert.equal(await dispatchAction(page, {op: 'tap', target: 'missing'}), false);
          assert.equal(await dispatchAction(page, {op: 'type', xy: [1,2], text: 'no'}), false);
          assert.equal(events.length, 0);
          const field = {matches: s => s.startsWith('textarea'), focus() { document.activeElement = this; }};
          document.elementFromPoint = () => field;
          for (const action of [{op:'type', xy:[1,2], text:'yes'}, {op:'tap', xy:[3,4]},
            {op:'scroll', xy:[1,2], delta:[0,5]}, {op:'swipe', xy:[1,2], endXY:[3,4], durationMs:0},
            {op:'key', key:'Enter'}, {op:'back'}, {op:'wait', durationMs:320}]) {
            assert.equal(await dispatchAction(page, action), true);
          }
          assert.deepEqual(events, [['type','yes'],['click',3,4],['move',1,2],['wheel',0,5],
            ['move',1,2],['down'],['move',3,4],['up'],['press','Enter'],['back'],['wait',320]]);
          await assert.rejects(dispatchAction(page, {op: 'bogus'}), /Unsupported/);
          const element = (tagName, id, parentElement) => ({
            tagName, id, parentElement, childNodes: [], innerText: id,
            getAttribute: () => null, closest: () => null,
            matches: selector => tagName === 'BUTTON' && selector.startsWith('button,'),
            getBoundingClientRect: () => ({x: 1, y: 2, width: 50, height: 20})
          });
          const main = element('MAIN', 'main');
          const wrapper = element('DIV', '', main);
          const btn = element('BUTTON', 'inside', wrapper);
          const external = element('BUTTON', 'outside');
          document.querySelectorAll = () => [main, btn, external];
          global.getComputedStyle = () => ({color: 'black', backgroundColor: 'rgb(255, 255, 255)'});
          global.location = {href: 'https://fixture.test/'};
          global.window = {devicePixelRatio: 2};
          process.stdout.write(JSON.stringify(readDOM()));
        })().catch(e => {console.error(e); process.exitCode = 1;});
        """#
        let page = try runPageScript(node, script)
        let nodes = try AXNormalizer.normalize(page.nodes)
        #expect(nodes.map(\.nativeId) == ["main", "inside", "outside"])
        #expect(nodes.map(\.parentRef) == [nil, "@e1", nil])
        #expect(try AXNormalizer.normalize(page.nodes, depth: 1).map(\.nativeId) == ["main", "outside"])
        #expect(throws: WebTransportFault.self) { try PlaywrightBridge.decode(["nodes": [["role": "button"]]]) }
    }

    @Test("Mock DOM preserves measured styles, explicit rows, labels and capture stability")
    func measuredDOM() throws {
        guard let node = PlaywrightBridge.resolveNodeExecutable() else { return }
        let script = PlaywrightBridge.pageOperations + #"""
        const assert = require('node:assert/strict');
        (async () => {
          const element = (tagName, id, attrs = {}, style = {}) => ({
            tagName, id, style, childNodes: [], innerText: '',
            getAttribute: key => attrs[key] ?? null,
            matches: s => s.startsWith('button,') ? ['BUTTON','INPUT','A'].includes(tagName)
              : s.startsWith('div,') && tagName === 'DIV',
            closest: () => null, querySelector: () => null,
            getBoundingClientRect: () => ({x: 0, y: 0, width: 32, height: 32})
          });
          const scroll = element('DIV', '', {}, {overflowX:'auto', overflowY:'scroll'});
          const save = element('BUTTON', 'save', {'data-faber-row-group':' actions ', 'data-row-group':'ignored',
            'aria-labelledby':'verb missing object', 'aria-label':'fallback'});
          save.parentElement = scroll;
          const input = element('INPUT', 'field', {'data-row-group':'actions'}, {lineHeight:'24px'});
          input.labels = [{textContent:' Search '}];
          const decorative = element('IMG', 'ornament', {alt:''});
          const named = element('IMG', 'photo', {alt:'Lake'});
          const missing = element('IMG', 'unlabelled');
          const link = element('A', 'inline', {}, {display:'inline'});
          link.innerText = 'Terms';
          link.closest = s => s.startsWith('p,') ? {innerText:'Read the Terms'} : null;
          const nav = element('A', 'nav', {}, {display:'inline', backgroundColor:'rgb(10, 20, 30)'});
          nav.innerText = 'Home';
          const gradient = element('BUTTON', 'gradient', {'aria-label':'More'},
            {backgroundColor:'rgb(255, 255, 255)', backgroundImage:'linear-gradient(black, white)'});
          const all = [scroll, save, input, decorative, named, missing, link, nav, gradient];
          global.document = {
            querySelectorAll: () => all,
            getElementById: id => ({verb:{textContent:'Save'}, object:{textContent:'file'}})[id]
          };
          global.getComputedStyle = el => ({color:'rgb(1, 2, 3)', backgroundColor:'rgba(0, 0, 0, 0)',
            fontSize:'16px', lineHeight:'normal', ...el.style});
          global.location = {href:'https://fixture.test/'};
          global.window = {devicePixelRatio:2};
          global.requestAnimationFrame = callback => callback();
          const page = {evaluate: fn => fn()};
          const moved = await sampleDOM(page, () => { nav.innerText = 'Changed'; return ''; });
          assert.equal(moved.quietFrames, 0);
          assert.equal(moved.nodes.at(-2).name, 'Changed');
          const stable = await sampleDOM(page, () => '');
          process.stdout.write(JSON.stringify(stable));
        })().catch(e => {console.error(e); process.exitCode = 1;});
        """#
        let page = try runPageScript(node, script)
        #expect(page.quietFrames == 2)
        let data = try JSONEncoder().encode(AXNormalizer.normalize(page.nodes))
        let nodes = try JSONDecoder().decode([InspectNode].self, from: data)
        try #require(nodes.count == 9)
        #expect(nodes[0].overflowX == "auto" && nodes[0].overflowY == "scroll")
        #expect(nodes[1].parentRef == nodes[0].ref)
        #expect(nodes[1].name == "Save file" && nodes[2].name == "Search")
        #expect(nodes[1].rowGroup == "actions" && nodes[2].rowGroup == "actions")
        #expect(nodes[1].bgColor == nil && nodes[1].lineHeightPt == nil)
        #expect(nodes[2].fontSizePt == 12 && nodes[2].lineHeightPt == 18)
        #expect(nodes[3].decorative == true && nodes[4].decorative == false)
        #expect(nodes[4].name == "Lake" && nodes[5].decorative == false && nodes[5].name.isEmpty)
        #expect(nodes[6].isInline == true && nodes[7].isInline == false)
        #expect(nodes[7].bgColor == "rgb(10, 20, 30)" && nodes[8].bgColor == nil)
    }

    @Test("Only a scrollable document grants vertical overflow to its contents and excludes fixed overlays")
    func documentScrollEvidence() throws {
        guard let node = PlaywrightBridge.resolveNodeExecutable() else { return }
        let script = PlaywrightBridge.pageOperations + #"""
        const assert = require('node:assert/strict');
        const element = (tagName, id, parentElement, y, height, style = {}) => ({
          tagName, id, parentElement, style, childNodes: [], innerText: '',
          getAttribute: () => null, closest: () => null,
          matches: s => s.startsWith('div,') && tagName === 'DIV',
          getBoundingClientRect: () => ({x:0, y, width:360, height})
        });
        const root = element('HTML', 'html', null, -300, 1400);
        Object.assign(root, {clientWidth:360, clientHeight:700, scrollWidth:365, scrollHeight:1400});
        const body = element('BODY', '', root, -300, 1400);
        const main = element('MAIN', 'main', body, -300, 1400);
        const hidden = element('DIV', '', main, 900, 40, {overflowY:'hidden'});
        const clipped = element('P', 'cut', hidden, 920, 40);
        const fixed = element('DIV', '', main, 680, 40, {position:'fixed'});
        const content = element('P', 'overlay', fixed, 680, 40);
        global.document = {scrollingElement:root, documentElement:root, body,
          querySelectorAll: () => [root, main, hidden, clipped, fixed, content]};
        global.getComputedStyle = el => ({overflowX:'visible', overflowY:'visible', ...el.style});
        global.location = {href:'https://fixture.test/'};
        global.window = {devicePixelRatio:1};
        body.style.overflowY = 'hidden';
        assert.equal(readDOM().nodes[0].role, 'html');
        body.style.overflowY = 'visible';
        root.scrollHeight = 700;
        assert.equal(readDOM().nodes[0].role, 'html');
        root.scrollHeight = 1400;
        process.stdout.write(JSON.stringify(readDOM()));
        """#
        let page = try runPageScript(node, script)
        let nodes = try AXNormalizer.normalize(page.nodes)
        try #require(nodes.count == 6)
        #expect(nodes[0].role == "document" && nodes[0].overflowY == "auto" && nodes[0].overflowX == nil)
        #expect(nodes[0].scrollHeight == 1400 && nodes[0].clientHeight == 700)
        #expect(nodes[0].scrollWidth == 365 && nodes[0].clientWidth == 360)
        #expect(nodes[1].parentRef == nodes[0].ref && nodes[1].bounds.y == -300)
        #expect(nodes[2].overflowY == "hidden" && nodes[3].parentRef == nodes[2].ref)
        #expect(nodes[4].parentRef == nil && nodes[5].parentRef == nodes[4].ref)
    }

    private func runPageScript(_ node: String, _ script: String) throws -> WebPageSnapshot {
        let runner = Process()
        runner.executableURL = URL(fileURLWithPath: node)
        runner.arguments = ["-e", script]
        let output = Pipe()
        runner.standardOutput = output
        try runner.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        runner.waitUntilExit()
        try #require(runner.terminationStatus == 0)
        let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try PlaywrightBridge.decode(payload)
    }
    #endif
}
