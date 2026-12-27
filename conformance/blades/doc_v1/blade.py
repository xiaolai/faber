#!/usr/bin/env python3
"""Document Blade (`faber.doc-v1`): Markdown, Mermaid, .doc.json, and safe PDF metadata review."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, List

_ROOT = Path(__file__).resolve().parents[3]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.blades.protocol import (
    BladeError,
    build_receipt,
    build_review_view,
    check_scar_regex,
    is_binary_spoof,
    is_safe_input_file,
    is_valid_json_object_file,
    read_header,
    run_stdio_blade,
    sha256_bytes,
    stage_b_scar_check,
)

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))
PDF_MAGIC = b"%PDF-"
_HEADING_RE = re.compile(r"^(#{1,6})\s+(.+?)\s*$")
_LINK_RE = re.compile(r"\[[^\]]+\]\(([^)#]+)(?:#[^)]+)?\)")
_TASK_RE = re.compile(r"^(\s*[-*]\s+)\[([ xX])\](\s+.*)$")
_MERMAID_OPEN_RE = re.compile(r"^\s*(?:subgraph|loop|alt|opt|par|critical|rect)\b")
_MERMAID_END_RE = re.compile(r"^\s*end\s*$")


def _slug(text: str) -> str:
    s = re.sub(r"[^a-zA-Z0-9]+", "-", text.strip().lower()).strip("-")
    return s[:36] or "node"


def _parse_markdown_nodes(text: str) -> List[Dict[str, Any]]:
    lines = text.splitlines()
    nodes: List[Dict[str, Any]] = []
    sec_idx = 0
    in_fence = False
    fence_lang = ""
    fence_start = 0
    fence_buf: List[str] = []
    for idx, line in enumerate(lines, 1):
        stripped = line.strip()
        if stripped.startswith("```"):
            if not in_fence:
                in_fence = True
                fence_lang = stripped[3:].strip()
                fence_start = idx
                fence_buf = []
            else:
                body = "\n".join(fence_buf)
                h = sha256_bytes(body.encode("utf-8"))[:6]
                nid = f"code-{fence_start}"
                nodes.append({
                    "kind": "mermaid" if fence_lang == "mermaid" else "code-block",
                    "nodeId": nid,
                    "hash": h,
                    "lang": fence_lang,
                    "lineStart": fence_start,
                    "lineEnd": idx,
                    "text": body,
                    "anchor": f"doc.v1:{nid}#{h}",
                })
                in_fence = False
            continue
        if in_fence:
            fence_buf.append(line)
            continue
        hm = _HEADING_RE.match(line)
        if hm:
            sec_idx += 1
            level = len(hm.group(1))
            title = hm.group(2)
            h = sha256_bytes(line.encode("utf-8"))[:6]
            nid = f"sec-{sec_idx}-{_slug(title)}"
            nodes.append({
                "kind": "heading",
                "level": level,
                "nodeId": nid,
                "hash": h,
                "lineStart": idx,
                "lineEnd": idx,
                "text": title,
                "raw": line,
                "anchor": f"doc.v1:{nid}#{h}",
            })
            continue
        if not stripped:
            continue
        h = sha256_bytes(line.encode("utf-8"))[:6]
        nid = f"p-{idx}"
        tm = _TASK_RE.match(line)
        nodes.append({
            "kind": "task" if tm else "paragraph",
            "checked": (tm.group(2).lower() == "x") if tm else None,
            "nodeId": nid,
            "hash": h,
            "lineStart": idx,
            "lineEnd": idx,
            "text": line,
            "anchor": f"doc.v1:{nid}#{h}",
        })
    return nodes


def _inspect_pdf(p: Path) -> tuple[List[Dict[str, Any]], int, str]:
    raw = p.read_bytes()
    if not raw.startswith(PDF_MAGIC) or b"%PNG" in raw[:64]:
        raise BladeError("invalidMedia", "Invalid or polyglot PDF header rejected fail-closed.")
    findings: List[Dict[str, Any]] = []
    # Neutralize embedded JS / Launch actions cleanly without executing anything.
    if re.search(rb"/JavaScript\b|/JS\b|/Launch\b|/OpenAction\b", raw):
        findings.append({
            "id": "DOC-PDF-ACTIVE-ACTION",
            "anchor": "doc.v1:pdf-root#header",
            "severity": "blocking",
            "detail": "PDF contains active script/launch action (/JS, /JavaScript, /Launch, or /OpenAction).",
        })
    pages = len(re.findall(rb"/Type\s*/Page\b(?!s)", raw))
    ver_line = raw.splitlines()[0].decode("ascii", errors="replace") if raw else "%PDF-?"
    return findings, pages, ver_line


def handle_match(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("path") or ""))
    if p is None or not p.is_file():
        return {"matches": False, "confidence": 0, "mediaType": ""}
    head = read_header(p, 512)
    ext = p.suffix.lower()
    if head.startswith(PDF_MAGIC):
        if b"PK\x03\x04" in head or b"\x89PNG" in head:
            return {"matches": False, "confidence": 0, "mediaType": ""}
        return {"matches": True, "confidence": 96, "mediaType": "application/pdf"}
    if is_binary_spoof(head):
        return {"matches": False, "confidence": 0, "mediaType": ""}
    try:
        head.decode("utf-8")
    except UnicodeDecodeError:
        return {"matches": False, "confidence": 0, "mediaType": ""}
    if ext in (".md", ".markdown"):
        return {"matches": True, "confidence": 95, "mediaType": "text/markdown"}
    if ext == ".mmd":
        return {"matches": True, "confidence": 95, "mediaType": "text/vnd.mermaid"}
    if p.name.endswith(".doc.json"):
        if not is_valid_json_object_file(p):
            return {"matches": False, "confidence": 0, "mediaType": ""}
        return {"matches": True, "confidence": 98, "mediaType": "application/vnd.faber.doc+json"}
    return {"matches": False, "confidence": 0, "mediaType": ""}


def handle_inspect(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file():
        return build_receipt(source="faber.doc-v1", status="SKIPPED", findings=[], summary="Document missing.")
    head = read_header(p, 64)
    if head.startswith(PDF_MAGIC):
        findings, pages, ver = _inspect_pdf(p)
        status = "FAIL" if any(f["severity"] == "blocking" for f in findings) else "PASS"
        return build_receipt(source="faber.doc-v1", status=status, findings=findings, summary=f"{ver}, ~{pages} pages")

    text = p.read_text(encoding="utf-8", errors="replace")
    findings: List[Dict[str, Any]] = []
    if p.name.endswith(".doc.json"):
        try:
            doc = json.loads(text)
            if not isinstance(doc, dict) or not isinstance(doc.get("nodes"), list):
                findings.append({"id": "DOC-SCHEMA", "anchor": "doc.v1:root#0", "severity": "blocking", "detail": "doc.json requires a 'nodes' array."})
        except ValueError as exc:
            findings.append({"id": "DOC-JSON", "anchor": "doc.v1:root#0", "severity": "blocking", "detail": str(exc)})
        status = "FAIL" if findings else "PASS"
        return build_receipt(source="faber.doc-v1", status=status, findings=findings, summary="doc.json validation")

    if p.suffix.lower() == ".mmd":
        opens = sum(1 for ln in text.splitlines() if _MERMAID_OPEN_RE.match(ln))
        ends = sum(1 for ln in text.splitlines() if _MERMAID_END_RE.match(ln))
        if opens != ends:
            findings.append({
                "id": "DOC-MERMAID-BALANCE",
                "anchor": f"doc.v1:mmd#0",
                "severity": "blocking",
                "detail": f"Unbalanced Mermaid block keywords ({opens} open vs {ends} end).",
            })
        status = "FAIL" if findings else "PASS"
        return build_receipt(source="faber.doc-v1", status=status, findings=findings, summary="Mermaid syntax check")

    nodes = _parse_markdown_nodes(text)
    last_level = 0
    seen_ids: set[str] = set()
    for node in nodes:
        nid = node["nodeId"]
        if nid in seen_ids:
            findings.append({"id": "DOC-DUP-ID", "anchor": node["anchor"], "severity": "advisory", "detail": f"Duplicate node id {nid}."})
        seen_ids.add(nid)
        if node["kind"] == "heading":
            lvl = node["level"]
            if last_level > 0 and lvl > last_level + 1:
                findings.append({
                    "id": "DOC-HEADING-SKIP",
                    "anchor": node["anchor"],
                    "severity": "advisory",
                    "detail": f"Heading jumped from H{last_level} to H{lvl}.",
                })
            last_level = lvl
        elif node["kind"] == "mermaid":
            opens = sum(1 for ln in node["text"].splitlines() if _MERMAID_OPEN_RE.match(ln))
            ends = sum(1 for ln in node["text"].splitlines() if _MERMAID_END_RE.match(ln))
            if opens != ends:
                findings.append({
                    "id": "DOC-MERMAID-BALANCE",
                    "anchor": node["anchor"],
                    "severity": "blocking",
                    "detail": f"Mermaid fence unbalanced ({opens} open vs {ends} end).",
                })
        elif node["kind"] in ("paragraph", "task"):
            doc_root = p.parent.resolve()
            for target in _LINK_RE.findall(node["text"]):
                if target.startswith(("http://", "https://", "mailto:", "file://")):
                    continue
                clean_target = target.strip()
                if not clean_target:
                    continue
                if (
                    clean_target.startswith(("/", "\\"))
                    or "\x00" in clean_target
                    or ".." in clean_target.replace("\\", "/").split("/")
                    or Path(clean_target).is_absolute()
                ):
                    findings.append({
                        "id": "DOC-LINK-TRAVERSAL",
                        "anchor": node["anchor"],
                        "severity": "blocking",
                        "detail": f"Link escapes document root: {target}",
                    })
                    continue
                resolved = p.parent / clean_target
                try:
                    resolved_real = resolved.resolve()
                except (OSError, RuntimeError):
                    findings.append({
                        "id": "DOC-LINK-TRAVERSAL",
                        "anchor": node["anchor"],
                        "severity": "blocking",
                        "detail": f"Link path cannot be resolved safely: {target}",
                    })
                    continue
                if not resolved_real.is_relative_to(doc_root):
                    findings.append({
                        "id": "DOC-LINK-TRAVERSAL",
                        "anchor": node["anchor"],
                        "severity": "blocking",
                        "detail": f"Link escapes document root: {target}",
                    })
                    continue
                if not resolved_real.exists():
                    findings.append({
                        "id": "DOC-BROKEN-LINK",
                        "anchor": node["anchor"],
                        "severity": "advisory",
                        "detail": f"Broken local link: {target}",
                    })
    status = "FAIL" if any(f["severity"] == "blocking" for f in findings) else "PASS"
    return build_receipt(source="faber.doc-v1", status=status, findings=findings, summary=f"{len(nodes)} AST nodes")


def handle_render(params: Dict[str, Any]) -> Dict[str, Any]:
    packet = params.get("packet") or {}
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    items: List[Dict[str, Any]] = []
    subtitle = "Structured document AST"
    metrics: List[Dict[str, Any]] = []
    if p and p.is_file():
        head = read_header(p, 64)
        if head.startswith(PDF_MAGIC):
            findings, pages, ver = _inspect_pdf(p)
            subtitle = f"{ver} · ~{pages} pages (sandboxed metadata)"
            metrics = [
                {"id": "pages", "label": "Pages", "value": str(pages), "status": "info"},
                {"id": "safety", "label": "Active Actions", "value": str(len(findings)), "status": "fail" if findings else "pass"},
            ]
            items = [{"kind": "pdf-page", "nodeId": f"page-{i+1}", "anchor": f"doc.v1:page-{i+1}#pdf", "text": f"Page {i+1}"} for i in range(min(pages or 1, 20))]
        else:
            text = p.read_text(encoding="utf-8", errors="replace")
            nodes = _parse_markdown_nodes(text) if p.suffix.lower() in (".md", ".markdown") else [
                {"kind": "paragraph", "nodeId": "root", "hash": sha256_bytes(text.encode())[:6], "text": text[:2000], "anchor": f"doc.v1:root#{sha256_bytes(text.encode())[:6]}"}
            ]
            headings = sum(1 for n in nodes if n["kind"] == "heading")
            mermaids = sum(1 for n in nodes if n["kind"] == "mermaid")
            metrics = [
                {"id": "nodes", "label": "Nodes", "value": str(len(nodes)), "status": "info"},
                {"id": "headings", "label": "Headings", "value": str(headings), "status": "info"},
                {"id": "diagrams", "label": "Mermaid", "value": str(mermaids), "status": "info"},
            ]
            items = nodes[:120]
            subtitle = f"{len(nodes)} nodes · {len(text.splitlines())} lines"
    return build_review_view(
        blade_id=MANIFEST["id"],
        packet_id=str(packet.get("packetId") or "pkt_local"),
        revision_id=str(packet.get("revisionId") or "rev_1"),
        surface="document",
        compare_mode=str(params.get("viewMode") or "structural"),
        title=p.name if p else "Document",
        subtitle=subtitle,
        metrics=metrics,
        items=items,
        overlays=list(params.get("overlays") or []),
        controls=["pin-node", "ast-diff", "patch-phrase", "toggle-task", "promote-scar"],
    )


def handle_edit(params: Dict[str, Any]) -> Dict[str, Any]:
    """Optional reversible node-level dry-run patch (`replaceNodeText` or `toggleTask`)."""
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file():
        raise BladeError("notFound", "Document source file missing.", exit_code=1)
    base_bytes = p.read_bytes()
    actual_digest = sha256_bytes(base_bytes)
    expected = str(params.get("baseDigest") or "")
    if expected and expected != actual_digest:
        raise BladeError("conflict", f"Stale baseDigest ({expected[:12]} != {actual_digest[:12]}).", exit_code=4)
    text = base_bytes.decode("utf-8", errors="replace")
    lines = text.splitlines(keepends=True)
    nodes = _parse_markdown_nodes(text)
    anchor = str(params.get("anchor") or "")
    node_id = str(params.get("nodeId") or "")
    if not node_id and anchor.startswith("doc.v1:"):
        node_id = anchor[len("doc.v1:"):].split("#", 1)[0]
    target = next((n for n in nodes if n["nodeId"] == node_id), None)
    if target is None:
        raise BladeError("notFound", f"Document node '{node_id}' not found.", exit_code=1)
    line_idx = int(target["lineStart"]) - 1
    old_line = lines[line_idx]
    ending = "\n" if old_line.endswith("\n") else ""
    op = str(params.get("op") or "replaceNodeText")
    if op == "replaceNodeText":
        new_text = str(params.get("text") if params.get("text") is not None else "")
        new_line = new_text.rstrip("\r\n") + ending
    elif op == "toggleTask":
        tm = _TASK_RE.match(old_line.rstrip("\r\n"))
        if not tm:
            raise BladeError("invalidRequest", f"Node '{node_id}' is not a markdown task item.", exit_code=2)
        mark = " " if tm.group(2).lower() == "x" else "x"
        new_line = f"{tm.group(1)}[{mark}]{tm.group(3)}{ending}"
    else:
        raise BladeError("invalidRequest", f"Unsupported doc patch op '{op}'.", exit_code=2)
    updated_lines = list(lines)
    updated_lines[line_idx] = new_line
    after_text = "".join(updated_lines)
    candidate_digest = sha256_bytes(after_text.encode("utf-8"))
    return {
        "ok": True,
        "valid": True,
        "dryRun": bool(params.get("dryRun", True)),
        "mutatedSource": False,
        "baseDigest": actual_digest,
        "candidateDigest": candidate_digest,
        "forwardPatch": {"op": op, "nodeId": node_id, "line": line_idx + 1, "afterText": new_line.rstrip("\r\n"), "fullText": after_text},
        "inversePatch": {"op": "replaceNodeText", "nodeId": node_id, "line": line_idx + 1, "beforeText": old_line.rstrip("\r\n"), "fullText": text},
        "previewSummary": f"{op} on {node_id} (line {line_idx + 1})",
    }


def handle_scar(params: Dict[str, Any]) -> Dict[str, Any]:
    return stage_b_scar_check(
        params.get("issue") or {},
        params.get("fixtureBundle") or {},
        lambda path, rule: check_scar_regex(str(rule.get("detect") or ""), path) if rule.get("detect") else False,
    )


if __name__ == "__main__":
    raise SystemExit(
        run_stdio_blade(
            MANIFEST,
            {
                "match": handle_match,
                "inspect": handle_inspect,
                "render": handle_render,
                "edit": handle_edit,
                "scar": handle_scar,
            },
        )
    )
