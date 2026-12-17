#!/usr/bin/env python3
"""Just-in-time Surface Contract Cards for `faber hig brief`.

The rendered card is at most 40 lines. It carries the pinned SDK version,
the must / must-not rules for the requested surfaces, one golden idiom,
and the exact asset-gate command to run after editing.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence

_ROOT = Path(__file__).resolve().parent.parent
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.yaml_compat import loads_yaml

MAX_LINES = 40
ALIASES = {"harmony": "harmonyos", "apple": "macos", "win": "windows"}

FALLBACK_CARDS: Dict[str, Dict[str, Dict[str, Any]]] = {
    "macos": {
        "dock-icon": {
            "must": [
                "Keep trimmed Dock ink within 72-86% of the canvas.",
                "Ship an Xcode 26 .icon bundle with a full-bleed opaque background.",
            ],
            "must_not": ["Do not bake a squircle, shadow, or bezel rim into the layers."],
            "golden": "icon.json groups[0] is the foreground and the last group is the opaque background.",
        },
        "tray-icon": {
            "must": [
                "Use a monochrome alpha template (RGB variance 0).",
                "Keep trimmed ink within 72-86% and 18pt stroke survival at or above 60%.",
            ],
            "must_not": ["Do not bind the tray image to an undebounced progress value."],
            "golden": "MenuBarIcon.imageset at 18, 36, and 54 pixels plus an 18pt PDF, with isTemplate true.",
        },
        "window-shell": {
            "must": ["Use NavigationSplitView and the system toolbar."],
            "must_not": ["Do not create an NSWindow or draw traffic lights."],
            "golden": "NavigationSplitView { sidebar } detail: { content }",
        },
    },
    "ios": {
        "dock-icon": {
            "must": ["Keep the home-screen glyph within 72-86% optical ink."],
            "must_not": ["Do not pre-clip the iOS squircle into the PNG."],
            "golden": "AppIcon.appiconset full-bleed images, mask applied by the system.",
        }
    },
    "windows": {
        "tray-icon": {
            "must": ["Ship an unplated .ico whose four corners are transparent."],
            "must_not": ["Do not paste a macOS rounded plate into the Windows icon."],
            "golden": "tray-light.ico and tray-dark.ico with altform-unplated art.",
        },
        "window-shell": {
            "must": ["Use WinUI 3 TitleBar and resize with GetDpiForWindow physical pixels."],
            "must_not": ["Do not use Windows.UI.WindowManagement or DataGrid."],
            "golden": "AppWindow.Resize(size) after reading the window DPI.",
        },
    },
    "android": {
        "dock-icon": {
            "must": ["Keep foreground ink inside the 66dp safe circle on the 108dp adaptive canvas."],
            "must_not": ["Do not draw outside the safe circle by more than 2% of the ink."],
            "golden": "mipmap adaptive icon with foreground, background, and monochrome layers.",
        },
        "foldable-nav": {
            "must": ["Read FoldingFeature posture instead of branching on width > 600."],
            "must_not": ["Do not assume a hinge is always vertical."],
            "golden": "consumeWindowInsets(innerPadding) after the scaffold padding.",
        },
    },
    "harmonyos": {
        "dock-icon": {
            "must": ["Provide separate foreground and background layers."],
            "must_not": ["Do not ship a single flattened HarmonyOS icon."],
            "golden": "layered_image.json with foreground and background resources.",
        },
        "window-shell": {
            "must": ["Call UIContext.setKeyboardAvoidMode."],
            "must_not": ["Do not call window.setKeyboardAvoidMode or use const in build()."],
            "golden": "this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.OFFSET)",
        },
    },
    "linux": {
        "dock-icon": {
            "must": ["Ship a scalable SVG under hicolor/scalable/apps."],
            "must_not": ["Do not bake a rounded full-bleed plate into the SVG."],
            "golden": "hicolor/scalable/apps/<app>.svg with a transparent freeform subject.",
        },
        "window-shell": {
            "must": ["Use AdwApplicationWindow and Libadwaita widgets."],
            "must_not": ["Do not restyle a GtkWindow to look like a Mac titlebar."],
            "golden": "AdwApplicationWindow { AdwToolbarView { content } }",
        },
    },
    "web": {
        "dock-icon": {
            "must": ["Keep 16px favicon ink coverage at or above 35%."],
            "must_not": ["Do not use a hairline mark that disappears at 16px."],
            "golden": "favicon.png plus a maskable icon inside the 80% safe circle.",
        },
        "window-shell": {
            "must": ["Use button and a href, with a visible focus style."],
            "must_not": ["Do not use a clickable div or outline none without focus-visible."],
            "golden": "<button type=\"button\"> with min-width and min-height of 24px.",
        },
    },
}


def normalize_platform(platform: str) -> str:
    key = ALIASES.get(platform, platform)
    if key not in FALLBACK_CARDS and key not in {"harmonyos"}:
        known = ", ".join(sorted(FALLBACK_CARDS))
        raise ValueError(f"Unknown platform '{platform}'. Expected one of: {known}.")
    return key


def load_cards(guidelines: Optional[Path] = None) -> Dict[str, Dict[str, Dict[str, Any]]]:
    cards = {platform: dict(surfaces) for platform, surfaces in FALLBACK_CARDS.items()}
    path = guidelines
    if path is None:
        path = Path(__file__).resolve().parent.parent / "guidelines" / "surfaces.yaml"
    if path.is_file():
        loaded = loads_yaml(path.read_text(encoding="utf-8"))
        platforms = loaded.get("platforms") if isinstance(loaded, dict) else None
        if isinstance(platforms, dict):
            for platform, surfaces in platforms.items():
                if isinstance(surfaces, dict):
                    cards.setdefault(str(platform), {}).update(surfaces)
    return cards


def sdk_line(platform: str, stacks: Optional[Path] = None) -> str:
    root = stacks or (Path(__file__).resolve().parent.parent / "stacks")
    key = "harmonyos" if platform == "harmony" else platform
    pins_path = root / key / "pins.lock.json"
    if not pins_path.is_file():
        return "unpinned (no stacks lock)"
    try:
        pins = json.loads(pins_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return "unreadable stacks lock"
    sdk = pins.get("sdkVersion") or "unknown"
    compiler = pins.get("compilerPin") or "unknown"
    line = f"{key} sdkVersion={sdk} compilerPin={compiler}"
    facts = root / key / "sdk-facts.generated.json"
    if facts.is_file():
        line += " facts=present"
    return line


def render_brief(platform: str, surfaces: Sequence[str], *, guidelines: Optional[Path] = None, stacks: Optional[Path] = None) -> Dict[str, Any]:
    key = normalize_platform(platform)
    if not surfaces:
        raise ValueError("At least one --surface is required.")
    cards = load_cards(guidelines).get(key, {})
    unknown = [name for name in surfaces if name not in cards]
    if unknown:
        known = ", ".join(sorted(cards)) or "(none)"
        raise ValueError(f"Unknown surface(s) {', '.join(unknown)} for {key}. Known: {known}.")

    def build(must_limit: int, ban_limit: int, include_golden: bool, keep: Sequence[str]) -> List[str]:
        lines = [f"Faber HIG {key} · {', '.join(keep)}", f"SDK: {sdk_line(key, stacks)}"]
        for name in keep:
            card = cards[name]
            lines.append(f"[{name}]")
            for item in list(card.get("must") or [])[:must_limit]:
                lines.append(f"Must: {item}")
            for item in list(card.get("must_not") or [])[:ban_limit]:
                lines.append(f"Must-not: {item}")
            if include_golden and card.get("golden"):
                lines.append(f"Golden: {card['golden']}")
        verify = f"Verify: faber audit --assets --platform {key} --json"
        lines.append(verify)
        return lines

    kept = list(surfaces)
    lines = build(3, 2, True, kept)
    while len(lines) > MAX_LINES and len(kept) > 1:
        kept = kept[:-1]
        lines = build(2, 1, True, kept)
        lines.insert(-1, f"More: {', '.join(surfaces[len(kept):])}")
    if len(lines) > MAX_LINES:
        lines = build(2, 1, False, kept[:1])
    if len(lines) > MAX_LINES:
        lines = lines[: MAX_LINES - 1] + [f"Verify: faber audit --assets --platform {key} --json"]
    text = "\n".join(lines[:MAX_LINES])
    return {
        "schemaVersion": "1.0",
        "ok": True,
        "platform": key,
        "surfaces": list(surfaces),
        "lineCount": len(text.splitlines()),
        "text": text,
        "sdk": sdk_line(key, stacks),
        "verify": f"faber audit --assets --platform {key} --json",
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Render a Faber HIG surface contract card")
    parser.add_argument("--platform", required=True)
    parser.add_argument("--surface", required=True, help="Comma-separated surface ids")
    parser.add_argument("--guidelines", type=Path)
    parser.add_argument("--stacks", type=Path)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    surfaces = [part.strip() for part in args.surface.split(",") if part.strip()]
    try:
        card = render_brief(args.platform, surfaces, guidelines=args.guidelines, stacks=args.stacks)
    except ValueError as error:
        payload = {"schemaVersion": "1.0", "ok": False, "error": str(error), "exitCode": 2}
        if args.json:
            print(json.dumps(payload, indent=2, sort_keys=True))
        else:
            print(str(error), file=sys.stderr)
        return 2
    if card["lineCount"] > MAX_LINES:
        print("brief exceeded 40 lines", file=sys.stderr)
        return 1
    if args.json:
        print(json.dumps(card, indent=2, sort_keys=True))
    else:
        print(card["text"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
