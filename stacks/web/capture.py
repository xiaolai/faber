#!/usr/bin/env python3
"""Web Headless Playwright + axe-core + DOM Bounds Capture Driver (`stacks/web/capture.py`).

Captures headless Chromium/WebKit screenshots, `axe-core` accessibility audit results,
and full DOM geometry bounds for each cell across light/dark color schemes.

Gracefully emits `SKIPPED (UNSUPPORTED_ENV)` when Playwright or browser binaries
are not installed in the current environment.
"""

from __future__ import annotations

import argparse
import functools
import http.server
import json
import socketserver
import sys
import threading
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Sequence, Tuple

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from stacks import capture_adapter as capture

WEB_CAPTURE_CELLS: List[Dict[str, Any]] = capture.evaluate("capture-cells", "web")

# Select only explicit fixture controls or native disclosure controls.
WEB_ACTIONS = {
    "populated_scrolled": """() => {
        const pane = document.querySelector('[data-faber-scroll]') || document.scrollingElement;
        if (!pane) return false;
        pane.scrollTop = 240;
        return pane.scrollTop > 0;
    }""",
    "interactive": """async () => {
        const control = document.querySelector('[data-faber-action="interactive"], details > summary');
        if (control) control.click();
        await new Promise(requestAnimationFrame);
        return !!document.querySelector('details[open], dialog[open], [aria-expanded="true"], [data-faber-state="interactive"]');
    }""",
    "toggle_on": """async () => {
        const toggle = document.querySelector('[data-faber-action="toggle_on"], input[type="checkbox"], [role="switch"]');
        if (!toggle) return false;
        const enabled = () => toggle.checked === true || toggle.getAttribute('aria-checked') === 'true';
        if (!enabled()) toggle.click();
        await new Promise(requestAnimationFrame);
        return enabled();
    }""",
}

DOM_BOUNDS_JS = r"""
() => {
  const viewport = {x: 0, y: 0, width: window.innerWidth, height: window.innerHeight};
  const nodes = Array.from(document.querySelectorAll('h1,h2,h3,p,a,button,input,label,nav,main,aside,section,[data-faber-id]'));
  const elements = nodes.slice(0, 250).map((el, idx) => {
    const r = el.getBoundingClientRect();
    const cs = window.getComputedStyle(el);
    const fontSizePx = parseFloat(cs.fontSize) || 16;
    const lineHeightPx = parseFloat(cs.lineHeight) || (fontSizePx * 1.5);
    return {
      id: el.getAttribute('data-faber-id') || el.id || (el.tagName.toLowerCase() + '_' + idx),
      role: el.getAttribute('role') || el.tagName.toLowerCase(),
      text: (el.innerText || el.textContent || '').trim().slice(0, 200),
      rowGroup: el.getAttribute('data-row-group') || null,
      rect: {x: r.x, y: r.y, width: r.width, height: r.height},
      scrollWidth: el.scrollWidth,
      clientWidth: el.clientWidth,
      scrollHeight: el.scrollHeight,
      clientHeight: el.clientHeight,
      fontSizePt: fontSizePx * 0.75,
      lineHeightPt: lineHeightPx * 0.75,
      fgColor: cs.color,
      bgColor: cs.backgroundColor,
      visible: r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' && cs.display !== 'none',
    };
  });
  return {viewport, elements};
}
"""

DOM_ACCESSIBILITY_JS = r"""
() => ({
  lang: Boolean(document.documentElement.getAttribute('lang')),
  main: Boolean(document.querySelector('main, [role="main"]')),
  images: Array.from(document.querySelectorAll('img'), img => img.hasAttribute('alt')),
  buttons: Array.from(document.querySelectorAll('button'), btn =>
    Boolean((btn.innerText || '').trim() || (btn.getAttribute('aria-label') || '').trim()))
})
"""


