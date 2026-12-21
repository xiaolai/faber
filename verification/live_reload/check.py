"""Replay live Icon Studio reload & live Workbench switch against production Rust and kill 100% of live mutants."""
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
VERIF = HERE.parent
for p in (str(HERE), str(VERIF)):
    if p not in sys.path:
        sys.path.insert(0, p)

import crate_replay
import oracle

ICON_MUTATIONS = {
    "modeGuard": ("if !active_mode_matches {", "if active_mode_matches {"),
    "corruptGuard": ("if !has_valid_read {", "if has_valid_read {"),
    "unchangedOrEcho": (
        "if !digest_changed_from_disk || is_self_echo {",
        "if !digest_changed_from_disk && is_self_echo {",
    ),
    "selfEchoDisabled": (
        "if !digest_changed_from_disk || is_self_echo {",
        "if !digest_changed_from_disk {",
    ),
    "dirtyConflict": (
        "if autosave_is_dirty_doc {",
        "if has_pending_autosave && autosave_is_dirty_doc {",
    ),
    "dirtyConflictBypass": (
        "if autosave_is_dirty_doc {",
        "if false {",
    ),
    "reloadCancelsPending": (
        "cancel_autosave: has_pending_autosave,",
        "cancel_autosave: false,",
    ),
    "reloadPreviewOnly": (
        "render_preview_only: true,",
        "render_preview_only: false,",
    ),
    "corruptErrorKind": (
        "error_kind: 1,",
        "error_kind: 2,",
    ),
    "conflictErrorKind": (
        "error_kind: 2,",
        "error_kind: 1,",
    ),
    "corruptCancelsAutosave": (
        "cancel_autosave: true,\n            render_preview_only: false,\n            clear_error: false,\n            error_kind: 1,",
        "cancel_autosave: false,\n            render_preview_only: false,\n            clear_error: false,\n            error_kind: 1,",
    ),
    "autosaveWriteFail": (
        "if !write_ok {",
        "if write_ok {",
    ),
    "autosaveConflictGuard": (
        "clear_local_dirty: doc_gen_matches_snapshot && !has_external_conflict,",
        "clear_local_dirty: doc_gen_matches_snapshot,",
    ),
    "autosaveClearDirty": (
        "clear_local_dirty: doc_gen_matches_snapshot && !has_external_conflict,",
        "clear_local_dirty: !has_external_conflict,",
    ),
}

WORKBENCH_MUTATIONS = {
    "staleSeqStrict": ("if incoming_seq <= last_applied_seq {", "if incoming_seq < last_applied_seq {"),
    "staleSeqDisabled": ("if incoming_seq <= last_applied_seq {", "if false {"),
    "selfOriginIgnored": ("} else if is_self_origin {", "} else if false {"),
    "invalidManifest": ("} else if !has_valid_manifest {", "} else if has_valid_manifest {"),
    "busyReview": ("} else if !can_replace_review {", "} else if can_replace_review {"),
}


def parse_icon_line(line: str):
    obj = json.loads(line)
    if obj["kind"] == 0:
        return [
            0,
            obj["action"],
            int(obj["cancel_autosave"]),
            int(obj["render_preview_only"]),
            int(obj["clear_error"]),
            obj["error_kind"],
        ]
    return [
        1,
        int(obj["update_last_disk_digest"]),
        int(obj["clear_local_dirty"]),
        int(obj["record_self_digest"]),
    ]


def parse_workbench_line(line: str):
    obj = json.loads(line)
    return [2, obj["action"]]


def main():
    oracle_receipt = oracle.verify_frozen()
    rows = oracle.cases()
    expected = json.loads((HERE / "vectors.json").read_bytes())

    icon_rows = [r for r in rows if r[0] in (0, 1)]
    icon_expected = [e for e in expected if e[0] in (0, 1)]
    icon_stdin = "".join(" ".join(map(str, r)) + "\n" for r in icon_rows)
    icon_receipt = crate_replay.replay_and_mutate(
        domain="live_reload_icon",
        bin_name="faber-icon",
        cli_args=["--live-reload-json"],
        source_rel="core/icon/src/live_reload.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=icon_stdin,
        expected=icon_expected,
        parse_line=parse_icon_line,
        mutations=ICON_MUTATIONS,
    )

    wb_rows = [r for r in rows if r[0] == 2]
    wb_expected = [e for e in expected if e[0] == 2]
    wb_stdin = "".join(" ".join(map(str, r[1:])) + "\n" for r in wb_rows)
    wb_receipt = crate_replay.replay_and_mutate(
        domain="live_reload_workbench",
        bin_name="faber-workbench",
        cli_args=["--live-switch-json"],
        source_rel="core/workbench/src/live_switch.rs",
        vectors_sha256=oracle_receipt["vectorsSha256"],
        stdin_data=wb_stdin,
        expected=wb_expected,
        parse_line=parse_workbench_line,
        mutations=WORKBENCH_MUTATIONS,
    )

    print(json.dumps({"ok": True, "icon": icon_receipt, "workbench": wb_receipt}, sort_keys=True))


if __name__ == "__main__":
    main()
