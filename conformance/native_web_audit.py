#!/usr/bin/env python3
"""Fast local headless Web native audit driver (`conformance/native_web_audit.py`).

Serves the project's `web/` directory strictly on `127.0.0.1:0` (with `.js` MIME type
and path containment), drives Playwright headless Chromium across `routes × fixtures ×
themes × locales`, captures `ariaSnapshot()`, DOM/icon bounds, and PNG screenshots,
executes axe-core (`@axe-core/playwright` or direct `axe-core` injection — honestly
reporting `UNMEASURED` when absent, NEVER faking `PASS`), runs `live_visual_detectors.py`
(`VIS-BLANK-TILE`, `VIS-ICON-GEOMETRY`, `I18N-UNTRANSLATED-ZH`), and checks/updates
`.faber/snapshots/web/<route>/<state>.tree.yaml`.
"""

from __future__ import annotations

import argparse
import functools
import http.server
import json
import mimetypes
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import urllib.parse
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

if __package__ in (None, ""):
    _CONFORMANCE_DIR = str(Path(__file__).resolve().parent)
    if _CONFORMANCE_DIR not in sys.path:
        sys.path.insert(0, _CONFORMANCE_DIR)
    from live_visual_detectors import detect_jumping_action, run_live_visual_detectors  # type: ignore[import-not-found]
    from semantic_tree import compare_or_update_snapshot, diff_to_findings, normalize_semantic_tree  # type: ignore[import-not-found]
    from yaml_compat import loads_yaml  # type: ignore[import-not-found]
else:
    from .live_visual_detectors import detect_jumping_action, run_live_visual_detectors
    from .semantic_tree import compare_or_update_snapshot, diff_to_findings, normalize_semantic_tree
    from .yaml_compat import loads_yaml

EXIT_PASS, EXIT_FAIL, EXIT_USAGE, EXIT_INFRA = 0, 1, 2, 3

MIME_MAP = {
    ".html": "text/html; charset=utf-8",
    ".htm": "text/html; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".mjs": "text/javascript; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".json": "application/json; charset=utf-8",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".webp": "image/webp",
    ".ico": "image/x-icon",
    ".wasm": "application/wasm",
    ".woff2": "font/woff2",
}


class _ContainedStaticHandler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, **MIME_MAP}

    def __init__(self, *args: Any, directory: str, **kwargs: Any) -> None:
        self._root_resolved = Path(directory).resolve()
        super().__init__(*args, directory=directory, **kwargs)

    def translate_path(self, path: str) -> str:
        raw = super().translate_path(path)
        candidate = Path(raw).resolve()
        if not candidate.is_relative_to(self._root_resolved):
            return str(self._root_resolved / "__forbidden__")
        return str(candidate)

    def guess_type(self, path: str) -> str:
        ext = Path(path).suffix.lower()
        if ext in MIME_MAP:
            return MIME_MAP[ext]
        guessed, _ = mimetypes.guess_type(path)
        return guessed or "application/octet-stream"

    def log_message(self, format: str, *args: Any) -> None:
        return


def start_loopback_server(web_dir: Path) -> Tuple[http.server.ThreadingHTTPServer, threading.Thread, str]:
    handler = functools.partial(_ContainedStaticHandler, directory=str(web_dir.resolve()))
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, thread, f"http://127.0.0.1:{port}"


def _build_node_env(project_root: Path) -> Tuple[Dict[str, str], List[str]]:
    env = dict(os.environ)
    paths: List[str] = []
    if env.get("NODE_PATH"):
        paths.extend(p for p in env["NODE_PATH"].split(os.pathsep) if p)
    local_nm = project_root / "web" / "node_modules"
    root_nm = project_root / "node_modules"
    for candidate in (local_nm, root_nm):
        if candidate.is_dir():
            paths.append(str(candidate))
    npm = shutil.which("npm")
    if npm:
        try:
            proc = subprocess.run([npm, "root", "-g"], capture_output=True, text=True, timeout=5, check=False)
            g_root = proc.stdout.strip()
            if g_root and Path(g_root).is_dir() and g_root not in paths:
                paths.append(g_root)
        except (OSError, subprocess.SubprocessError):
            pass
    env["NODE_PATH"] = os.pathsep.join(paths)
    return env, paths


