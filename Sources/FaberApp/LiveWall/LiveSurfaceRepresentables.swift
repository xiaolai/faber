#if !FABER_APP_STORE
import AppKit
import FaberRuntime
import SwiftUI
import WebKit
#if canImport(Virtualization)
import Virtualization
#endif

// MARK: - Minimal WKWebView NSViewRepresentable (Web Live Surface)

/// Thin `WKWebView` bridge for live interactive Web surfaces inside the Live Wall Matrix.
/// Loads HTTP(S) URLs directly with `WKNavigationDelegate` error reporting; renders a clean themed
/// fallback document only when the resolved URL uses a non-HTTP custom scheme with no Web Base URL
/// configured and no captured PNG frame available.
struct LiveWebSurfaceView: NSViewRepresentable {
    let urlString: String
    let routeTitle: String
    let fixtureName: String
    let theme: LiveTheme
    let reloadNonce: Int
    let onNavigationStateChange: @MainActor (Bool, String?) -> Void

    init(
        urlString: String,
        routeTitle: String,
        fixtureName: String,
        theme: LiveTheme,
        reloadNonce: Int = 0,
        onNavigationStateChange: @escaping @MainActor (Bool, String?) -> Void = { _, _ in }
    ) {
        self.urlString = urlString
        self.routeTitle = routeTitle
        self.fixtureName = fixtureName
        self.theme = theme
        self.reloadNonce = reloadNonce
        self.onNavigationStateChange = onNavigationStateChange
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastLoadedKey: String = ""
        var activeURLString: String = ""
        var onNavigationStateChange: @MainActor (Bool, String?) -> Void

        init(onNavigationStateChange: @escaping @MainActor (Bool, String?) -> Void) {
            self.onNavigationStateChange = onNavigationStateChange
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            guard isHTTPURL(activeURLString) else { return }
            let callback = onNavigationStateChange
            Task { @MainActor in
                callback(true, nil)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard isHTTPURL(activeURLString) else {
                let callback = onNavigationStateChange
                Task { @MainActor in
                    callback(false, nil)
                }
                return
            }
            let callback = onNavigationStateChange
            Task { @MainActor in
                callback(false, nil)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reportFailure(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            reportFailure(error)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
        ) {
            if navigationResponse.isForMainFrame,
               let httpResp = navigationResponse.response as? HTTPURLResponse,
               httpResp.statusCode >= 400 {
                let msg = "HTTP \(httpResp.statusCode) loading \(httpResp.url?.absoluteString ?? activeURLString)"
                let callback = onNavigationStateChange
                Task { @MainActor in
                    callback(false, msg)
                }
            }
            decisionHandler(.allow)
        }

        private func reportFailure(_ error: Error) {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                return
            }
            let callback = onNavigationStateChange
            let message = error.localizedDescription
            Task { @MainActor in
                callback(false, message)
            }
        }

        private func isHTTPURL(_ raw: String) -> Bool {
            let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return lower.hasPrefix("http://") || lower.hasPrefix("https://")
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onNavigationStateChange: onNavigationStateChange)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        loadIfNeeded(webView, coordinator: context.coordinator)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onNavigationStateChange = onNavigationStateChange
        if webView.navigationDelegate == nil {
            webView.navigationDelegate = context.coordinator
        }
        loadIfNeeded(webView, coordinator: context.coordinator)
    }

    private func loadIfNeeded(_ webView: WKWebView, coordinator: Coordinator) {
        let key = "\(urlString)|\(theme.rawValue)|\(fixtureName)|\(routeTitle)|\(reloadNonce)"
        guard coordinator.lastLoadedKey != key else { return }
        coordinator.lastLoadedKey = key
        coordinator.activeURLString = urlString

        if let url = URL(string: urlString),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            let callback = coordinator.onNavigationStateChange
            Task { @MainActor in
                callback(true, nil)
            }
            webView.load(URLRequest(url: url))
            return
        }

        let callback = coordinator.onNavigationStateChange
        Task { @MainActor in
            callback(false, nil)
        }

        let isDark = (theme == .dark)
        let bg = isDark ? "rgb(28, 28, 30)" : "rgb(250, 250, 252)"
        let fg = isDark ? "rgb(242, 242, 247)" : "rgb(28, 28, 30)"
        let muted = isDark ? "rgb(152, 152, 157)" : "rgb(99, 99, 102)"
        let card = isDark ? "rgb(44, 44, 46)" : "rgb(255, 255, 255)"
        let escapedTitle = escapeHTML(routeTitle)
        let escapedURL = escapeHTML(urlString)
        let escapedFixture = escapeHTML(fixtureName)

        let html = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          body {
            margin: 0;
            padding: 18px;
            font-family: -apple-system, BlinkMacSystemFont, sans-serif;
            background: \(bg);
            color: \(fg);
          }
          .card {
            background: \(card);
            border-radius: 12px;
            padding: 14px 16px;
            border: 1px solid rgba(128,128,128,0.18);
          }
          .eyebrow {
            font-size: 11px;
            text-transform: uppercase;
            letter-spacing: 0.06em;
            color: \(muted);
            margin-bottom: 6px;
          }
          h2 { margin: 0 0 8px 0; font-size: 16px; font-weight: 600; }
          code {
            display: block;
            font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
            font-size: 11px;
            color: \(muted);
            word-break: break-all;
            margin-top: 8px;
          }
        </style>
        </head>
        <body>
          <div class="card">
            <div class="eyebrow">WKWebView Live Surface · \(escapedFixture) · \(theme.rawValue)</div>
            <h2>\(escapedTitle)</h2>
            <div>Set a Web Base URL (e.g. <code>http://127.0.0.1:5173</code>) or capture via <code>faber live snapshot</code>.</div>
            <code>\(escapedURL)</code>
          </div>
        </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    private func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - Minimal VZVirtualMachineView NSViewRepresentable (macOS / Linux VM Surface)

#if canImport(Virtualization)
/// Thin `VZVirtualMachineView` bridge for rendering a live macOS or Linux VM attached to the Live Wall.
struct LiveVMSurfaceView: NSViewRepresentable {
    let virtualMachine: VZVirtualMachine

    func makeNSView(context: Context) -> VZVirtualMachineView {
        let vmView = VZVirtualMachineView(frame: .zero)
        vmView.capturesSystemKeys = false
        vmView.automaticallyReconfiguresDisplay = true
        vmView.virtualMachine = virtualMachine
        return vmView
    }

    func updateNSView(_ vmView: VZVirtualMachineView, context: Context) {
        if vmView.virtualMachine !== virtualMachine {
            vmView.virtualMachine = virtualMachine
        }
    }
}
#endif
#endif
