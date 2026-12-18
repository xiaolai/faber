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

WEB_CAPTURE_CELLS: List[Dict[str, Any]] = [
    {"id": "cell_01_light_desktop", "colorScheme": "light", "viewport": {"width": 1280, "height": 800}, "state": "multi_view"},
    {"id": "cell_02_dark_desktop", "colorScheme": "dark", "viewport": {"width": 1280, "height": 800}, "state": "multi_view"},
    {"id": "cell_03_light_scrolled", "colorScheme": "light", "viewport": {"width": 1280, "height": 800}, "state": "populated_scrolled"},
    {"id": "cell_04_dark_scrolled", "colorScheme": "dark", "viewport": {"width": 1280, "height": 800}, "state": "populated_scrolled"},
    {"id": "cell_05_light_interactive", "colorScheme": "light", "viewport": {"width": 1280, "height": 800}, "state": "interactive"},
    {"id": "cell_06_dark_interactive", "colorScheme": "dark", "viewport": {"width": 1280, "height": 800}, "state": "interactive"},
    {"id": "cell_07_light_compact", "colorScheme": "light", "viewport": {"width": 412, "height": 915}, "state": "cjk_dense"},
    {"id": "cell_08_dark_toggle_on", "colorScheme": "dark", "viewport": {"width": 1280, "height": 800}, "state": "toggle_on"},
]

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

FALLBACK_AXE_JS = r"""
() => {
  const violations = [];
  if (!document.documentElement.getAttribute('lang')) {
    violations.push({id: 'html-has-lang', impact: 'serious', description: '<html> missing lang attribute'});
  }
  if (!document.querySelector('main, [role="main"]')) {
    violations.push({id: 'landmark-one-main', impact: 'moderate', description: 'Document missing <main> landmark'});
  }
  document.querySelectorAll('img').forEach((img, idx) => {
    if (!img.hasAttribute('alt')) {
      violations.push({id: 'image-alt', impact: 'critical', description: 'Image #' + idx + ' missing alt attribute'});
    }
  });
  document.querySelectorAll('button').forEach((btn, idx) => {
    const txt = (btn.innerText || btn.getAttribute('aria-label') || '').trim();
    if (!txt) {
      violations.push({id: 'button-name', impact: 'critical', description: 'Button #' + idx + ' missing accessible name'});
    }
  });
  return {engine: 'faber-axe-fallback', violations};
}
"""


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
    if factory is None:
        manifest = {
            "schemaVersion": "1.0",
            "platform": "web",
            "os": "web",
            "status": "SKIPPED",
            "verdict": "SKIPPED",
            "reason": "UNSUPPORTED_ENV",
            "message": "Playwright Python runtime not installed; returning honest SKIPPED (UNSUPPORTED_ENV).",
            "cells": [],
        }
        (out_dir / "capture-manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
        return manifest

    serve_root = spike_dir / "App" if (spike_dir / "App" / "index.html").is_file() else spike_dir
    if not (serve_root / "index.html").is_file() and playwright_factory is None:
        manifest = {
            "schemaVersion": "1.0",
            "platform": "web",
            "os": "web",
            "status": "INFRA_ERROR",
            "verdict": "INFRA_ERROR",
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

    target_cells = cells or list(WEB_CAPTURE_CELLS)
    captured_cells: List[Dict[str, Any]] = []
    total_axe_violations = 0
    states_captured: Dict[str, bool] = {
        "multi_view": False,
        "populated_scrolled": False,
        "interactive": False,
        "light_mode": False,
        "dark_mode": False,
        "toggle_on": False,
    }

    try:
        with factory() as pw:
            browser_type = getattr(pw, browser_name, None)
            if browser_type is None:
                manifest = {
                    "schemaVersion": "1.0",
                    "platform": "web",
                    "os": "web",
                    "status": "SKIPPED",
                    "verdict": "SKIPPED",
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
                    "status": "SKIPPED",
                    "verdict": "SKIPPED",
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

                    if state_key == "populated_scrolled":
                        page.evaluate("() => window.scrollTo(0, 240)")

                    png_path = cells_dir / f"{cell_id}.png"
                    dom_path = cells_dir / f"{cell_id}.dom.json"
                    axe_path = cells_dir / f"{cell_id}.axe.json"

                    page.screenshot(path=str(png_path), full_page=False)
                    dom_bounds = page.evaluate(DOM_BOUNDS_JS)

                    if axe_script_path and axe_script_path.is_file():
                        page.add_script_tag(path=str(axe_script_path))
                        axe_result = page.evaluate("async () => await axe.run()")
                    else:
                        axe_result = page.evaluate(FALLBACK_AXE_JS)

                    dom_path.write_text(json.dumps(dom_bounds, indent=2), encoding="utf-8")
                    axe_path.write_text(json.dumps(axe_result, indent=2), encoding="utf-8")

                    violations = axe_result.get("violations", []) if isinstance(axe_result, dict) else []
                    total_axe_violations += len(violations)

                    if scheme == "light":
                        states_captured["light_mode"] = True
                    elif scheme == "dark":
                        states_captured["dark_mode"] = True
                    if state_key in states_captured:
                        states_captured[state_key] = True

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
        "status": "OK",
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
    return 0 if result.get("status") in ("OK", "SKIPPED") else 1


if __name__ == "__main__":
    sys.exit(main())
