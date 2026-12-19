"""Loader and consistency validator for Faber `guidelines/` packs and `crosswalk.yaml`."""

from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Any, Dict, List, Optional
from urllib.parse import quote

from .core_adapter import evaluate
from .rules import ALL_RULES
from .yaml_compat import loads_yaml

PLATFORMS = tuple(evaluate("pack-platforms"))


def _key(value) -> str:
    return quote(str(value), errors="surrogatepass") or "-"


def _reserved(code, title=None):
    text = (title or "").lower()
    return evaluate("reserved", _key(code), title is None, "relaunch" in text, "optical" in text)


def platform_key(name: str) -> str:
    return "harmony" if name == "harmonyos" else name


DEFAULT_GUIDELINES_DIR = Path(__file__).resolve().parent.parent / "guidelines"


def find_guidelines_dir(guidelines_dir: Optional[Path] = None) -> Path:
    if guidelines_dir is not None:
        return guidelines_dir
    return DEFAULT_GUIDELINES_DIR


def load_platform_rules(platform: str, guidelines_dir: Optional[Path] = None) -> List[Dict[str, Any]]:
    gdir = find_guidelines_dir(guidelines_dir)
    rules_path = gdir / platform_key(platform) / "rules.yaml"
    if not rules_path.is_file():
        return []
    data = loads_yaml(rules_path.read_text(encoding="utf-8"))
    rules = data.get("rules", []) if isinstance(data, dict) else []
    return [r for r in rules if isinstance(r, dict)]


def load_platform_patterns(platform: str, guidelines_dir: Optional[Path] = None) -> List[Dict[str, Any]]:
    gdir = find_guidelines_dir(guidelines_dir)
    pat_path = gdir / platform_key(platform) / "patterns.yaml"
    if not pat_path.is_file():
        return []
    data = loads_yaml(pat_path.read_text(encoding="utf-8"))
    patterns = data.get("patterns", []) if isinstance(data, dict) else []
    return [p for p in patterns if isinstance(p, dict)]


def load_platform_citations(platform: str, guidelines_dir: Optional[Path] = None) -> Dict[str, Dict[str, Any]]:
    gdir = find_guidelines_dir(guidelines_dir)
    cit_path = gdir / platform_key(platform) / "citations.json"
    if not cit_path.is_file():
        return {}
    data = json.loads(cit_path.read_text(encoding="utf-8"))
    citations = data.get("citations", {}) if isinstance(data, dict) else {}
    return {str(k): v for k, v in citations.items() if isinstance(v, dict)}


def load_crosswalk(guidelines_dir: Optional[Path] = None) -> Dict[str, Any]:
    gdir = find_guidelines_dir(guidelines_dir)
    cw_path = gdir / "crosswalk.yaml"
    if not cw_path.is_file():
        return {"schema_version": "1.0", "platforms": [], "patterns": []}
    data = loads_yaml(cw_path.read_text(encoding="utf-8"))
    return data if isinstance(data, dict) else {"schema_version": "1.0", "platforms": [], "patterns": []}


def get_rule_metadata_map(platform: str = "web", guidelines_dir: Optional[Path] = None) -> Dict[str, Dict[str, Any]]:
    """Return a map keyed by canonical rule ID and 1-to-1 legacy aliases -> rule dict."""
    out: Dict[str, Dict[str, Any]] = {}
    for rule in load_platform_rules(platform, guidelines_dir):
        rid = str(rule.get("id", "")).strip()
        if not evaluate("mapping", bool(rid), False, rid in out):
            continue
        out[rid] = rule
        engine = rule.get("engine_id")
        if evaluate("mapping", bool(engine), False, engine in out):
            out[engine] = rule
        for alias in rule.get("legacy_aliases") or []:
            a = str(alias).strip()
            if evaluate("mapping", bool(a), True, a in out):
                out[a] = rule
    return out


