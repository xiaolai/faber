#if !FABER_APP_STORE
import FaberProtocol
import Foundation

/// One Node process, one Chromium, many isolated browser contexts.
/// Screencast frames come from CDP `Page.startScreencast`. A dropped reply does not relaunch or click again.
public final class PlaywrightBridge: WebContextTransport, WebFaultInjection, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var nextID = 0
    private var waiters: [Int: (Result<[String: Any], Error>) -> Void] = [:]
    private var dispatchCount = 0
    private var stderrText = ""
    private let scriptURL: URL

    public init() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-webdriver-\(UUID().uuidString).cjs")
        try Data(Self.script.utf8).write(to: url)
        scriptURL = url
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", url.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData)
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self, let text = String(data: handle.availableData, encoding: .utf8) else { return }
            self.lock.lock()
            self.stderrText += text
            self.lock.unlock()
        }
        try process.run()
    }

    deinit {
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
        try? FileManager.default.removeItem(at: scriptURL)
    }

    public func open(session: String, url: String, width: Int, height: Int) async throws {
        _ = try await rpc([
            "op": "open", "session": session, "url": url, "width": width, "height": height,
        ])
    }

    public func snapshot(session: String) async throws -> WebPageSnapshot {
        try decode(try await rpc(["op": "snapshot", "session": session]))
    }

    public func cookies(session: String) async throws -> [String: String] {
        let reply = try await rpc(["op": "cookies", "session": session])
        var cookies: [String: String] = [:]
        for pair in reply["cookies"] as? [[String: Any]] ?? [] {
            if let name = pair["name"] as? String, let value = pair["value"] as? String {
                cookies[name] = value
            }
        }
        return cookies
    }

    public func perform(session: String, action: ActRequest.Action) async throws -> WebPageSnapshot {
        lock.withLock { dispatchCount += 1 }
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(action))
        let reply = try await rpc(["op": "perform", "session": session, "action": encoded])
        if (reply["code"] as? String) == "OUTCOME_UNKNOWN" {
            throw WebTransportFault.outcomeUnknown((reply["message"] as? String) ?? "CDP reply dropped after dispatch")
        }
        return try decode(reply)
    }

    public func launches() async -> Int {
        (try? await rpc(["op": "stats"]))?["launches"] as? Int ?? 0
    }

    public func dispatches() async -> Int {
        lock.withLock { dispatchCount }
    }

    public func mutatePrimaryButton(session: String) async throws {
        _ = try await rpc(["op": "mutate", "session": session])
    }

    public func armDroppedReply(session: String) async {
        _ = try? await rpc(["op": "drop", "session": session])
    }

    private func rpc(_ fields: [String: Any]) async throws -> [String: Any] {
        let id = lock.withLock { () -> Int in
            nextID += 1
            return nextID
        }
        let payload: JSONPayload
        do {
            payload = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONPayload, BridgeError>) in
                let box = ResumeBox(continuation)
                self.lock.withLock {
                    self.waiters[id] = { result in box.resume(result) }
                }
                var body = fields
                body["id"] = id
                do {
                    var line = try JSONSerialization.data(withJSONObject: body)
                    line.append(0x0A)
                    try self.input.fileHandleForWriting.write(contentsOf: line)
                } catch {
                    self.lock.withLock { _ = self.waiters.removeValue(forKey: id) }
                    box.resume(.failure(error))
                }
                Task {
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    box.resume(.failure(WebTransportFault.unavailable(self.failureDetail("playwright helper timed out"))))
                }
            }
        } catch let wrapped as BridgeError {
            throw wrapped.underlying
        }
        return payload.object
    }

    private func consume(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        var deliveries: [((Result<[String: Any], Error>) -> Void, Result<[String: Any], Error>)] = []
        lock.lock()
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.prefix(upTo: newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let id = object["id"] as? Int,
                  let waiter = waiters.removeValue(forKey: id)
            else { continue }
            if object["ok"] as? Bool == false, (object["code"] as? String) != "OUTCOME_UNKNOWN" {
                let message = object["message"] as? String ?? "playwright helper failed"
                deliveries.append((waiter, .failure(WebTransportFault.unavailable(message))))
            } else {
                deliveries.append((waiter, .success(object)))
            }
        }
        lock.unlock()
        for (waiter, result) in deliveries {
            waiter(result)
        }
    }

    private func decode(_ object: [String: Any]) throws -> WebPageSnapshot {
        let rawNodes = object["nodes"] as? [[String: Any]] ?? []
        let nodes: [RawAccessibilityNode] = rawNodes.compactMap { item in
            guard let role = item["role"] as? String,
                  let x = item["x"] as? Double ?? (item["x"] as? Int).map(Double.init),
                  let y = item["y"] as? Double ?? (item["y"] as? Int).map(Double.init),
                  let width = item["width"] as? Double ?? (item["width"] as? Int).map(Double.init),
                  let height = item["height"] as? Double ?? (item["height"] as? Int).map(Double.init)
            else { return nil }
            return RawAccessibilityNode(
                role: role,
                name: item["name"] as? String ?? "",
                nativeId: item["nativeId"] as? String,
                x: x, y: y, width: width, height: height,
                interactive: item["interactive"] as? Bool ?? false,
                enabled: item["enabled"] as? Bool ?? true,
                text: item["text"] as? String
            )
        }
        let png = Data(base64Encoded: object["png"] as? String ?? "") ?? Data()
        let dpr = object["dpr"] as? Double ?? (object["dpr"] as? Int).map(Double.init) ?? 1
        let console = (object["console"] as? [[String: Any]] ?? []).compactMap { item -> WebConsoleLine? in
            guard let message = item["message"] as? String else { return nil }
            return WebConsoleLine(level: item["level"] as? String ?? "log", message: message)
        }
        var cookies: [String: String] = [:]
        for pair in object["cookies"] as? [[String: Any]] ?? [] {
            if let name = pair["name"] as? String, let value = pair["value"] as? String {
                cookies[name] = value
            }
        }
        return WebPageSnapshot(
            nodes: nodes,
            png: png,
            href: object["href"] as? String ?? "",
            devicePixelRatio: dpr,
            console: console,
            quietFrames: object["quietFrames"] as? Int ?? 0,
            cookies: cookies
        )
    }

    private func failureDetail(_ prefix: String) -> String {
        lock.lock()
        let err = stderrText
        lock.unlock()
        return err.isEmpty ? prefix : "\(prefix): \(err)"
    }

    private static let script = #"""
    const readline = require('readline');
    let pw;
    try { pw = require('playwright'); }
    catch (err) { process.stderr.write(String(err && err.message || err) + '\n'); process.exit(2); }
    if (process.stdout._handle && process.stdout._handle.setBlocking) process.stdout._handle.setBlocking(true);
    let browser = null;
    let launches = 0;
    let clicks = 0;
    const contexts = new Map();
    const drop = new Set();
    function send(obj) { process.stdout.write(JSON.stringify(obj) + '\n'); }
    async function ensureBrowser() {
      if (browser && browser.isConnected()) return browser;
      browser = await pw.chromium.launch({ headless: true });
      launches += 1;
      return browser;
    }
    async function grab(entry) {
      const cdp = entry.cdp;
      const data = await new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error('screencast timeout')), 8000);
        const onFrame = async (params) => {
          clearTimeout(timer);
          cdp.off('Page.screencastFrame', onFrame);
          try { await cdp.send('Page.screencastFrameAck', { sessionId: params.sessionId }); } catch (e) {}
          resolve(params.data);
        };
        cdp.on('Page.screencastFrame', onFrame);
        cdp.send('Page.startScreencast', { format: 'png', everyNthFrame: 1 }).catch((err) => {
          clearTimeout(timer);
          reject(err);
        });
      });
      await cdp.send('Page.stopScreencast').catch(() => {});
      return data;
    }
    async function describe(entry) {
      const raw = await entry.page.evaluate(() => {
        const nodes = [];
        const seen = new Set();
        for (const el of document.querySelectorAll('[data-faber-role], button, p')) {
          if (seen.has(el)) continue;
          seen.add(el);
          const r = el.getBoundingClientRect();
          if (r.width < 1 || r.height < 1) continue;
          nodes.push({
            role: el.getAttribute('data-faber-role') || el.tagName.toLowerCase(),
            name: el.getAttribute('aria-label') || (el.innerText || '').trim().slice(0, 80),
            nativeId: el.id || null,
            x: r.x, y: r.y, width: r.width, height: r.height,
            interactive: el.matches('button, a, input, textarea, [role="button"]'),
            enabled: !el.disabled,
            text: (el.innerText || '').trim().slice(0, 200)
          });
        }
        return { nodes, href: location.href, dpr: window.devicePixelRatio || 1 };
      });
      await entry.page.evaluate(() => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve))));
      const png = await grab(entry);
      const cookies = await entry.context.cookies();
      const consoleLines = entry.logs.splice(0, entry.logs.length);
      return { ok: true, nodes: raw.nodes, href: raw.href, dpr: raw.dpr, png, cookies, console: consoleLines, quietFrames: 2, launches };
    }
    async function handle(msg) {
      if (msg.op === 'stats') return { ok: true, launches, clicks };
      const entry = contexts.get(msg.session);
      if (msg.op === 'open') {
        const b = await ensureBrowser();
        const context = await b.newContext({ viewport: { width: msg.width, height: msg.height }, deviceScaleFactor: 1 });
        const page = await context.newPage();
        const logs = [];
        page.on('console', (m) => logs.push({ level: m.type(), message: m.text() }));
        page.on('pageerror', (err) => logs.push({ level: 'pageerror', message: String(err) }));
        const cdp = await context.newCDPSession(page);
        await page.goto(msg.url, { waitUntil: 'load' });
        contexts.set(msg.session, { context, page, cdp, logs });
        return { ok: true, launches };
      }
      if (!entry) return { ok: false, message: 'missing session ' + msg.session };
      if (msg.op === 'cookies') {
        const cookies = await entry.context.cookies();
        return { ok: true, cookies, launches };
      }
      if (msg.op === 'snapshot') return await describe(entry);
      if (msg.op === 'mutate') {
        await entry.page.evaluate(() => {
          const el = document.querySelector('button');
          if (!el) return;
          const left = parseFloat(el.style.left || '0');
          el.style.left = (left + 48) + 'px';
        });
        return { ok: true, launches };
      }
      if (msg.op === 'drop') { drop.add(msg.session); return { ok: true, launches }; }
      if (msg.op === 'perform') {
        const action = msg.action || {};
        const dropped = drop.delete(msg.session);
        if (action.op === 'tap') {
          if (Array.isArray(action.xy)) await entry.page.mouse.click(action.xy[0], action.xy[1]);
          else await entry.page.click('button');
          clicks += 1;
        } else if (action.op === 'type' && action.text) {
          await entry.page.keyboard.type(action.text);
        } else if (action.op === 'key' && action.key) {
          await entry.page.keyboard.press(action.key);
        } else if (action.op === 'wait') {
          await entry.page.waitForTimeout(Math.min(action.durationMs || 0, 200));
        }
        if (dropped) return { ok: false, code: 'OUTCOME_UNKNOWN', message: 'CDP reply dropped after dispatch', launches, clicks };
        const body = await describe(entry);
        body.quietFrames = 2;
        return body;
      }
      return { ok: false, message: 'unknown op ' + msg.op };
    }
    const rl = readline.createInterface({ input: process.stdin });
    let chain = Promise.resolve();
    rl.on('line', (line) => {
      chain = chain.then(async () => {
        let msg;
        try { msg = JSON.parse(line); }
        catch (err) { send({ id: null, ok: false, message: String(err) }); return; }
        try { const result = await handle(msg); result.id = msg.id; send(result); }
        catch (err) { send({ id: msg.id, ok: false, message: String(err && err.message || err), launches }); }
      });
    });
    """#

    private final class JSONPayload: @unchecked Sendable {
        let object: [String: Any]
        init(_ object: [String: Any]) { self.object = object }
    }

    /// `Error` is not `Sendable`. The wrapper lets the continuation cross threads
    /// without claiming the underlying dictionary or error is safe to share.
    private struct BridgeError: Error, @unchecked Sendable {
        let underlying: Error
    }

    private final class ResumeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<JSONPayload, BridgeError>?
        init(_ continuation: CheckedContinuation<JSONPayload, BridgeError>) { self.continuation = continuation }
        func resume(_ result: Result<[String: Any], Error>) {
            let current = lock.withLock { () -> CheckedContinuation<JSONPayload, BridgeError>? in
                let current = continuation
                continuation = nil
                return current
            }
            switch result {
            case .success(let object):
                current?.resume(returning: JSONPayload(object))
            case .failure(let error):
                current?.resume(throwing: BridgeError(underlying: error))
            }
        }
    }
}
#endif