def probe_node_playwright_capabilities(project_root: Path) -> Dict[str, Any]:
    node = shutil.which("node")
    if not node:
        return {
            "nodeAvailable": False,
            "playwrightModule": None,
            "chromiumExecutable": None,
            "axeMode": None,
            "status": "UNMEASURED",
            "reason": "NODE_MISSING",
            "remediation": "Install Node.js (>=20), then run `npm install -g playwright axe-core && npx playwright install chromium`.",
        }
    env, node_paths = _build_node_env(project_root)
    probe_js = r"""
const fs = require("fs");
let pwMod = null, pw = null;
for (const name of ["playwright", "playwright-core", "@playwright/test"]) {
  try { pw = require(name); pwMod = name; break; } catch {}
}
let chromiumPath = null;
if (pw && pw.chromium && typeof pw.chromium.executablePath === "function") {
  try {
    const p = pw.chromium.executablePath();
    if (p && fs.existsSync(p)) chromiumPath = p;
  } catch {}
}
if (!chromiumPath) {
  const os = require("os"), path = require("path");
  const cacheDirs = [
    path.join(os.homedir(), "Library/Caches/ms-playwright"),
    path.join(os.homedir(), ".cache/ms-playwright"),
  ];
  for (const dir of cacheDirs) {
    if (!fs.existsSync(dir)) continue;
    const entries = fs.readdirSync(dir).filter(e => e.startsWith("chromium_headless_shell-") || e.startsWith("chromium-")).sort().reverse();
    for (const e of entries) {
      const candidates = [
        path.join(dir, e, "chrome-mac-arm64", "Google Chrome for Testing.app", "Contents", "MacOS", "Google Chrome for Testing"),
        path.join(dir, e, "chrome-mac-arm64", "chrome-headless-shell"),
        path.join(dir, e, "chrome-mac", "Chromium.app", "Contents", "MacOS", "Chromium"),
        path.join(dir, e, "chrome-linux", "chrome"),
        path.join(dir, e, "chrome-headless-shell-mac-arm64", "chrome-headless-shell"),
      ];
      for (const c of candidates) {
        if (fs.existsSync(c)) { chromiumPath = c; break; }
      }
      if (chromiumPath) break;
    }
    if (chromiumPath) break;
  }
}
let axeMode = null, axePath = null;
try { require.resolve("@axe-core/playwright"); axeMode = "axe-playwright"; } catch {}
if (!axeMode) {
  try { axePath = require.resolve("axe-core/axe.min.js"); axeMode = "axe-core"; } catch {}
}
console.log(JSON.stringify({ pwMod, chromiumPath, axeMode, axePath }));
"""
    try:
        proc = subprocess.run([node, "-e", probe_js], env=env, capture_output=True, text=True, timeout=15, check=False)
    except (OSError, subprocess.SubprocessError) as exc:
        return {
            "nodeAvailable": True,
            "playwrightModule": None,
            "chromiumExecutable": None,
            "axeMode": None,
            "status": "INFRA_ERROR",
            "reason": "NODE_PROBE_FAILED",
            "remediation": f"Node capability probe failed: {exc}",
        }
    if proc.returncode != 0:
        return {
            "nodeAvailable": True,
            "playwrightModule": None,
            "chromiumExecutable": None,
            "axeMode": None,
            "status": "INFRA_ERROR",
            "reason": "NODE_PROBE_FAILED",
            "remediation": proc.stderr.strip() or "Failed to run Node capability probe.",
        }
    try:
        info = json.loads(proc.stdout.strip().splitlines()[-1])
    except (ValueError, IndexError):
        return {
            "nodeAvailable": True,
            "playwrightModule": None,
            "chromiumExecutable": None,
            "axeMode": None,
            "status": "INFRA_ERROR",
            "reason": "NODE_PROBE_INVALID_JSON",
            "remediation": f"Unexpected Node probe output: {proc.stdout.strip()[:200]}",
        }

    pw_mod = info.get("pwMod")
    chromium_path = info.get("chromiumPath")
    if not pw_mod:
        return {
            "nodeAvailable": True,
            "playwrightModule": None,
            "chromiumExecutable": chromium_path,
            "axeMode": info.get("axeMode"),
            "axePath": info.get("axePath"),
            "nodePaths": node_paths,
            "status": "UNMEASURED",
            "reason": "PLAYWRIGHT_MISSING",
            "remediation": "Install Playwright (`npm install -g playwright` or `npm install -D @playwright/test`) and Chromium (`npx playwright install chromium`).",
        }
    if not chromium_path:
        return {
            "nodeAvailable": True,
            "playwrightModule": pw_mod,
            "chromiumExecutable": None,
            "axeMode": info.get("axeMode"),
            "axePath": info.get("axePath"),
            "nodePaths": node_paths,
            "status": "UNMEASURED",
            "reason": "CHROMIUM_MISSING",
            "remediation": "Install Chromium browser binary via `npx playwright install chromium`.",
        }
    return {
        "nodeAvailable": True,
        "playwrightModule": pw_mod,
        "chromiumExecutable": chromium_path,
        "axeMode": info.get("axeMode"),
        "axePath": info.get("axePath"),
        "nodePaths": node_paths,
        "status": "READY",
        "reason": None,
        "remediation": None if info.get("axeMode") else "Install axe-core (`npm install -g axe-core` or `npm install -D @axe-core/playwright`) for WCAG runtime checks.",
    }