def validate_rule_registry(guidelines_dir: Optional[Path] = None) -> Dict[str, Any]:
    """Validate zero Rule ID / legacy alias collisions across rules.py, grader.py, tier2.py, and guidelines/."""
    gdir = find_guidelines_dir(guidelines_dir)
    conformance_dir = Path(__file__).resolve().parent
    errors: List[str] = []
    collisions: List[Dict[str, str]] = []

    # 1. Check rules.py invariants (BUG-08: GEO-002 relaunch-only, GEO-003 optical-square-only)
    if _reserved("GEO-002", ALL_RULES["GEO-002"].title):
        errors.append("GEO-002 in rules.py must remain Window Relaunch & Resize Invariant.")
    if _reserved("GEO-003", ALL_RULES["GEO-003"].title):
        errors.append("GEO-003 in rules.py must remain Aspect-Ratio Optical Square Check.")

    # Check canonical vs legacy_alias 1-to-1 mapping in ALL_RULES
    alias_owner: Dict[str, str] = {}
    for rid, spec in ALL_RULES.items():
        if spec.legacy_alias:
            prev = alias_owner.get(spec.legacy_alias)
            if evaluate("legacy-collision", bool(prev), prev == rid, spec.legacy_alias == rid):
                collisions.append({"id": spec.legacy_alias, "first": prev, "second": rid})
                errors.append(f"Legacy alias collision in rules.py for {spec.legacy_alias!r}: {prev} vs {rid}")
            alias_owner[spec.legacy_alias] = rid

    # 2. Check grader.py does not emit colliding GEO-002 or GEO-003 codes
    grader_src = (conformance_dir / "grader.py").read_text(encoding="utf-8")
    for m in re.finditer(r'code\s*=\s*"([^"]+)"', grader_src):
        emitted_code = m.group(1)
        if _reserved(emitted_code):
            collisions.append({"id": emitted_code, "first": "conformance/rules.py", "second": "conformance/grader.py"})
            errors.append(f"BUG-08 collision: grader.py emits reserved code {emitted_code!r}")

    # A release is only complete if each pattern resolves within each platform.
    crosswalk = load_crosswalk(gdir)
    rows = crosswalk.get("patterns") or []
    canonical = {row.get("id") for row in rows}
    if not evaluate("patterns", len(rows), len(canonical), all(canonical)):
        errors.append("Expected nine unique crosswalk patterns")
    if not evaluate("pack-coverage", *map(_key, crosswalk.get("platforms") or [])):
        errors.append("Crosswalk must list all seven platform keys")
    for row in rows:
        if not evaluate("pack-coverage", *map(_key, row.get("platforms") or {})):
            errors.append(f"Incomplete crosswalk row {row.get('id')!r}")
    artifacts = evaluate("pack-assets")
    fields = evaluate("pack-fields")
    cell_fields = evaluate("pack-cell")
    for platform in PLATFORMS:
        for name in artifacts:
            artifact = gdir / platform / name
            if evaluate("asset", artifact.is_file(), artifact.is_file() and artifact.stat().st_size > 0, True):
                errors.append(f"Missing or empty {platform}/{name}")

    # 3. Check all guidelines/*/rules.yaml packs
    seen_yaml_ids: Dict[str, str] = {}
    seen_yaml_aliases: Dict[str, str] = {}
    if gdir.is_dir():
        for rules_file in sorted(gdir.glob("*/rules.yaml")):
            platform = rules_file.parent.name
            rules = load_platform_rules(platform, gdir)
            citations = load_platform_citations(platform, gdir)
            for name in ("rules.yaml", "patterns.yaml"):
                path = rules_file.parent / name
                if path.is_file() and path.stat().st_size:
                    declared = loads_yaml(path.read_text(encoding="utf-8")).get("platform")
                    if evaluate("asset", True, True, declared == platform) == 2:
                        errors.append(f"Platform mismatch in {path}")
            patterns = load_platform_patterns(platform, gdir)
            ids = {r.get("id") for r in rules}
            if not evaluate("patterns", len(patterns), len(canonical), {p.get("id") for p in patterns} == canonical):
                errors.append(f"Pattern set mismatch for {platform}")
            for pattern in patterns:
                refs = pattern.get("rule_ids")
                if evaluate("reference", bool(refs), set(refs or []) <= ids):
                    errors.append(f"Broken rule reference in {platform}/{pattern.get('id')}")
            for row in rows:
                cell = (row.get("platforms") or {}).get(platform, {})
                complete = all(cell.get(k) for k in cell_fields)
                reference = evaluate("reference", complete, set(cell.get("key_rules") or []) <= ids)
                if reference == 1:
                    errors.append(f"Incomplete crosswalk cell {platform}/{row.get('id')}")
                elif reference == 2:
                    errors.append(f"Broken crosswalk reference in {platform}/{row.get('id')}")
            bindings = set()
            for rule in rules:
                rid = str(rule.get("id") or "").strip()
                engine = rule.get("engine_id")
                cit = rule.get("official_citation")
                identity = evaluate("identity", bool(rid), bool(engine), engine in ALL_RULES,
                                    rid in seen_yaml_aliases, rid in seen_yaml_ids, cit in citations)
                if identity & 16:
                    errors.append(f"Rule missing 'id' in {rules_file}")
                    continue
                problems = evaluate("rule-meta", all(rule.get(field) for field in fields),
                                    rule.get("confidence") == "measured", bool(rule.get("threshold")),
                                    bool(rule.get("golden_snippet")), rule.get("tier") == "rubric",
                                    rule.get("confidence") == "advisory")
                if problems & 1:
                    errors.append(f"Incomplete rule {rid!r}")
                if problems & 2:
                    errors.append(f"Measured rule {rid!r} lacks a threshold or golden snippet")
                if problems & 4:
                    errors.append(f"Rubric rule {rid!r} cannot block")
                if identity & 1:
                    errors.append(f"Unknown engine binding for {rid!r}")
                if identity & 2:
                    collisions.append({"id": rid, "first": seen_yaml_aliases[rid], "second": rid})
                    errors.append(f"Canonical rule {rid!r} collides with a legacy alias")
                for key in [rid, rule.get("engine_id")] + (rule.get("legacy_aliases") or []):
                    action = evaluate("binding", bool(key), key in bindings)
                    if action == 2:
                        errors.append(f"Ambiguous binding {key!r} in {platform}")
                    if action:
                        bindings.add(key)
                if identity & 4:
                    collisions.append({"id": rid, "first": seen_yaml_ids[rid], "second": f"{rules_file}"})
                    errors.append(f"Duplicate rule id {rid!r} across guidelines packs")
                seen_yaml_ids[rid] = str(rules_file)

                if identity & 8:
                    errors.append(f"Rule {rid!r} references missing citation {cit!r} in {platform}/citations.json")

                for alias in rule.get("legacy_aliases") or []:
                    a = str(alias).strip()
                    if not a:
                        continue
                    issues = evaluate("alias", bool(a), a in seen_yaml_aliases,
                                      a in seen_yaml_ids and seen_yaml_ids[a] != rid, _reserved(a))
                    if issues & 1:
                        collisions.append({"id": a, "first": seen_yaml_aliases[a], "second": rid})
                        errors.append(f"Duplicate 1-to-1 legacy_alias {a!r}: {seen_yaml_aliases[a]} vs {rid}")
                    if issues & 2:
                        collisions.append({"id": a, "first": a, "second": rid})
                        errors.append(f"Legacy alias {a!r} collides with canonical rule id")
                    if issues & 4:
                        collisions.append({"id": a, "first": "rules.py", "second": rid})
                        errors.append(f"Guidelines rule {rid!r} cannot alias reserved {a!r}")
                    seen_yaml_aliases[a] = rid

    return {
        "ok": len(errors) == 0,
        "errors": errors,
        "collisions": collisions,
        "rulesCount": len(ALL_RULES),
        "guidelinesRuleIds": sorted(seen_yaml_ids.keys()),
    }