def _fallback_audit(facts: Dict[str, Any]) -> Dict[str, Any]:
    def flags(name: str) -> str:
        return "".join(str(int(value)) for value in facts[name]) or "-"
    return capture.evaluate("dom-check", facts["lang"], facts["main"], flags("images"), flags("buttons"))


def _load_playwright() -> Optional[Any]:
    try:
        from playwright.sync_api import sync_playwright  # type: ignore[import-not-found]
        return sync_playwright
    except Exception:
        return None


def _start_static_server(directory: Path) -> Tuple[socketserver.TCPServer, int]:
    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(directory))

    class QuietServer(socketserver.TCPServer):
        allow_reuse_address = True

    server = QuietServer(("127.0.0.1", 0), handler)
    port = int(server.server_address[1])
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, port


def capture_web(
    spike_dir: Path,
    out_dir: Path,
    *,
    browser_name: str = "chromium",
    cells: Optional[List[Dict[str, Any]]] = None,
    axe_script_path: Optional[Path] = None,
    playwright_factory: Optional[Callable[[], Any]] = None,
) -> Dict[str, Any]:
    """Capture headless Web screenshots, axe-core violations, and DOM geometry bounds."""
    out_dir.mkdir(parents=True, exist_ok=True)
    cells_dir = out_dir / "cells"
    cells_dir.mkdir(parents=True, exist_ok=True)

    factory = playwright_factory if playwright_factory is not None else _load_playwright()
    serve_root = spike_dir / "App" if (spike_dir / "App" / "index.html").is_file() else spike_dir
    probe = capture.evaluate("probe-web", factory is not None, (serve_root / "index.html").is_file(),
                             playwright_factory is not None)
    if probe == 1:
        manifest = {
            "schemaVersion": "1.0",
            "platform": "web",
            "os": "web",
            **capture.result("SKIPPED"),
            "reason": "UNSUPPORTED_ENV",
            "message": "Playwright Python runtime not installed; returning honest SKIPPED (UNSUPPORTED_ENV).",
            "cells": [],
        }
        (out_dir / "capture-manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
        return manifest

    if probe == 2:
        manifest = {
            "schemaVersion": "1.0",
            "platform": "web",
            "os": "web",
            **capture.result("INFRA_ERROR"),
            "reason": "INDEX_HTML_MISSING",
            "message": f"No index.html found under {serve_root}",
            "cells": [],
        }
        (out_dir / "capture-manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
        return manifest

    server = None
    url = "http://127.0.0.1:0/index.html"
    if (serve_root / "index.html").is_file():
        server, port = _start_static_server(serve_root)
        url = f"http://127.0.0.1:{port}/index.html"

    target_cells = list(WEB_CAPTURE_CELLS) if cells is None else cells
    captured_cells: List[Dict[str, Any]] = []
    total_axe_violations = 0
    states_captured = capture.states()
    frames = set()

    try:
        with factory() as pw:
            browser_type = getattr(pw, browser_name, None)
            if browser_type is None:
                manifest = {
                    "schemaVersion": "1.0",
                    "platform": "web",
                    "os": "web",
                    **capture.result("SKIPPED"),
                    "reason": "UNSUPPORTED_ENV",
                    "message": f"Playwright browser engine {browser_name!r} unavailable.",
                    "cells": [],
                }
                (out_dir / "capture-manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
                return manifest

            try:
                browser = browser_type.launch(headless=True)
            except Exception as exc:
                manifest = {
                    "schemaVersion": "1.0",
                    "platform": "web",
                    "os": "web",
                    **capture.result("SKIPPED"),
                    "reason": "UNSUPPORTED_ENV",
                    "message": f"Playwright browser launch unavailable: {exc}",
                    "cells": [],
                }
                (out_dir / "capture-manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
                return manifest

            try:
                for cell in target_cells:
                    cell_id = cell["id"]
                    scheme = cell.get("colorScheme", "light")
                    vp = cell.get("viewport", {"width": 1280, "height": 800})
                    state_key = cell.get("state", "multi_view")

                    context = browser.new_context(viewport=vp, color_scheme=scheme)
                    page = context.new_page()
                    page.goto(url, wait_until="networkidle")

                    if state_key in WEB_ACTIONS and not page.evaluate(WEB_ACTIONS[state_key]):
                        context.close()
                        return {"platform": "web", **capture.result("INFRA_ERROR"),
                                "reason": f"UNOBSERVED_STATE:{cell_id}", "cells": captured_cells}

                    png_path = cells_dir / f"{cell_id}.png"
                    dom_path = cells_dir / f"{cell_id}.dom.json"
                    axe_path = cells_dir / f"{cell_id}.axe.json"

                    page.screenshot(path=str(png_path), full_page=False)
                    dom_bounds = page.evaluate(DOM_BOUNDS_JS)

                    if axe_script_path and axe_script_path.is_file():
                        page.add_script_tag(path=str(axe_script_path))
                        axe_result = page.evaluate("async () => await axe.run()")
                    else:
                        axe_result = _fallback_audit(page.evaluate(DOM_ACCESSIBILITY_JS))

                    dom_path.write_text(json.dumps(dom_bounds, indent=2), encoding="utf-8")
                    axe_path.write_text(json.dumps(axe_result, indent=2), encoding="utf-8")

                    if not isinstance(axe_result, dict) or not isinstance(axe_result.get("violations"), list):
                        context.close()
                        return {"platform": "web", **capture.result("INFRA_ERROR"),
                                "reason": f"INVALID_AXE_REPORT:{cell_id}", "cells": captured_cells}
                    violations = axe_result["violations"]
                    total_axe_violations += len(violations)

                    issue = capture.record_frame(states_captured, frames, scheme, state_key, png_path, dom_path)
                    if issue:
                        context.close()
                        return {"platform": "web", **capture.result("INFRA_ERROR"),
                                "reason": f"{issue}:{cell_id}", "cells": captured_cells}

                    captured_cells.append(
                        {
                            "id": cell_id,
                            "colorScheme": scheme,
                            "state": state_key,
                            "image": f"cells/{cell_id}.png",
                            "domBounds": f"cells/{cell_id}.dom.json",
                            "geometry": f"cells/{cell_id}.dom.json",
                            "axeReport": f"cells/{cell_id}.axe.json",
                            "axeViolations": len(violations),
                        }
                    )
                    context.close()
            finally:
                browser.close()
    finally:
        if server is not None:
            server.shutdown()
            server.server_close()

    manifest = {
        "schemaVersion": "1.0",
        "platform": "web",
        "os": "web",
        "browser": browser_name,
        **capture.result("OK", target_cells, captured_cells),
        "bundleId": "review.faber.web.spike",
        "windowTitle": "Faber Web App",
        "states": states_captured,
        "axeViolationCount": total_axe_violations,
        "cells": captured_cells,
    }
    (out_dir / "capture-manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    return manifest


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber Web Headless Playwright Capture Driver")
    parser.add_argument("spike_dir", type=Path, help="Path to Web spike directory")
    parser.add_argument("--out", type=Path, required=True, help="Output bundle directory")
    parser.add_argument("--browser", choices=("chromium", "webkit"), default="chromium")
    parser.add_argument("--axe-script", type=Path, default=None, help="Optional local axe.min.js path")
    parser.add_argument("--json", action="store_true", help="Output JSON manifest")
    args = parser.parse_args(argv)

    result = capture_web(
        args.spike_dir,
        args.out,
        browser_name=args.browser,
        axe_script_path=args.axe_script,
    )
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print(f"Web capture: {result.get('status')} ({len(result.get('cells', []))} cells)")
    return capture.exit_code(result.get("status", "UNKNOWN"))


if __name__ == "__main__":
    sys.exit(main())
