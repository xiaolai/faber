"""Exercise the built macOS binaries against a disposable daemon profile."""
import contextlib
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time
import zlib


def fixture(bright):
    def chunk(name, body):
        return struct.pack(">I", len(body)) + name + body + struct.pack(">I", zlib.crc32(name + body))
    rows = bytes(v for y in range(17) for v in
                 [0] + [n for x in range(19) for n in (x * 9, y * 12, bright if x >= 10 else 0, 255)])
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 19, 17, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def exercise(binaries, root):
    env = dict(os.environ, FABER_HOME=str(root / "profile"))
    cli, daemon = binaries / "faber", binaries / "faberd"
    # The production ledger calls the connection-backed transaction API.
    # Release builds can strip the unused standalone callback harness.
    required = {
        cli: ("visual_compare", "project_parse", "project_validate", "project_upgrade", "era_attention", "icon_export_plan"),
        daemon: ("review_apply", "sql_transaction", "review_history", "matrix_cell",
                 "checkpoint_step", "parity_web", "sql_open", "sql_statement", "review_route", "live_frame"),
    }
    for executable, names in required.items():
        symbols = subprocess.check_output(["nm", str(executable)], text=True)
        for name in names:
            if f" T _faber_{name}_v1" not in symbols:
                raise RuntimeError(f"{executable.name} lacks linked Rust operation {name}")

    def run(*args, success=True):
        result = subprocess.run([cli, *args, "--json"], env=env, text=True,
                                capture_output=True, timeout=15)
        if (result.returncode == 0) != success:
            raise RuntimeError((args, result.stdout, result.stderr))
        return json.loads(result.stdout)

    def mcp(op, success=True, **fields):
        msg = dict(jsonrpc="2.0", id=1, method="tools/call",
                   params=dict(name="faber_review_run", arguments=dict(op=op, **fields)))
        init = dict(jsonrpc="2.0", id=0, method="initialize", params=dict(
            protocolVersion="2025-06-18", capabilities={}, clientInfo=dict(name="linked-core", version="1")))
        ready = dict(jsonrpc="2.0", method="notifications/initialized")
        frames = "".join(json.dumps(item) + "\n" for item in (init, ready, msg))
        reply = subprocess.run([cli, "mcp"], input=frames, env=env,
                               text=True, capture_output=True, timeout=15, check=True)
        hello, frame = map(json.loads, reply.stdout.splitlines())
        assert hello["id"] == 0 and "protocolVersion" in hello["result"]
        assert frame["id"] == 1
        result = frame["result"]
        assert result["isError"] == (not success)
        receipt = json.loads(result["content"][0]["text"])
        assert receipt == result["structuredContent"] and receipt["ok"] == success
        return receipt

    @contextlib.contextmanager
    def session():
        proc = subprocess.Popen([daemon], env=env)
        try:
            for _ in range(100):
                if proc.poll() is not None:
                    raise RuntimeError("daemon failed")
                if list((root / "profile").rglob("*.sock")):
                    probe = subprocess.run([cli, "review", "list", "--json"], env=env,
                                           capture_output=True, timeout=5)
                    if probe.returncode == 0:
                        break
                time.sleep(0.05)
            else:
                raise RuntimeError("daemon did not start")
            yield
        finally:
            proc.terminate()
            proc.wait(timeout=10)

    a, b, heat = (root / name for name in ("a.png", "b.png", "heat.png"))
    a.write_bytes(fixture(0))
    b.write_bytes(fixture(255))
    diff = run("diff", a, b, "--heatmap", heat, success=False)
    assert diff["pixelDiffRatio"] == round(9 / 19, 6) and 0 < diff["ssim"] < 1
    assert heat.stat().st_size > 0
    masked = run("diff", a, b, "--ignore", "10,0,9,17")
    assert masked["passed"] and masked["ssim"] == 1
    cards = run("hig", "eras")
    assert {row["platformKey"] for row in cards} == {"macos", "ios", "android", "linux", "windows", "harmony", "web"}
    assert all(row["needsAttention"] for row in cards if row["toolsChip"].endswith("missing"))
    with session():
        opened = run("review", "open", a)
        output = opened["outputId"]

        def request(op, key, success=True, **fields):
            data = dict(fields, operationId=key, outputId=output)
            return run("review", op, "--request", json.dumps(data), success=success)

        mark = request("mark", "pin", note="Move", revisionId=opened["revisionId"])
        agent = dict(issueId=mark["issueId"], agent="first")
        claim = request("claim", "one", **agent)
        assert claim["generation"] == 1
    with session():
        replay = request("claim", "one", **agent)
        assert replay["replayed"] and replay["current"]
        mirrored = mcp("claim", operationId="one", outputId=output, **agent)
        assert mirrored["current"] and mirrored["replayed"] and mirrored["generation"] == 1
        request("release", "two", generation=1, **agent)
        assert request("claim", "three", **agent)["generation"] == 2
        digest = hashlib.sha256(b.read_bytes()).hexdigest()
        late = request("deliver", "late", success=False, generation=1, digest=digest, **agent)
        assert late["code"] == "conflict"
        stale = mcp("deliver", success=False, operationId="late-mcp", outputId=output,
                    generation=1, digest=digest, **agent)
        assert stale["code"] == "conflict"
        assert not request("deliver", "four", generation=2, digest=digest, **agent).get("revisionId")
        assert request("observe", "five", success=False, digest=digest)["code"] == "gap"
    print(json.dumps(dict(ok=True, mcpReplay=True, mcpConflict=True, ratio=diff["pixelDiffRatio"], ssim=diff["ssim"],
                          heatmap=hashlib.sha256(heat.read_bytes()).hexdigest())))


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run without Python optimization")
    with tempfile.TemporaryDirectory(dir="/private/tmp") as directory:
        exercise(Path(sys.argv[1]).resolve(), Path(directory))