def _load_web_config(project_root: Path, *, explicit_routes: Optional[List[str]] = None) -> Dict[str, Any]:
    web_dir = project_root / "web"
    route_paths: Dict[str, str] = {}
    ready_selectors: Dict[str, str] = {}
    routes: List[str] = []
    manifest_path = project_root / "faber.yaml"
    if manifest_path.is_file():
        try:
            doc = loads_yaml(manifest_path.read_text(encoding="utf-8"))
        except Exception:
            doc = {}
        if isinstance(doc, dict):
            targets = doc.get("targets") or {}
            web_target: Optional[Dict[str, Any]] = None
            web_target_id: Optional[str] = None
            if isinstance(targets, dict):
                for tkey, tval in targets.items():
                    if not isinstance(tval, dict):
                        continue
                    tplat = str(tval.get("platform") or "").strip().lower()
                    if tplat == "web":
                        web_target = tval
                        web_target_id = str(tkey)
                        break
                if web_target is None and isinstance(targets.get("web"), dict):
                    web_target = targets["web"]
                    web_target_id = "web"
            if isinstance(web_target, dict):
                serve = web_target.get("serve") or {}
                argv = serve.get("argv") if isinstance(serve, dict) else None
                if isinstance(argv, list) and len(argv) == 2 and argv[0] == "__faber_static__":
                    candidate = (project_root / str(argv[1])).resolve()
                    if candidate.is_relative_to(project_root.resolve()) and candidate.is_dir():
                        web_dir = candidate
            raw_routes = doc.get("routes")
            if isinstance(raw_routes, dict):
                for rname, rval in raw_routes.items():
                    if not isinstance(rval, dict):
                        continue
                    # Resolve route config by matched web target ID first, then fallback to "web".
                    web_cfg = rval.get(web_target_id) if web_target_id else None
                    if not isinstance(web_cfg, dict):
                        web_cfg = rval.get("web")
                    if isinstance(web_cfg, dict):
                        if web_cfg.get("open"):
                            route_paths[str(rname)] = str(web_cfg["open"])
                        if web_cfg.get("ready"):
                            ready_selectors[str(rname)] = str(web_cfg["ready"])
                    routes.append(str(rname))

    if explicit_routes:
        routes = [r for r in explicit_routes if r]
    if not routes:
        routes = ["home"]
    return {"webDir": web_dir, "routes": routes, "routePaths": route_paths, "readySelectors": ready_selectors}


def _merge_query_url(base_url: str, route_open: Optional[str], route: str, fixture: str, theme: str, locale: str) -> str:
    raw = route_open if route_open else f"/?faber_route={urllib.parse.quote(route)}"
    parsed = urllib.parse.urlparse(raw)
    if parsed.scheme in ("http", "https"):
        base = urllib.parse.urlunparse((parsed.scheme, parsed.netloc, parsed.path or "/", "", "", ""))
    else:
        rel_path = parsed.path or "/"
        if not rel_path.startswith("/"):
            rel_path = "/" + rel_path
        base = f"{base_url.rstrip('/')}{rel_path}"
    query = dict(urllib.parse.parse_qsl(parsed.query, keep_blank_values=True))
    query.setdefault("faber_route", route)
    query["faber_fixture"] = fixture
    query["faber_theme"] = theme
    query["faber_lang"] = locale
    return f"{base}?{urllib.parse.urlencode(query)}"


