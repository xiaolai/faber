#if !FABER_APP_STORE
import FaberProtocol
import Foundation

/// One Node process, one Chromium, many isolated browser contexts.
/// Screencast frames come from CDP `Page.startScreencast`. A dropped reply does not relaunch or click again.
public final class PlaywrightBridge: WebContextTransport, WebFaultInjection, @unchecked Sendable {
    public static let defaultDesktopViewport: (width: Int, height: Int) = DevicePosture.desktop.defaultViewport
    public static let defaultDeviceScaleFactor: Double = 2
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
        guard let nodePath = Self.resolveNodeExecutable() else {
            try? FileManager.default.removeItem(at: url)
            throw WebTransportFault.unavailable("Unable to locate `node` runtime for PlaywrightBridge.")
        }
        process.executableURL = URL(fileURLWithPath: nodePath)
        process.arguments = [url.path]
        var env = ProcessInfo.processInfo.environment
        if env["NODE_PATH"] == nil, let resolvedNodeModules = Self.resolvePlaywrightNodeModules(nearNode: nodePath) {
            env["NODE_PATH"] = resolvedNodeModules
        }
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData)
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self, let text = String(data: handle.availableData, encoding: .utf8) else { return }
            self.lock.lock()
            self.stderrText = String((self.stderrText + SecretRedactor().redact(text)).suffix(4096))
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

    public func navigate(session: String, url: String, width: Int, height: Int, theme: String?) async throws {
        var payload: [String: Any] = [
            "op": "navigate",
            "session": session,
            "url": url,
            "width": width,
            "height": height,
        ]
        if let theme { payload["theme"] = theme }
        _ = try await rpc(payload)
    }

    public func close(session: String) async {
        _ = try? await rpc(["op": "close", "session": session])
    }

    package static func resolveNodeExecutable(installedOnly: Bool = false) -> String? {
        let fm = FileManager.default
        if let explicit = ProcessInfo.processInfo.environment["FABER_NODE_BIN"],
           !explicit.isEmpty, !installedOnly || explicit.hasPrefix("/"),
           fm.isExecutableFile(atPath: explicit) {
            return explicit
        }
        let home = fm.homeDirectoryForCurrentUser.path
        let miseBase = "\(home)/.local/share/mise/installs/node"
        var candidates: [String] = []
        if !installedOnly, let envPath = ProcessInfo.processInfo.environment["PATH"] {
            candidates.append(contentsOf: envPath.split(separator: ":").map { "\($0)/node" })
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "/usr/bin/node",
            "\(home)/.local/bin/node",
            "\(home)/.local/share/mise/shims/node",
        ])
        if let versions = try? fm.contentsOfDirectory(atPath: miseBase) {
            for version in versions.sorted().reversed() {
                candidates.append("\(miseBase)/\(version)/bin/node")
            }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    package static func resolvePlaywrightNodeModules(nearNode nodePath: String, installedOnly: Bool = false) -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var roots: [String] = []
        let resolvedNode = URL(fileURLWithPath: nodePath).resolvingSymlinksInPath().path
        let nodeBinDir = URL(fileURLWithPath: resolvedNode).deletingLastPathComponent()
        roots.append(nodeBinDir.deletingLastPathComponent().appendingPathComponent("lib/node_modules").path)
        let miseBase = "\(home)/.local/share/mise/installs/node"
        if let versions = try? fm.contentsOfDirectory(atPath: miseBase) {
            for version in versions.sorted().reversed() {
                roots.append("\(miseBase)/\(version)/lib/node_modules")
            }
        }
        let npxBase = "\(home)/.npm/_npx"
        if !installedOnly, let hashes = try? fm.contentsOfDirectory(atPath: npxBase) {
            for hash in hashes.sorted().reversed() {
                roots.append("\(npxBase)/\(hash)/node_modules")
            }
        }
        if !installedOnly { roots.append("\(fm.currentDirectoryPath)/node_modules") }
        roots.append(contentsOf: [
            "/opt/homebrew/lib/node_modules",
            "/usr/local/lib/node_modules",
        ])
        return roots.first { fm.fileExists(atPath: "\($0)/playwright/package.json") }
    }

    public func snapshot(session: String) async throws -> WebPageSnapshot {
        try Self.decode(try await rpc(["op": "snapshot", "session": session]))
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
        if (reply["code"] as? String) == "STALE_REF" {
            throw AgentFailure(code: .staleRef, message: "No actionable web target.")
        }
        if (reply["code"] as? String) == "OUTCOME_UNKNOWN" {
            throw WebTransportFault.outcomeUnknown((reply["message"] as? String) ?? "CDP reply dropped after dispatch")
        }
        return try Self.decode(reply)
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
        } catch let wrapped {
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
            if object["ok"] as? Bool == false,
               !["OUTCOME_UNKNOWN", "STALE_REF"].contains(object["code"] as? String ?? "") {
                let message = object["message"] as? String ?? "playwright helper failed"
                deliveries.append((waiter, .failure(WebTransportFault.unavailable(SecretRedactor().redact(message)))))
            } else {
                deliveries.append((waiter, .success(object)))
            }
        }
        lock.unlock()
        for (waiter, result) in deliveries {
            waiter(result)
        }
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        any as? Double ?? (any as? Int).map(Double.init)
    }

    static func decode(_ object: [String: Any]) throws -> WebPageSnapshot {
        guard let rawNodes = object["nodes"] as? [[String: Any]] else {
            throw WebTransportFault.unavailable("Missing DOM tree.")
        }
        func node(_ item: [String: Any], depth: Int) throws -> RawAccessibilityNode {
            // A malformed node must not silently shift the remaining @e refs.
            guard depth <= 128, let children = item["children"] as? [[String: Any]],
                  let role = item["role"] as? String,
                  let x = doubleValue(item["x"]),
                  let y = doubleValue(item["y"]),
                  let width = doubleValue(item["width"]),
                  let height = doubleValue(item["height"])
            else { throw WebTransportFault.unavailable("Invalid DOM tree.") }
            return RawAccessibilityNode(
                role: role,
                name: item["name"] as? String ?? "",
                nativeId: item["nativeId"] as? String,
                x: x, y: y, width: width, height: height,
                interactive: item["interactive"] as? Bool ?? false,
                enabled: item["enabled"] as? Bool ?? true,
                children: try children.map { try node($0, depth: depth + 1) },
                text: item["text"] as? String,
                rowGroup: item["rowGroup"] as? String,
                scrollWidth: doubleValue(item["scrollWidth"]),
                clientWidth: doubleValue(item["clientWidth"]),
                scrollHeight: doubleValue(item["scrollHeight"]),
                clientHeight: doubleValue(item["clientHeight"]),
                overflowX: item["overflowX"] as? String,
                overflowY: item["overflowY"] as? String,
                isInline: item["isInline"] as? Bool,
                decorative: item["decorative"] as? Bool,
                truncated: item["truncated"] as? Bool,
                visible: item["visible"] as? Bool,
                fontSizePt: doubleValue(item["fontSizePt"]),
                lineHeightPt: doubleValue(item["lineHeightPt"]),
                fgColor: item["fgColor"] as? String,
                bgColor: item["bgColor"] as? String,
                isLargeText: item["isLargeText"] as? Bool,
                isUIComponent: item["isUIComponent"] as? Bool
            )
        }
        let nodes = try rawNodes.map { try node($0, depth: 1) }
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
            droppedConsoleLines: (object["droppedConsoleLines"] as? NSNumber)?.uint64Value ?? 0,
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

    /// Isolated from Chromium setup so the wire adapter can be tested against
    /// a recording page without launching a browser.
    static let pageOperations = #"""
    // Sanitize before retaining page-controlled text in the helper. Swift also
    // redacts every entry at the shared ring boundary, for every transport.
    function logText(value, limit = 4096) {
      const text = String(value)
        .replace(/(https?:\/\/[^\s?#]+)[?#][^\s]*/gi, '$1')
        .replace(/\bBearer\s+[A-Za-z0-9._+\/=-]+/gi, 'Bearer [REDACTED]')
        .replace(/\b(?:sk-|ghp_|AIza)[A-Za-z0-9_-]{8,}/g, '[REDACTED]')
        .replace(/\b(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}\b/g, '[REDACTED_IP]');
      if (text.length <= limit && Buffer.byteLength(text) <= limit) return text;
      const bytes = Buffer.from(text.slice(0, limit + 1));
      let end = limit;
      while (end > 0 && (bytes[end] & 0xc0) === 0x80) end--;
      return bytes.toString('utf8', 0, end);
    }
    function captureConsole(page) {
      const pending = [];
      let dropped = 0;
      function append(level, message) {
        if (pending.length === 2000) { pending.shift(); dropped++; }
        pending.push({ level: logText(level, 64), message: logText(message) });
      }
      page.on('console', m => append(m.type(), m.text()));
      page.on('pageerror', error => append('pageerror', String(error)));
      page.on('response', response => {
        const status = response.status();
        if (status < 400) return;
        // Never forward a URL's credentials, host, query or fragment.
        let path = '';
        try { path = new URL(response.url()).pathname; } catch {}
        append('http', ('HTTP ' + status + ' ' + response.request().method() + ' ' + path).trim());
      });
      return () => {
        const batch = { console: pending.splice(0), droppedConsoleLines: dropped };
        dropped = 0;
        return batch;
      };
    }
    function readDOM() {
      function parseAlpha(color) {
        if (!color || color === 'transparent' || color === 'none') return 0;
        const m = color.match(/rgba?\(\s*[\d.]+\s*,\s*[\d.]+\s*,\s*[\d.]+(?:\s*,\s*([\d.]+))?\s*\)/i);
        if (!m) return 1;
        return m[1] === undefined ? 1 : parseFloat(m[1]);
      }
      function resolveBg(el) {
        let cur = el;
        while (cur) {
          const style = getComputedStyle(cur);
          // Images, gradients and translucent paints need flattened pixels.
          if (style.backgroundImage && style.backgroundImage !== 'none') return null;
          const bg = style.backgroundColor;
          if (parseAlpha(bg) > 0) return bg;
          cur = cur.parentElement;
        }
        return null;
      }
      function nameFromLabels(el) {
        const ids = (el.getAttribute('aria-labelledby') || '').trim().split(/\s+/).filter(Boolean);
        const referenced = ids.map(id => document.getElementById(id)?.textContent?.trim()).filter(Boolean);
        if (referenced.length) return referenced.join(' ');
        const aria = el.getAttribute('aria-label')?.trim();
        if (aria) return aria;
        return Array.from(el.labels || [], label => label.innerText?.trim() || label.textContent?.trim())
          .filter(Boolean).join(' ');
      }
      function points(value) {
        return /^\d+(?:\.\d+)?px$/.test(value) ? parseFloat(value) * 0.75 : null;
      }
      const nodes = [];
      const represented = new Map();
      const root = document.scrollingElement;
      if (root && root.clientWidth > 0 && root.clientHeight > 0 && root.scrollHeight > root.clientHeight) {
        // The viewport normally scrolls even when <html> computes to
        // overflow:visible. In that case the body's overflow propagates.
        const style = getComputedStyle(root);
        const useBody = root === document.documentElement && document.body &&
          style.overflowX === 'visible' && style.overflowY === 'visible';
        const overflow = useBody ? getComputedStyle(document.body).overflowY : style.overflowY;
        if (['visible', 'auto', 'scroll'].includes(overflow)) {
          const children = [];
          represented.set(root, {children, depth:1});
          nodes.push({
            role:'document', name:'', nativeId:root.id || null, children,
            x:0, y:0, width:root.clientWidth, height:root.clientHeight,
            scrollHeight:root.scrollHeight, clientHeight:root.clientHeight,
            scrollWidth:root.scrollWidth, clientWidth:root.clientWidth,
            overflowY:'auto', interactive:false, enabled:true, visible:true
          });
        }
      }
      const selector = '[data-faber-role], [data-faber-row-group], [data-row-group], button, a, input, select, textarea, img, p, h1, h2, h3, label, main, section, article, [role], [id]';
      // Preserve even unnamed scroll containers as ancestors of offscreen children.
      const wrappers = 'div, ul, ol, aside, nav, form, header, footer, dialog';
      for (const el of document.querySelectorAll(selector + ', ' + wrappers)) {
        if (el === root && represented.has(root)) continue;
        const st = getComputedStyle(el);
        if (el.matches(wrappers) && !el.matches(selector) && st.position !== 'fixed' &&
            ![st.overflowX, st.overflowY].some(v => ['auto','scroll','hidden','clip'].includes(v))) continue;
        const r = el.getBoundingClientRect();
        const visible = st.display !== 'none' && st.visibility !== 'hidden' && parseFloat(st.opacity || '1') > 0.01 && r.width >= 1 && r.height >= 1;
        if (!visible && !el.id) continue;
        if (r.width < 1 || r.height < 1) continue;
        const interactive = el.matches('button, a[href], input, select, textarea, [role="button"], [role="link"], [role="tab"], [role="menuitem"]');
        const tag = el.tagName.toLowerCase();
        let ownText = '';
        for (const child of el.childNodes) {
          if (child.nodeType === 3) ownText += child.textContent || '';
        }
        ownText = ownText.trim();
        const inner = (el.innerText || '').trim();
        const isLeafText = ['p', 'h1', 'h2', 'h3', 'label', 'a', 'button', 'span'].includes(tag) || !!el.getAttribute('data-faber-role');
        const text = (isLeafText ? inner : ownText).slice(0, 200);
        const role = el.getAttribute('data-faber-role') || el.getAttribute('role') || tag;
        const isImage = tag === 'img' || role === 'img';
        const labels = nameFromLabels(el);
        const alt = el.getAttribute('alt');
        const decorative = isImage && (role === 'presentation' || role === 'none' ||
          !!el.closest('[aria-hidden="true"]') || (alt === '' && !labels));
        const prose = tag === 'a' && interactive && st.display === 'inline' &&
          !el.closest('nav, [role="navigation"], [role="toolbar"]') &&
          el.closest('p, li, blockquote, dd, figcaption');
        const isInline = !!prose && (prose.innerText || '').trim() !== inner;
        const contentName = interactive && !['input','select','textarea'].includes(tag)
          ? inner || el.querySelector('img[alt]')?.getAttribute('alt') : '';
        const resolvedName = (labels || alt || contentName || el.getAttribute('title') || el.placeholder || '').trim().slice(0, 80);
        const fontSizePt = points(st.fontSize);
        const lineHeightPt = points(st.lineHeight);
        const weightNum = parseInt(st.fontWeight, 10) || (st.fontWeight === 'bold' ? 700 : 400);
        const isLargeText = fontSizePt == null ? null : fontSizePt >= 18 || (weightNum >= 700 && fontSizePt >= 14);
        const hasTextColor = (text.length > 0 && isLeafText) || ownText.length > 0 || interactive;
        const sw = el.scrollWidth;
        const cw = el.clientWidth;
        const sh = el.scrollHeight;
        const ch = el.clientHeight;
        const hasOverflow = (cw > 0 && sw > cw + 1) || (ch > 0 && sh > ch + 1) || ['section', 'main', 'article', 'div', 'p'].includes(tag);
        // querySelectorAll walks in document order. Skip layout-only and
        // invisible ancestors while keeping the nearest represented parent.
        // A viewport-fixed overlay must not inherit the document's scrolling
        // exemption. Preserve its own descendants and any nested scroll areas.
        let parent = st.position === 'fixed' ? null : el.parentElement;
        while (parent && !represented.has(parent)) {
          if (getComputedStyle(parent).position === 'fixed') { parent = null; break; }
          parent = parent.parentElement;
        }
        const ancestor = represented.get(parent);
        const depth = (ancestor?.depth ?? 0) + 1;
        if (depth > 128) throw new Error('DOM tree exceeds the supported inspection depth');
        const children = [];
        represented.set(el, { children, depth });
        (ancestor?.children ?? nodes).push({
          children,
          role,
          name: resolvedName,
          nativeId: el.id || null,
          x: r.x, y: r.y, width: r.width, height: r.height,
          interactive: interactive,
          enabled: !el.matches(':disabled') && !el.closest('[inert], [aria-disabled="true"]'),
          text: text,
          rowGroup: el.getAttribute('data-faber-row-group')?.trim() || el.getAttribute('data-row-group')?.trim() || null,
          overflowX: st.overflowX,
          overflowY: st.overflowY,
          isInline, decorative,
          scrollWidth: hasOverflow ? sw : null,
          clientWidth: hasOverflow ? cw : null,
          scrollHeight: hasOverflow ? sh : null,
          clientHeight: hasOverflow ? ch : null,
          truncated: st.textOverflow === 'ellipsis' && cw > 0 && sw > cw + 1,
          visible: visible,
          fontSizePt: fontSizePt,
          lineHeightPt: lineHeightPt,
          fgColor: hasTextColor ? st.color : null,
          bgColor: hasTextColor ? resolveBg(el) : null,
          isLargeText: isLargeText,
          isUIComponent: interactive && text.length === 0
        });
      }
      return { nodes, href: location.href, dpr: window.devicePixelRatio || 1 };
    }
    async function sampleDOM(page, capture) {
      // Count consecutive matching observations, bracketing the actual PNG.
      let previous = JSON.stringify(await page.evaluate(readDOM));
      let quietFrames = 0, raw, png;
      for (let i = 0; i < 2; ++i) {
        await page.evaluate(() => new Promise(resolve => requestAnimationFrame(resolve)));
        if (i === 1) png = await capture();
        raw = await page.evaluate(readDOM);
        const current = JSON.stringify(raw);
        quietFrames = current === previous ? quietFrames + 1 : 0;
        previous = current;
      }
      return { ...raw, png, quietFrames };
    }
    async function dispatchAction(page, action) {
      const xy = action.xy;
      if (action.ref != null || action.target != null || action.norm != null) return false;
      switch (action.op) {
        case 'tap':
          if (!xy) return false;
          await page.mouse.click(...xy);
          break;
        case 'type': {
          // Never type into a previously focused field if the selected field
          // has vanished, is covered or cannot accept input.
          const editable = await page.evaluate(point => {
            const el = point ? document.elementFromPoint(...point) : document.activeElement;
            if (!el || el.matches(':disabled, [readonly], [aria-disabled="true"]') ||
                !(el.isContentEditable || el.matches('textarea, input:is(:not([type]), [type=text], [type=email], [type=search], [type=tel], [type=url], [type=password], [type=number])'))) return false;
            if (point) el.focus({ preventScroll: true });
            if (el !== document.activeElement) throw new Error('Web input focus changed');
            return true;
          }, xy || null);
          if (!editable) return false;
          await page.keyboard.type(action.text);
          break;
        }
        case 'key': await page.keyboard.press(action.key); break;
        case 'scroll':
          if (!xy || !action.delta) return false;
          await page.mouse.move(...xy);
          await page.mouse.wheel(...action.delta);
          break;
        case 'swipe': {
          if (!xy || !action.endXY) return false;
          const ms = action.durationMs ?? 250;
          const steps = Math.max(1, Math.ceil(ms / 16));
          await page.mouse.move(...xy);
          await page.mouse.down();
          try {
            for (let i = 1; i <= steps; i++) {
              if (ms) await page.waitForTimeout(ms / steps);
              await page.mouse.move(...xy.map((start, k) => start + (action.endXY[k] - start) * i / steps));
            }
          } finally { await page.mouse.up(); }
          break;
        }
        case 'back': await page.goBack(); break;
        case 'wait': await page.waitForTimeout(action.durationMs); break;
        default: throw new Error('Unsupported web action');
      }
      return true;
    }
    """#

    private static let script = #"""
    \#(pageOperations)
    const fs = require('fs');
    const os = require('os');
    const path = require('path');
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
    function findCachedChromiumExecutable() {
      try {
        const expected = pw.chromium.executablePath();
        if (expected && fs.existsSync(expected)) return undefined;
      } catch (e) {}
      const bases = [
        process.env.PLAYWRIGHT_BROWSERS_PATH,
        path.join(os.homedir(), 'Library', 'Caches', 'ms-playwright'),
        path.join(os.homedir(), '.cache', 'ms-playwright'),
      ].filter(Boolean);
      for (const base of bases) {
        if (!fs.existsSync(base)) continue;
        const dirs = fs.readdirSync(base).sort().reverse();
        for (const d of dirs) {
          if (d.startsWith('chromium_headless_shell-')) {
            const c1 = path.join(base, d, 'chrome-headless-shell-mac-arm64', 'chrome-headless-shell');
            const c2 = path.join(base, d, 'chrome-linux', 'headless_shell');
            if (fs.existsSync(c1)) return c1;
            if (fs.existsSync(c2)) return c2;
          }
          if (d.startsWith('chromium-')) {
            const c = path.join(base, d, 'chrome-mac-arm64', 'Google Chrome for Testing.app', 'Contents', 'MacOS', 'Google Chrome for Testing');
            if (fs.existsSync(c)) return c;
          }
        }
      }
      return undefined;
    }
    async function ensureBrowser() {
      if (browser && browser.isConnected()) return browser;
      const executablePath = findCachedChromiumExecutable();
      browser = await pw.chromium.launch(executablePath ? { headless: true, executablePath } : { headless: true });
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
      const sample = await sampleDOM(entry.page, () => grab(entry));
      const cookies = await entry.context.cookies();
      return { ok: true, ...sample, cookies, ...entry.drainLogs(), launches };
    }
    async function handle(msg) {
      if (msg.op === 'stats') return { ok: true, launches, clicks };
      const entry = contexts.get(msg.session);
      if (msg.op === 'open') {
        const b = await ensureBrowser();
        const scale = (typeof msg.deviceScaleFactor === 'number' && msg.deviceScaleFactor > 0) ? msg.deviceScaleFactor : 2;
        const contextOptions = {
          viewport: { width: msg.width || 1920, height: msg.height || 1080 },
          deviceScaleFactor: scale,
        };
        if (msg.theme === 'dark' || msg.theme === 'light') contextOptions.colorScheme = msg.theme;
        const context = await b.newContext(contextOptions);
        const page = await context.newPage();
        const drainLogs = captureConsole(page);
        const cdp = await context.newCDPSession(page);
        await page.goto(msg.url, { waitUntil: 'load' });
        contexts.set(msg.session, { context, page, cdp, drainLogs });
        return { ok: true, launches };
      }
      if (msg.op === 'navigate') {
        if (!entry) {
          return await handle({
            op: 'open',
            session: msg.session,
            url: msg.url,
            width: msg.width || 1920,
            height: msg.height || 1080,
            deviceScaleFactor: msg.deviceScaleFactor,
            theme: msg.theme,
          });
        }
        if (msg.width > 0 && msg.height > 0) {
          await entry.page.setViewportSize({ width: msg.width, height: msg.height });
        }
        if (msg.theme === 'dark' || msg.theme === 'light') {
          await entry.page.emulateMedia({ colorScheme: msg.theme });
        }
        if (msg.url) {
          await entry.page.goto(msg.url, { waitUntil: 'load' });
        }
        return { ok: true, launches };
      }
      if (msg.op === 'close') {
        if (entry) {
          contexts.delete(msg.session);
          await entry.cdp.detach().catch(() => {});
          await entry.context.close().catch(() => {});
        }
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
        if (!await dispatchAction(entry.page, action)) {
          return { ok: false, code: 'STALE_REF', message: 'Missing web action target' };
        }
        if (action.op === 'tap') clicks += 1;
        const dropped = drop.delete(msg.session);
        if (dropped) return { ok: false, code: 'OUTCOME_UNKNOWN', message: 'CDP reply dropped after dispatch', launches, clicks };
        return await describe(entry);
      }
      return { ok: false, message: 'unknown op ' + msg.op };
    }
    const rl = readline.createInterface({ input: process.stdin });
    rl.on('close', async () => {
      try { if (browser) await browser.close().catch(() => {}); } catch (e) {}
      process.exit(0);
    });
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
