"""Real non-mocked headless Playwright integration test for `conformance/native_web_audit.py`.

Skips cleanly ONLY when Node Playwright or Chromium is genuinely absent in the environment,
unless `FABER_REQUIRE_PLAYWRIGHT=1` is set (enforced in CI).
"""

from __future__ import annotations

import os
from pathlib import Path

import pytest

from conformance import native_web_audit


def _require_real_playwright(tmp_path: Path) -> dict:
    caps = native_web_audit.probe_node_playwright_capabilities(tmp_path)
    if caps["status"] == "INFRA_ERROR":
        pytest.fail(f"Playwright probe INFRA_ERROR ({caps['reason']}): {caps['remediation']}")
    if caps["status"] != "READY":
        msg = f"Real Playwright+Chromium unavailable ({caps['reason']}): {caps['remediation']}"
        if os.environ.get("FABER_REQUIRE_PLAYWRIGHT") == "1":
            pytest.fail(msg)
        pytest.skip(msg)
    return caps


def test_real_playwright_node_runner_dom_console_and_exit_policy(tmp_path: Path) -> None:
    caps = _require_real_playwright(tmp_path)
    require_ci = os.environ.get("FABER_REQUIRE_PLAYWRIGHT") == "1"
    if require_ci:
        assert caps.get("axeMode") is not None, "CI requires @axe-core/playwright or axe-core"

    web_dir = tmp_path / "web"
    web_dir.mkdir()
    (web_dir / "index.html").write_text(
        """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <link rel="icon" href="data:," />
  <title>Faber Wave C Fixture</title>
  <style>
    body { margin: 0; font-family: sans-serif; background: #ffffff; color: #111111; }
    main { padding: 16px; }
    .box { width: 120px; height: 40px; }
  </style>
</head>
<body>
  <main id="root">
    <h1>Settings</h1>
    <form aria-label="Profile">
      <label for="chk">Enable sync</label>
      <input id="chk" type="checkbox" checked />
      <textarea id="notes" aria-label="Notes">hello</textarea>
      <select id="mode" aria-label="Mode"><option>Fast</option></select>
      <button type="submit">Save</button>
    </form>
  </main>
  <script>
    console.error("wave-c-console-boom");
    setTimeout(() => {
      const m = document.getElementById("root");
      const marker = document.createElement("div");
      marker.id = "app-ready";
      marker.textContent = "Ready";
      m.appendChild(marker);
    }, 80);
  </script>
</body>
</html>
""",
        encoding="utf-8",
    )
    (tmp_path / "faber.yaml").write_text(
        """version: 1
targets:
  web:
    platform: web
    serve:
      argv: ["__faber_static__", "web"]
routes:
  home:
    web:
      open: "/"
      ready: "#app-ready"
""",
        encoding="utf-8",
    )

    out_dir = tmp_path / "out"
    receipt = native_web_audit.run_web_native_audit(
        tmp_path,
        routes=["home"],
        fixtures=["populated"],
        themes=["light"],
        locales=["en"],
        wait_until="load",
        update_snapshots=False,
        out_dir=out_dir,
    )
    assert receipt["cells"], f"Expected captured cell, got: {receipt}"
    cell = receipt["cells"][0]
    assert cell["consoleErrorCount"] == 1
    assert any(
        f["ruleId"] == "WEB-CONSOLE-ERROR" and "wave-c-console-boom" in f["message"]
        for f in receipt["findings"]
    )
    assert not any(f["ruleId"] == "WEB-READY-SELECTOR-TIMEOUT" for f in receipt["findings"])
    assert (out_dir / "home-populated-light-en.png").is_file()
    if require_ci:
        assert receipt["axeStatus"] == "MEASURED", f"CI requires axeStatus=MEASURED, got {receipt['axeStatus']}"
        assert receipt["detectorsStatus"] == "MEASURED", f"CI requires blankTile/detectors measured, got {cell['detectors']}"
        assert cell["detectors"]["blankTile"]["status"] in ("PASS", "FAIL")

    # Clean fixture with async readySelector and NO snapshot baseline yet.
    (web_dir / "index.html").write_text(
        """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <link rel="icon" href="data:," />
  <title>Clean Fixture</title>
</head>
<body>
  <main id="root">
    <h1>Home</h1>
    <form aria-label="Prefs">
      <label for="cb">Sync</label>
      <input id="cb" type="checkbox" />
      <textarea id="bio" aria-label="Bio">ok</textarea>
      <select id="sel" aria-label="Choice"><option>One</option></select>
    </form>
  </main>
  <script>
    setTimeout(() => {
      const m = document.getElementById("root");
      const marker = document.createElement("div");
      marker.id = "app-ready";
      marker.textContent = "Ready";
      m.appendChild(marker);
    }, 80);
  </script>
</body>
</html>
""",
        encoding="utf-8",
    )
    clean_receipt = native_web_audit.run_web_native_audit(
        tmp_path,
        routes=["home"],
        fixtures=["empty"],
        themes=["light"],
        locales=["en"],
        wait_until="load",
        update_snapshots=False,
        allow_unmeasured=False,
    )
    # Unconditionally assert default EXIT_INFRA (3) on fresh missing baseline / missing axe.
    assert clean_receipt["status"] == "UNMEASURED", f"Expected UNMEASURED, got {clean_receipt}"
    assert clean_receipt["reason"] in ("AXE_MISSING", "SNAPSHOT_BASELINE_MISSING")
    if require_ci:
        assert clean_receipt["axeStatus"] == "MEASURED"
        assert clean_receipt["reason"] == "SNAPSHOT_BASELINE_MISSING"
    assert clean_receipt["exitCode"] == native_web_audit.EXIT_INFRA
    opt_in = native_web_audit.run_web_native_audit(
        tmp_path,
        routes=["home"],
        fixtures=["empty"],
        themes=["light"],
        locales=["en"],
        wait_until="load",
        update_snapshots=False,
        allow_unmeasured=True,
    )
    assert opt_in["status"] == "UNMEASURED"
    assert opt_in["exitCode"] == native_web_audit.EXIT_PASS

    # Directly verify semantic capture + form/input/textarea/select/label DOM extraction via _NODE_RUNNER_JS.
    import json
    import shutil
    import subprocess

    server, thread, base_url = native_web_audit.start_loopback_server(web_dir)
    try:
        script_path = tmp_path / "runner.js"
        cfg_path = tmp_path / "cfg.json"
        res_path = tmp_path / "res.json"
        script_path.write_text(native_web_audit._NODE_RUNNER_JS, encoding="utf-8")
        cfg_path.write_text(
            json.dumps({
                "playwrightModule": caps["playwrightModule"],
                "chromiumExecutable": caps["chromiumExecutable"],
                "axeMode": caps["axeMode"],
                "axePath": caps.get("axePath"),
                "waitUntil": "load",
                "width": 1024,
                "height": 768,
                "outDir": str(tmp_path / "shots"),
                "resultPath": str(res_path),
                "cells": [{
                    "cellId": "home-clean",
                    "route": "home",
                    "fixture": "empty",
                    "theme": "light",
                    "locale": "en",
                    "url": base_url + "/",
                    "readySelector": "#app-ready",
                }],
            }),
            encoding="utf-8",
        )
        (tmp_path / "shots").mkdir(exist_ok=True)
        env, _ = native_web_audit._build_node_env(tmp_path)
        proc = subprocess.run(
            [shutil.which("node") or "node", str(script_path), str(cfg_path)],
            env=env,
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        )
        assert proc.returncode == 0, proc.stderr
        raw = json.loads(res_path.read_text(encoding="utf-8"))
        elems = raw["cells"][0]["dom"]["elements"]
        tags = {e.get("tag") for e in elems}
        assert {"form", "label", "input", "textarea", "select"} <= tags
        inp = next(e for e in elems if e.get("id") == "cb")
        assert inp.get("type") == "checkbox"
        assert '- checkbox "Sync"' in (raw["cells"][0]["ariaSnapshot"] or "")
        assert '- textbox "Bio"' in (raw["cells"][0]["ariaSnapshot"] or "")
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2.0)
