"""Real subprocess execution tests for conformance/critique.py."""

from __future__ import annotations

import json
import os
import shlex
import stat
import sys
from pathlib import Path

from conformance.critique import load_rubric_criteria, run_critique


def _write_exec_script(path: Path, body: str) -> Path:
    path.write_text(f"#!{sys.executable}\n{body}\n", encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR)
    return path


def test_real_critique_subprocess_two_step_analyze_then_judge(tmp_path: Path) -> None:
    checklist = load_rubric_criteria("macos")
    assert checklist
    first_rule = checklist[0]["ruleId"]
    transcript = tmp_path / "calls.jsonl"
    script = _write_exec_script(
        tmp_path / "mock_eval.py",
        f"""
import json, sys
packet = json.load(sys.stdin)
with open({str(transcript)!r}, "a", encoding="utf-8") as fh:
    fh.write(json.dumps({{"step": packet["step"], "authorFamily": packet["authorFamily"]}}) + "\\n")
if packet["step"] == "analyze":
    print(json.dumps({{
        "modelFamily": "anthropic",
        "observations": [{{"panelId": "panel-1", "fact": "Header toolbar renders three controls cleanly."}}]
    }}))
else:
    print(json.dumps({{
        "modelFamily": "anthropic",
        "items": [{{
            "ruleId": c["ruleId"],
            "status": "PASS",
            "panelId": "panel-1",
            "bounds": [0, 0, 100, 40],
            "citation": "apple-hig",
            "rationale": "Measured from real subprocess packet."
        }} for c in packet["rubricChecklist"]]
    }}))
""",
    )
    result = run_critique(
        platform="macos",
        panels=[{"panelId": "panel-1", "title": "Workspace", "imagePath": "/tmp/fake.png"}],
        author_family="google",
        evaluator_family="anthropic",
        evaluator_cmd=shlex.join([sys.executable, str(script)]),
        require_critique=True,
    )
    assert result["status"] == "MEASURED", result
    assert result["exitCode"] == 0
    assert result["evaluatorFamily"] == "anthropic"
    assert all(item["status"] == "PASS" for item in result["items"])
    calls = [json.loads(line) for line in transcript.read_text(encoding="utf-8").splitlines()]
    assert [c["step"] for c in calls] == ["analyze", "judge"]
    assert all(c["authorFamily"] == "google" for c in calls)


def test_real_critique_subprocess_rejects_same_family_and_nonzero_exit(tmp_path: Path) -> None:
    same_family_script = _write_exec_script(
        tmp_path / "same_family.py",
        """
import json, sys
_ = json.load(sys.stdin)
print(json.dumps({
    "modelFamily": "google",
    "observations": [{"panelId": "p1", "fact": "Same family echo."}]
}))
""",
    )
    same_res = run_critique(
        platform="macos",
        panels=[{"panelId": "p1", "title": "Main", "imagePath": "/tmp/fake.png"}],
        author_family="google",
        evaluator_family="anthropic",
        evaluator_cmd=shlex.join([sys.executable, str(same_family_script)]),
        require_critique=True,
    )
    assert same_res["status"] == "SAME_FAMILY_REJECTED"
    assert same_res["exitCode"] != 0

    failing_script = _write_exec_script(
        tmp_path / "fail_eval.py",
        """
import sys
sys.stderr.write("evaluator crashed\\n")
sys.exit(7)
""",
    )
    fail_res = run_critique(
        platform="macos",
        panels=[{"panelId": "p1", "title": "Main", "imagePath": "/tmp/fake.png"}],
        author_family="google",
        evaluator_family="anthropic",
        evaluator_cmd=shlex.join([sys.executable, str(failing_script)]),
        require_critique=True,
    )
    assert fail_res["status"] == "UNMEASURED"
    assert fail_res["exitCode"] != 0
    assert "EVALUATOR_FAILED" in fail_res["reason"] or "evaluator crashed" in fail_res["reason"]


def test_stage_mock_blade_distinguishes_decode_failure_from_missing_binary(tmp_path: Path) -> None:
    import subprocess

    blade_path = Path(__file__).resolve().parents[1] / "blades" / "stage_mock" / "blade.py"
    sample = tmp_path / "missing-root.json"
    sample.write_text(
        json.dumps({"schema": "stage.mock.v1", "variants": [{"id": "A", "label": "Missing Root"}]}),
        encoding="utf-8",
    )

    def run_inspect(cli_bin: str) -> dict:
        env = dict(os.environ)
        env["FABER_CLI_BIN"] = cli_bin
        env["HOME"] = str(tmp_path)
        env["PATH"] = "/usr/bin:/bin"
        req = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "inspect", "params": {"sourcePath": str(sample)}}) + "\n"
        proc = subprocess.run(
            [sys.executable, str(blade_path)],
            input=req,
            capture_output=True,
            text=True,
            env=env,
            timeout=10,
        )
        assert proc.returncode == 0, proc.stderr
        return json.loads(proc.stdout.strip().splitlines()[-1])["result"]

    # 1. Native validator rejects missing variant root with {"ok": false, "error": "..."} -> FAIL (blocking), NOT SKIPPED.
    fake_cli = _write_exec_script(
        tmp_path / "fake-faber",
        """
import json, sys
print(json.dumps({"ok": False, "error": "Variant 'A' is missing required root node."}))
sys.exit(1)
""",
    )
    decode_fail = run_inspect(str(fake_cli))
    assert decode_fail["status"] == "FAIL", decode_fail
    assert decode_fail["blocking"] >= 1
    assert any("missing required root" in f["detail"] for f in decode_fail["findings"])

    # 2. Missing native CLI binary -> honest SKIPPED unavailability.
    missing_cli = run_inspect(str(tmp_path / "nonexistent-faber"))
    assert missing_cli["status"] == "SKIPPED", missing_cli
    assert missing_cli["engine"] == "faber-stage-kernel-unavailable"