_NODE_RUNNER_JS = r"""
const fs = require("fs");
const path = require("path");

async function main() {
  const cfgPath = process.argv[2];
  const cfg = JSON.parse(fs.readFileSync(cfgPath, "utf8"));
  const pw = require(cfg.playwrightModule);
  let AxeBuilder = null;
  if (cfg.axeMode === "axe-playwright") {
    try { AxeBuilder = require("@axe-core/playwright").default || require("@axe-core/playwright"); } catch {}
  }
  const launchOpts = { headless: true };
  if (cfg.chromiumExecutable) launchOpts.executablePath = cfg.chromiumExecutable;

  let browser;
  const cells = [];
  try {
    browser = await pw.chromium.launch(launchOpts);
    for (const cell of cfg.cells) {
      const context = await browser.newContext({
        viewport: { width: cfg.width, height: cfg.height },
        colorScheme: cell.theme === "dark" ? "dark" : "light",
        locale: cell.locale,
      });
      const page = await context.newPage();
      const pageErrors = [];
      const consoleErrors = [];
      page.on("pageerror", err => pageErrors.push(String(err)));
      page.on("console", msg => { if (msg.type() === "error") consoleErrors.push(msg.text()); });

      const resp = await page.goto(cell.url, { waitUntil: cfg.waitUntil || "load", timeout: 15000 });
      const navHttpStatus = resp ? resp.status() : null;
      if (navHttpStatus !== null && navHttpStatus >= 400) {
        cells.push({
          cellId: cell.cellId,
          route: cell.route,
          fixture: cell.fixture,
          theme: cell.theme,
          locale: cell.locale,
          url: cell.url,
          navHttpStatus,
          navError: `HTTP ${navHttpStatus}`,
          readyError: null,
          ariaSnapshot: null,
          ariaError: null,
          screenshotPath: null,
          dom: null,
          axeStatus: "UNMEASURED",
          axeViolations: [],
          axeError: null,
          pageErrors,
          consoleErrors,
        });
        await context.close();
        continue;
      }

      let readyError = null;
      if (cell.readySelector) {
        try {
          await page.locator(cell.readySelector).first().waitFor({ state: "visible", timeout: 10000 });
        } catch (e) {
          readyError = String(e);
        }
      }
      await page.waitForTimeout(80);

      let ariaSnapshot = null;
      let ariaError = null;
      try {
        ariaSnapshot = await page.locator("body").ariaSnapshot();
        if (typeof ariaSnapshot !== "string" || !ariaSnapshot.trim()) {
          ariaError = "ariaSnapshot() returned empty output";
        }
      } catch (e) {
        ariaError = String(e);
      }

      const dom = await page.evaluate(() => {
        const elems = [];
        const nodes = Array.from(document.querySelectorAll("header,nav,main,aside,footer,h1,h2,h3,a,button,input,textarea,select,label,form,img,svg,article,p,li,span,[role],[data-testid]"));
        let idx = 0;
        const idMap = new WeakMap();
        for (const el of nodes) {
          const style = window.getComputedStyle(el);
          if (style.display === "none" || style.visibility === "hidden" || parseFloat(style.opacity || "1") === 0) continue;
          const r = el.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) continue;
          const tag = el.tagName.toLowerCase();
          const role = (el.getAttribute("role") || tag).toLowerCase();
          const id = el.getAttribute("data-testid") || el.id || `dom-${idx++}`;
          idMap.set(el, id);
          const parentId = el.parentElement ? (idMap.get(el.parentElement) || el.parentElement.getAttribute("data-testid") || el.parentElement.id || el.parentElement.tagName.toLowerCase()) : "";
          const ariaLabel = el.getAttribute("aria-label") || "";
          const directText = Array.from(el.childNodes).filter(n => n.nodeType === 3).map(n => n.textContent || "").join(" ").trim();
          const entry = {
            id,
            role,
            tag,
            parentRef: parentId,
            rect: { x: r.x, y: r.y, width: r.width, height: r.height },
            name: ariaLabel || el.getAttribute("alt") || directText,
            visible: true,
          };
          if (tag === "input") {
            entry.type = el.getAttribute("type") || "text";
          }
          if (tag === "img") {
            entry.naturalWidth = el.naturalWidth;
            entry.naturalHeight = el.naturalHeight;
          }
          elems.push(entry);
        }
        const main = document.querySelector("main");
        const contentRegions = [];
        if (main) {
          const mr = main.getBoundingClientRect();
          if (mr.width > 0 && mr.height > 0) {
            contentRegions.push({ id: main.getAttribute("data-testid") || "main", x: mr.x, y: mr.y, width: mr.width, height: mr.height });
          }
        }
        return {
          elements: elems,
          contentRegions,
          lang: document.documentElement.lang || "",
          theme: document.documentElement.dataset.theme || "",
          viewport: { x: 0, y: 0, width: window.innerWidth, height: window.innerHeight },
          devicePixelRatio: window.devicePixelRatio || 1,
        };
      });

      const screenshotPath = path.join(cfg.outDir, `${cell.cellId}.png`);
      await page.screenshot({ path: screenshotPath, fullPage: false });

      let axeStatus = "UNMEASURED";
      let axeViolations = [];
      let axeError = null;
      if (AxeBuilder) {
        try {
          const res = await new AxeBuilder({ page }).analyze();
          axeStatus = "MEASURED";
          axeViolations = res.violations || [];
        } catch (e) {
          axeStatus = "INFRA_ERROR";
          axeError = String(e);
        }
      } else if (cfg.axeMode === "axe-core" && cfg.axePath) {
        try {
          await page.addScriptTag({ path: cfg.axePath });
          const res = await page.evaluate(async () => await window.axe.run(document));
          axeStatus = "MEASURED";
          axeViolations = res.violations || [];
        } catch (e) {
          axeStatus = "INFRA_ERROR";
          axeError = String(e);
        }
      }

      cells.push({
        cellId: cell.cellId,
        route: cell.route,
        fixture: cell.fixture,
        theme: cell.theme,
        locale: cell.locale,
        url: cell.url,
        navHttpStatus,
        navError: null,
        readyError,
        screenshotPath,
        ariaSnapshot,
        ariaError,
        dom,
        axeStatus,
        axeViolations,
        axeError,
        pageErrors,
        consoleErrors,
      });
      await context.close();
    }
  } finally {
    if (browser) await browser.close();
  }
  fs.writeFileSync(cfg.resultPath, JSON.stringify({ cells }, null, 2), "utf8");
}

main().catch(err => {
  process.stderr.write(String(err && err.stack ? err.stack : err) + "\n");
  process.exit(1);
});
"""


