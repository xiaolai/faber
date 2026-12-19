"""Translate capture driver observations into the shared Rust worker protocol."""
import json
from pathlib import Path
from urllib.parse import quote

from conformance.core_adapter import evaluate


def select_fixtures(platform, path, cells):
    if not path.is_file():
        return []
    rows = json.loads(path.read_text(encoding="utf-8")).get("fixtures", [])
    wanted = set(cells or [])
    return [row for row in rows if evaluate("fixture", platform in row.get("platforms", []),
                                            bool(wanted), row.get("id") in wanted)]


def plan(platform, dry, ready, check, fixtures, cells):
    selected = set(fixtures)
    return evaluate("capture-plan", platform, dry, ready, check, bool(fixtures),
                    set(cells or []) <= selected, len(selected) == len(fixtures))


def result(status, expected=(), captures=()):
    return evaluate("capture-result", status, len(expected), len(captures))


def exit_code(value, strict=False):
    return evaluate("capture-exit", value, strict)


def valid_tree(success, text):
    try:
        document = json.loads(text)
    except (ValueError, TypeError):
        document = {}
    if not isinstance(document, dict):
        document = {}
    return evaluate("capture-tree", success, document.get("ok", True) is True,
                    isinstance(document.get("viewport"), dict), isinstance(document.get("elements"), list))


def states():
    return dict.fromkeys(evaluate("capture-states"), False)


def record(states, appearance, key, image: Path, geometry: Path):
    try:
        with image.open("rb") as stream:
            png = stream.read(8) == b"\x89PNG\r\n\x1a\n"
        tree = valid_tree(True, geometry.read_text(encoding="utf-8"))
    except (OSError, UnicodeError):
        png = tree = False
    accepted, values = evaluate("capture-state", quote(appearance) or "-", quote(key) or "-",
                                png, tree, *states.values())
    states.update(zip(states, values))
    return accepted
