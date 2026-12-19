"""Translate capture driver observations into the shared Rust worker protocol."""
import hashlib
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


def target_probe(platform, requested, available, tools, missing_name):
    index = evaluate("probe-target", bool(requested), requested in available, bool(available))
    chosen = {0: None, 1: requested, 2: next(iter(available), None)}[index]
    missing = evaluate("probe-requirements", platform, *tools, chosen is not None)
    return chosen, [missing_name if name == "target" else name for name in missing]


def record_frame(states, frames, appearance, key, image: Path, geometry: Path, *, pulled=True):
    """Do not publish requested states until transfer and evidence validation succeed."""
    digest = None
    try:
        from PIL import Image
        with Image.open(image) as source:
            png = source.format == "PNG"
            pixels = source.convert("RGBA")
            digest = (pixels.size, hashlib.sha256(pixels.tobytes()).hexdigest())
        text = geometry.read_text(encoding="utf-8")
        tree = valid_tree(True, text)
        nodes = tree and any(isinstance(row, dict) and row.get("rect") for row in json.loads(text)["elements"])
    except (OSError, UnicodeError, ImportError, ValueError):
        png = tree = nodes = False
    issue = evaluate("runner-evidence", pulled, png, tree, nodes, digest in frames)
    if issue:
        return issue
    frames.add(digest)
    _, values = evaluate("capture-state", quote(appearance) or "-", quote(key) or "-", png, tree, *states.values())
    states.update(zip(states, values))
    return ""