def run_web_native_audit(
    project_root: Path,
    *,
    url: Optional[str] = None,
    routes: Optional[List[str]] = None,
    fixtures: Optional[List[str]] = None,
    themes: Optional[List[str]] = None,
    locales: Optional[List[str]] = None,
    update_snapshots: bool = False,
    allow_unmeasured: bool = False,
    wait_until: str = "load",
    viewport_width: int = 1280,
    viewport_height: int = 800,
    out_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    """Run headless Playwright web audit and return a canonical native audit receipt."""
    project_root = project_root.resolve()
    cfg = _load_web_config(project_root, explicit_routes=routes)
    web_dir: Path = cfg["webDir"]

    if not url and not web_dir.is_dir():
        return {
            "platform": "web",
            "status": "UNMEASURED",
            "reason": "WEB_DIR_MISSING",
            "exitCode": EXIT_INFRA,
            "axeStatus": "UNMEASURED",
            "snapshotUpdated": False,
            "snapshots": [],
            "cells": [],
            "findings": [],
            "detail": f"No web directory found at {web_dir} and no --url supplied.",
            "remediation": "Create web/ or pass --url http://127.0.0.1:<port>.",
        }

    caps = probe_node_playwright_capabilities(project_root)
    if caps["status"] != "READY":
        return {
            "platform": "web",
            "status": caps["status"],
            "reason": caps["reason"],
            "exitCode": EXIT_INFRA,
            "axeStatus": "UNMEASURED",
            "snapshotUpdated": False,
            "snapshots": [],
            "cells": [],
            "findings": [],
            "detail": caps["remediation"],
            "remediation": caps["remediation"],
        }

    matrix_routes = cfg["routes"]
    matrix_fixtures = fixtures or ["empty", "populated"]
    matrix_themes = themes or ["light", "dark"]
    matrix_locales = locales or ["en", "zh-Hans"]

    server = None
    thread = None
    cleanup_dir: Optional[tempfile.TemporaryDirectory[str]] = None
    if out_dir is None:
        cleanup_dir = tempfile.TemporaryDirectory(prefix="faber-web-audit-")
        work_dir = Path(cleanup_dir.name)
    else:
        out_dir.mkdir(parents=True, exist_ok=True)
        work_dir = out_dir

    try:
        if url:
            base_url = url.rstrip("/")
        else:
            server, thread, base_url = start_loopback_server(web_dir)

        plan_cells = []
        for route in matrix_routes:
            route_open = cfg["routePaths"].get(route)
            ready_selector = cfg["readySelectors"].get(route)
            for fixture in matrix_fixtures:
                for theme in matrix_themes:
                    for locale in matrix_locales:
                        state_slug = f"{fixture}-{theme}-{locale}"
                        cell_id = f"{route}-{state_slug}"
                        cell_url = _merge_query_url(base_url, route_open, route, fixture, theme, locale)
                        plan_cells.append({
                            "cellId": cell_id,
                            "route": route,
                            "fixture": fixture,
                            "theme": theme,
                            "locale": locale,
                            "stateSlug": state_slug,
                            "url": cell_url,
                            "readySelector": ready_selector,
                        })

        script_path = work_dir / "run_playwright_audit.js"
        cfg_path = work_dir / "audit_config.json"
        result_path = work_dir / "audit_result.json"
        script_path.write_text(_NODE_RUNNER_JS, encoding="utf-8")
        cfg_path.write_text(json.dumps({
            "playwrightModule": caps["playwrightModule"],
            "chromiumExecutable": caps["chromiumExecutable"],
            "axeMode": caps["axeMode"],
            "axePath": caps.get("axePath"),
            "waitUntil": wait_until,
            "width": viewport_width,
            "height": viewport_height,
            "outDir": str(work_dir),
            "resultPath": str(result_path),
            "cells": plan_cells,
        }), encoding="utf-8")

        env, _ = _build_node_env(project_root)
        node = shutil.which("node") or "node"
        proc = subprocess.run(
            [node, str(script_path), str(cfg_path)],
            env=env,
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )
        if proc.returncode != 0 or not result_path.is_file():
            return {
                "platform": "web",
                "status": "INFRA_ERROR",
                "reason": "PLAYWRIGHT_RUN_FAILED",
                "exitCode": EXIT_INFRA,
                "axeStatus": "UNMEASURED",
                "snapshotUpdated": False,
                "snapshots": [],
                "cells": [],
                "findings": [],
                "detail": (proc.stderr or proc.stdout).strip()[:800] or "Playwright execution failed.",
                "remediation": "Verify Playwright Chromium installation via `npx playwright install chromium`.",
            }

        raw = json.loads(result_path.read_text(encoding="utf-8"))
        findings: List[Dict[str, Any]] = []
        snapshot_records: List[Dict[str, Any]] = []
        cell_summaries: List[Dict[str, Any]] = []
        any_axe_measured = False
        any_axe_unmeasured = False
        any_snapshot_missing = False
        any_snapshot_updated = False
        any_axe_infra = False
        any_aria_infra = False
        any_detector_unmeasured = False
        det_unmeasured_reasons: List[str] = []
        dom_by_key: Dict[Tuple[str, str, str, str], Dict[str, Any]] = {}

        for cell in raw.get("cells") or []:
            cell_id = str(cell["cellId"])
            route = str(cell["route"])
            fixture = str(cell["fixture"])
            theme = str(cell["theme"])
            locale = str(cell["locale"])
            state_slug = f"{fixture}-{theme}-{locale}"

            # 0. Reject failed HTTP navigations before snapshotting or counting measured
            nav_http_status = cell.get("navHttpStatus")
            if cell.get("navError") or (isinstance(nav_http_status, int) and nav_http_status >= 400):
                findings.append({
                    "ruleId": "WEB-NAV-HTTP-ERROR",
                    "source": "native-web",
                    "tier": "runtime",
                    "severity": "error",
                    "confidence": "measured",
                    "cellId": cell_id,
                    "path": "",
                    "line": 0,
                    "snippet": str(nav_http_status or cell.get("navError")),
                    "elementId": "document",
                    "message": f"Navigation to {cell.get('url')} returned HTTP {nav_http_status}.",
                    "metrics": {"httpStatus": nav_http_status},
                })
                any_detector_unmeasured = True
                if "NAV_HTTP_ERROR" not in det_unmeasured_reasons:
                    det_unmeasured_reasons.append("NAV_HTTP_ERROR")
                cell_summaries.append({
                    "cellId": cell_id,
                    "route": route,
                    "fixture": fixture,
                    "theme": theme,
                    "locale": locale,
                    "axeStatus": "UNMEASURED",
                    "axeViolationCount": 0,
                    "snapshotStatus": "INFRA_ERROR",
                    "navHttpStatus": nav_http_status,
                    "detectors": {"status": "UNMEASURED", "reason": "NAV_HTTP_ERROR"},
                    "pageErrorCount": len(cell.get("pageErrors") or []),
                    "consoleErrorCount": len(cell.get("consoleErrors") or []),
                })
                continue

            if cell.get("readyError"):
                findings.append({
                    "ruleId": "WEB-READY-SELECTOR-TIMEOUT",
                    "source": "native-web",
                    "tier": "runtime",
                    "severity": "error",
                    "confidence": "measured",
                    "cellId": cell_id,
                    "path": "",
                    "line": 0,
                    "snippet": str(cell.get("readyError"))[:120],
                    "elementId": route,
                    "message": f"Ready selector did not become visible for {cell_id}: {cell.get('readyError')}",
                    "metrics": {},
                })

            png_path = Path(cell["screenshotPath"]) if cell.get("screenshotPath") else None
            dom = cell.get("dom") or {}
            dpr = float(dom.get("devicePixelRatio") or 1.0)
            to_px = [dpr, 0.0, 0.0, dpr, 0.0, 0.0]

            # 1. Semantic tree snapshot comparison/update (never overwrite or emit empty tree on capture failure or ready timeout)
            aria_error = cell.get("ariaError")
            aria_text = cell.get("ariaSnapshot")
            if cell.get("readyError"):
                snap_res = {
                    "status": "INFRA_ERROR",
                    "updated": False,
                    "path": "",
                    "diff": None,
                }
                sem_tree = None
            elif aria_error or not isinstance(aria_text, str) or not aria_text.strip():
                any_aria_infra = True
                snap_res = {
                    "status": "INFRA_ERROR",
                    "updated": False,
                    "path": "",
                    "diff": None,
                }
                sem_tree = None
                findings.append({
                    "ruleId": "ARIA_CAPTURE_FAILED",
                    "source": "native-web",
                    "tier": "runtime",
                    "severity": "error",
                    "confidence": "measured",
                    "cellId": cell_id,
                    "path": "",
                    "line": 0,
                    "snippet": str(aria_error or "empty ariaSnapshot")[:120],
                    "elementId": "body",
                    "message": f"ariaSnapshot() capture failed for {cell_id}: {aria_error or 'empty snapshot'}",
                    "metrics": {},
                })
            else:
                sem_tree = normalize_semantic_tree(
                    aria_text,
                    platform="web",
                    route=route,
                    state=state_slug,
                    include_bounds=False,
                )
                snap_res = compare_or_update_snapshot(
                    project_root,
                    "web",
                    route,
                    state_slug,
                    sem_tree,
                    update_snapshots=update_snapshots,
                    ignore_bounds=True,
                )
                if snap_res["updated"]:
                    any_snapshot_updated = True
                if snap_res["status"] == "MISSING_BASELINE":
                    any_snapshot_missing = True
                elif snap_res["status"] == "FAIL" and snap_res.get("diff"):
                    findings.extend(
                        diff_to_findings(
                            snap_res["diff"],
                            cell_id=cell_id,
                            snapshot_file=Path(snap_res["path"]),
                            source="native-web",
                        )
                    )
            snapshot_records.append({
                "cellId": cell_id,
                "route": route,
                "state": state_slug,
                "status": snap_res["status"],
                "updated": snap_res["updated"],
                "path": snap_res["path"],
            })

            # 2. Live visual geometry & i18n detectors
            det_payload = {
                "platform": "web",
                "elements": dom.get("elements") or [],
                "contentRegions": dom.get("contentRegions") or [],
                "viewport": dom.get("viewport"),
                "locale": locale,
                "fixtureState": fixture,
            }
            dom_by_key[(route, theme, locale, fixture)] = det_payload
            det_findings, det_meta = run_live_visual_detectors(
                det_payload,
                image_path=png_path,
                semantic_tree=sem_tree,
                to_px=to_px,
                cell_id=cell_id,
                locale=locale,
                fixture_state=fixture,
            )
            blank_meta = det_meta.get("blankTile") or {}
            icon_meta = det_meta.get("iconGeometry") or {}
            if blank_meta.get("status") == "UNMEASURED":
                any_detector_unmeasured = True
                r = str(blank_meta.get("reason") or "BLANK_TILE_UNMEASURED")
                if r not in det_unmeasured_reasons:
                    det_unmeasured_reasons.append(r)
            if fixture == "populated" and icon_meta.get("status") == "UNMEASURED":
                any_detector_unmeasured = True
                if "ICON_GEOMETRY_UNMEASURED" not in det_unmeasured_reasons:
                    det_unmeasured_reasons.append("ICON_GEOMETRY_UNMEASURED")
            for df in det_findings:
                findings.append({
                    "ruleId": df.code,
                    "source": "native-web",
                    "tier": "runtime",
                    "severity": "error" if df.severity == "FAIL" else "warning",
                    "confidence": "measured",
                    "cellId": cell_id,
                    "path": "",
                    "line": 0,
                    "snippet": df.element_id,
                    "elementId": df.element_id,
                    "message": df.message,
                    "metrics": df.metrics,
                })

            # 3. axe-core violations
            axe_status = str(cell.get("axeStatus") or "UNMEASURED")
            if axe_status == "MEASURED":
                any_axe_measured = True
            elif axe_status == "INFRA_ERROR":
                any_axe_infra = True
            else:
                any_axe_unmeasured = True

            for viol in cell.get("axeViolations") or []:
                impact = str(viol.get("impact") or "moderate").lower()
                severity = "error" if impact in ("critical", "serious") else "warning"
                vid = str(viol.get("id") or "violation")
                nodes = viol.get("nodes") or []
                first_target = ""
                if nodes and isinstance(nodes[0], dict):
                    tgt = nodes[0].get("target")
                    if isinstance(tgt, list) and tgt:
                        first_target = str(tgt[0])
                findings.append({
                    "ruleId": f"AXE-{vid}",
                    "source": "native-web",
                    "tier": "runtime",
                    "severity": severity,
                    "confidence": "measured",
                    "cellId": cell_id,
                    "path": "",
                    "line": 0,
                    "snippet": first_target,
                    "elementId": first_target,
                    "message": str(viol.get("help") or viol.get("description") or vid),
                    "metrics": {"impact": impact, "nodeCount": len(nodes)},
                })

            # 4. Runtime page errors & console errors
            for perr in cell.get("pageErrors") or []:
                findings.append({
                    "ruleId": "WEB-PAGEERROR",
                    "source": "native-web",
                    "tier": "runtime",
                    "severity": "error",
                    "confidence": "measured",
                    "cellId": cell_id,
                    "path": "",
                    "line": 0,
                    "snippet": str(perr)[:120],
                    "elementId": "window",
                    "message": f"Uncaught page error: {perr}",
                    "metrics": {},
                })
            for cerr in cell.get("consoleErrors") or []:
                findings.append({
                    "ruleId": "WEB-CONSOLE-ERROR",
                    "source": "native-web",
                    "tier": "runtime",
                    "severity": "error",
                    "confidence": "measured",
                    "cellId": cell_id,
                    "path": "",
                    "line": 0,
                    "snippet": str(cerr)[:120],
                    "elementId": "console",
                    "message": f"Console error: {cerr}",
                    "metrics": {},
                })

            cell_summaries.append({
                "cellId": cell_id,
                "route": route,
                "fixture": fixture,
                "theme": theme,
                "locale": locale,
                "axeStatus": axe_status,
                "axeViolationCount": len(cell.get("axeViolations") or []),
                "snapshotStatus": snap_res["status"],
                "detectors": det_meta,
                "pageErrorCount": len(cell.get("pageErrors") or []),
                "consoleErrorCount": len(cell.get("consoleErrors") or []),
            })

        # 5. Cross-state VIS-JUMPING-ACTION detector (empty vs populated per route/theme/locale)
        seen_pairs: set[Tuple[str, str, str]] = set()
        for (route, theme, locale, fixture) in sorted(dom_by_key.keys()):
            pair_key = (route, theme, locale)
            if pair_key in seen_pairs:
                continue
            seen_pairs.add(pair_key)
            empty_doc = dom_by_key.get((route, theme, locale, "empty"))
            pop_doc = dom_by_key.get((route, theme, locale, "populated"))
            if empty_doc and pop_doc:
                jump_findings, _ = detect_jumping_action(
                    empty_doc, pop_doc, cell_id=f"{route}-{theme}-{locale}"
                )
                for jf in jump_findings:
                    findings.append({
                        "ruleId": jf.code,
                        "source": "native-web",
                        "tier": "runtime",
                        "severity": "error" if jf.severity == "FAIL" else "warning",
                        "confidence": "measured",
                        "cellId": jf.cell_id,
                        "path": "",
                        "line": 0,
                        "snippet": jf.element_id,
                        "elementId": jf.element_id,
                        "message": jf.message,
                        "metrics": jf.metrics,
                    })

        overall_axe = (
            "INFRA_ERROR" if any_axe_infra
            else ("UNMEASURED" if (any_axe_unmeasured or not any_axe_measured) else "MEASURED")
        )
        detectors_status = "UNMEASURED" if any_detector_unmeasured else "MEASURED"
        has_errors = any(f["severity"] == "error" for f in findings)
        remediation_parts: List[str] = []
        if overall_axe == "UNMEASURED":
            remediation_parts.append(caps["remediation"] or "Install axe-core for runtime WCAG auditing.")
        if any_detector_unmeasured:
            remediation_parts.append(
                f"Live visual detector(s) UNMEASURED ({', '.join(det_unmeasured_reasons)}); ensure Pillow is installed."
            )
        if any_snapshot_missing:
            remediation_parts.append("Run with --update-snapshots to record initial .faber/snapshots/web/**/*.tree.yaml baselines.")

        if any_aria_infra:
            status = "INFRA_ERROR"
            reason = "ARIA_CAPTURE_FAILED"
            exit_code = EXIT_INFRA
        elif has_errors:
            status = "FAIL"
            reason = "FINDINGS"
            exit_code = EXIT_FAIL
        elif any_axe_infra:
            status = "INFRA_ERROR"
            reason = "AXE_FAILED"
            exit_code = EXIT_INFRA
        elif overall_axe == "UNMEASURED":
            status = "UNMEASURED"
            reason = "AXE_MISSING"
            exit_code = EXIT_PASS if allow_unmeasured else EXIT_INFRA
        elif any_detector_unmeasured:
            status = "UNMEASURED"
            reason = det_unmeasured_reasons[0]
            exit_code = EXIT_PASS if allow_unmeasured else EXIT_INFRA
        elif any_snapshot_missing:
            status = "UNMEASURED"
            reason = "SNAPSHOT_BASELINE_MISSING"
            exit_code = EXIT_PASS if allow_unmeasured else EXIT_INFRA
        else:
            status = "PASS"
            reason = "OK"
            exit_code = EXIT_PASS

        return {
            "platform": "web",
            "status": status,
            "reason": reason,
            "exitCode": exit_code,
            "axeStatus": overall_axe,
            "detectorsStatus": detectors_status,
            "axeMode": caps.get("axeMode"),
            "snapshotUpdated": any_snapshot_updated,
            "snapshots": snapshot_records,
            "cells": cell_summaries,
            "findings": findings,
            "detail": (
                f"Audited {len(cell_summaries)} web cell(s) via {caps['playwrightModule']}"
                + (f" + {caps['axeMode']}" if caps.get("axeMode") else " (axe UNMEASURED)")
                + (f" (detectors UNMEASURED: {','.join(det_unmeasured_reasons)})" if any_detector_unmeasured else "")
                + f"; findings={len(findings)}, snapshotsUpdated={any_snapshot_updated}."
            ),
            "remediation": " ".join(remediation_parts) if remediation_parts else "",
        }
    finally:
        if server is not None:
            server.shutdown()
            server.server_close()
        if thread is not None:
            thread.join(timeout=2.0)
        if cleanup_dir is not None:
            cleanup_dir.cleanup()


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Faber headless Web native audit driver")
    parser.add_argument("project_root", type=Path, help="Project directory containing faber.yaml and/or web/")
    parser.add_argument("--url", default=None, help="Optional live loopback/target URL override")
    parser.add_argument("--routes", default=None, help="Comma-separated route names")
    parser.add_argument("--fixtures", default=None, help="Comma-separated fixtures (default: empty,populated)")
    parser.add_argument("--themes", default=None, help="Comma-separated themes (default: light,dark)")
    parser.add_argument("--locales", default=None, help="Comma-separated locales (default: en,zh-Hans)")
    parser.add_argument("--update-snapshots", action="store_true", help="Write/update .faber/snapshots/web/**/*.tree.yaml")
    parser.add_argument("--allow-unmeasured", action="store_true", help="Return exit 0 instead of EXIT_INFRA=3 on UNMEASURED/AXE_MISSING/SNAPSHOT_BASELINE_MISSING")
    parser.add_argument("--wait-until", choices=("load", "domcontentloaded", "networkidle", "commit"), default="load", help="Playwright navigation waitUntil strategy (default: load)")
    parser.add_argument("--out", type=Path, default=None, help="Optional directory to retain captured PNGs")
    parser.add_argument("--json", action="store_true", help="Emit JSON receipt")
    args = parser.parse_args(argv)

    def _split_csv(val: Optional[str]) -> Optional[List[str]]:
        if not val:
            return None
        return [item.strip() for item in val.split(",") if item.strip()]

    receipt = run_web_native_audit(
        args.project_root,
        url=args.url,
        routes=_split_csv(args.routes),
        fixtures=_split_csv(args.fixtures),
        themes=_split_csv(args.themes),
        locales=_split_csv(args.locales),
        update_snapshots=args.update_snapshots,
        allow_unmeasured=args.allow_unmeasured,
        wait_until=args.wait_until,
        out_dir=args.out,
    )
    if args.json:
        print(json.dumps(receipt, indent=2, ensure_ascii=False))
    else:
        print(f"[native:web] {receipt['status']} ({receipt['reason']}): {receipt['detail']}")
        for f in receipt.get("findings") or []:
            print(f"  - [{f['ruleId']}] ({f['confidence']}/{f['severity']}) {f.get('cellId') or '-'}: {f['message']}")
        if receipt.get("remediation"):
            print(f"  hint: {receipt['remediation']}")
    return int(receipt["exitCode"])


if __name__ == "__main__":
    raise SystemExit(main())
