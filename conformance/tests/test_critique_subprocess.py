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
