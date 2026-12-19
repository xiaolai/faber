#if !FABER_APP_STORE
import FaberProtocol
import Testing
@testable import FaberDaemonCore

@Suite("Browser parity comparison hints")
struct ParityComparisonTests {
    @Test("Peer hints label CSS measurements and computed style values by browser")
    func peerDifferences() throws {
        let hints = ParityComparison.findings([
            column(.webkit, [element(x: 10, font: "16px")]),
            column(.chromium, [element(x: 8, font: "18px")]),
            column(.firefox, [element(x: 12, font: "16px")]),
        ], previous: [])
        let hint = try #require(hints.first)
        #expect(hints.count == 1)
        #expect(hint.contains("#call-to-action"))
        #expect(hint.contains("x Safari 10 CSS px, Chrome 8 CSS px, Firefox 12 CSS px"))
        #expect(hint.contains("fontSize Safari 16px, Chrome 18px, Firefox 16px"))
    }

    @Test("A shared shift reports each browser's before and after even when peers still agree")
    func sharedChange() {
        let before = ParityBrowser.allCases.map { column($0, [element(x: 10, font: "16px")]) }
        let after = ParityBrowser.allCases.map { column($0, [element(x: 18, font: "20px")]) }
        let hints = ParityComparison.findings(after, previous: before)
        #expect(hints.count == 3)
        for name in ["Safari", "Chrome", "Firefox"] {
            #expect(hints.contains { $0.hasPrefix("\(name) · #call-to-action")
                && $0.contains("x 10 CSS px → 18 CSS px") && $0.contains("fontSize 16px → 20px") })
        }
    }

    @Test("Computed CSS pixel lengths ignore serialization noise and retain meaningful deltas")
    func stylePrecision() {
        var before = element(x: 10)
        before.styles["lineHeight"] = "24.799999px"
        var sameLength = before
        sameLength.styles["lineHeight"] = "24.8px"
        var larger = before
        larger.styles["lineHeight"] = "26px"

        let safari = column(.webkit, [before])
        let roundedSafari = column(.webkit, [sameLength])
        let roundedChrome = column(.chromium, [sameLength])
        #expect(ParityComparison.findings([safari, roundedChrome], previous: []).isEmpty)
        #expect(ParityComparison.findings([roundedSafari], previous: [safari]).isEmpty)

        let largerChrome = column(.chromium, [larger])
        let findings = ParityComparison.findings([safari, largerChrome], previous: [roundedChrome])
        #expect(findings == [
            "Chrome · #call-to-action · lineHeight 24.8px → 26px",
            "#call-to-action · lineHeight Safari 24.799999px, Chrome 26px",
        ])
        #expect(safari.elements.first?.styles["lineHeight"] == "24.799999px")
    }

    @Test("Scroll alignment includes a difference of exactly one percentage point")
    func scrollBoundary() {
        var first = column(.webkit, [])
        var peer = column(.chromium, [])
        first.scroll = 0.50
        peer.scroll = 0.51
        #expect(ParityComparison.findings([first, peer], previous: []).isEmpty)
        peer.scroll = 0.52
        #expect(ParityComparison.findings([first, peer], previous: []) ==
                ["Align the URL and scroll position to compare layout."])
    }

    @Test("Warnings, misaligned samples and small changes suppress detailed hints")
    func comparableSamplesOnly() {
        let before = column(.webkit, [element(x: 10, font: "16px")])
        let after = column(.webkit, [element(x: 12, font: "16px")])
        let peer = column(.chromium, [element(x: 40, font: "20px")])
        #expect(ParityComparison.findings([after], previous: [before]).isEmpty)

        var unhealthy = peer
        unhealthy.warnings = ["Viewport unverified."]
        #expect(ParityComparison.findings([before, unhealthy], previous: []).isEmpty)
        unhealthy.warnings = []
        unhealthy.digest = nil
        #expect(ParityComparison.findings([before, unhealthy], previous: [peer]).isEmpty)

        var scrolled = peer
        scrolled.scroll = 0.25
        #expect(ParityComparison.findings([before, scrolled], previous: [peer]) ==
                ["Align the URL and scroll position to compare layout."])

        var navigated = after
        navigated.url = "https://example.invalid/details"
        navigated.elements = peer.elements
        #expect(ParityComparison.findings([navigated], previous: [before]).isEmpty)
    }

    @Test("Duplicate keys suppress temporal and peer hints while missing controls still produce findings")
    func ambiguousAndMissingKeys() {
        let before = column(.webkit, [element(x: 10)])
        let after = column(.webkit, [element(x: 30), element(x: 40)])
        let missing = column(.webkit, [])
        let peer = column(.chromium, [element(x: 20)])

        #expect(ParityComparison.findings([after], previous: [before]).isEmpty)
        #expect(ParityComparison.findings([before], previous: [after]).isEmpty)
        #expect(ParityComparison.findings([after, peer], previous: []).isEmpty)
        #expect(ParityComparison.findings([missing], previous: [before]) ==
                ["Safari · #call-to-action left the visible sample"])
        #expect(ParityComparison.findings([missing, peer], previous: []) ==
                ["#call-to-action outside visible sample in Safari"])
    }

    @Test("Clipping takes priority and detailed findings stay bounded")
    func boundedFindings() {
        let items = (1...32).map { index in
            element(key: "#button-\(index)-" + String(repeating: "a", count: 90), x: 10, font: "16px")
        }
        let shifts = items.map { item in
            var shifted = item
            shifted.x = 16
            shifted.styles["fontSize"] = String(repeating: "9", count: 90) + "\npx"
            return shifted
        }
        var clipped = element(key: "#z-clipped", x: 20)
        let lateItem = clipped
        clipped.clipped = true

        let before = column(.webkit, items + [lateItem])
        let after = column(.webkit, shifts + [clipped])
        let peer = column(.chromium, items + [lateItem])
        let temporal = ParityComparison.findings([after], previous: [before])
        #expect(temporal.count == 9)
        #expect(temporal.first == "Safari · #z-clipped now clipped")
        let combined = ParityComparison.findings([after, peer], previous: [before])
        #expect(combined.count == 24)
        #expect(combined.allSatisfy { $0.count < 256 && !$0.contains("\n") })
        #expect(combined.contains { $0.contains("…") })
    }

    @Test("History and peer priorities stay distinct for clipped controls")
    func clippingAndAbsence() {
        var item = element(x: 0)
        item.clipped = true
        let clipped = column(.webkit, [item])
        let visible = column(.webkit, [element(x: 10)])
        let missing = column(.chromium, [])
        #expect(ParityComparison.findings([visible], previous: [clipped]) ==
                ["Safari · #call-to-action no longer clipped"])
        #expect(ParityComparison.findings([clipped, missing], previous: []) ==
                ["#call-to-action may be clipped in Safari"])
    }

    @Test("Measurement boundaries remain inclusive at the threshold")
    func exactThresholds() {
        let base = column(.webkit, [element(x: 0, font: "0px")])
        let equal = column(.chromium, [element(x: 2, font: "0.01px")])
        let above = column(.chromium, [element(x: Double(2).nextUp, font: "0.010000000000000002px")])
        #expect(ParityComparison.findings([base, equal], previous: []).isEmpty)
        let finding = ParityComparison.findings([base, above], previous: []).first
        #expect(finding?.contains("fontSize") == true)
        #expect(finding?.contains("x Safari") == true)
        let tolerance = 0.01 + Double.ulpOfOne
        #expect(ParityComparison.scrollAligned(0, tolerance))
        #expect(!ParityComparison.scrollAligned(0, tolerance.nextUp))
    }

    private func element(key: String = "#call-to-action", x: Double, font: String = "16px") -> ParityElement {
        .init(key: key, tag: "button", text: "", x: x, y: 10, width: 72, height: 30,
              styles: ["fontSize": font])
    }

    private func column(_ browser: ParityBrowser, _ elements: [ParityElement]) -> ParityColumn {
        .init(browser: browser, title: browser.title(in: .verify), url: "https://example.invalid/",
              digest: "available", elements: elements)
    }
}
#endif
