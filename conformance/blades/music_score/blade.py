#!/usr/bin/env python3
"""Music Score Blade (`ludus.music-score`): MusicXML, .mxl (bomb-guarded), MIDI, and Ludus score-v1."""

from __future__ import annotations

import copy
import json
import struct
import sys
import xml.etree.ElementTree as ET
import zipfile
from fractions import Fraction
from pathlib import Path
from typing import Any, Dict, List, Tuple

_ROOT = Path(__file__).resolve().parents[3]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.blades.protocol import (
    BladeError,
    build_receipt,
    build_review_view,
    check_zip_ratio,
    is_safe_input_file,
    is_valid_json_object_file,
    read_header,
    run_stdio_blade,
    sha256_bytes,
    stage_b_scar_check,
)

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))
MIDI_MAGIC = b"MThd"
_STEP_SEMITONE = {"C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11}
_SEMITONE_TO_STEP = {0: ("C", 0), 1: ("C", 1), 2: ("D", 0), 3: ("D", 1), 4: ("E", 0), 5: ("F", 0),
                     6: ("F", 1), 7: ("G", 0), 8: ("G", 1), 9: ("A", 0), 10: ("A", 1), 11: ("B", 0)}


def _parse_midi(path: Path) -> Dict[str, Any]:
    raw = path.read_bytes()
    if len(raw) < 14 or not raw.startswith(MIDI_MAGIC):
        raise BladeError("invalidMedia", "Invalid MIDI header.")
    hdr_len, fmt, tracks, division = struct.unpack(">IHHH", raw[4:14])
    if hdr_len < 6:
        raise BladeError("invalidMedia", "Truncated MIDI header chunk.")
    return {"format": fmt, "tracks": tracks, "ppq": division, "bytes": len(raw)}


def _load_musicxml_text(path: Path) -> str:
    if path.suffix.lower() == ".mxl":
        ok, reason = check_zip_ratio(path, max_ratio=100.0, max_total_bytes=64 * 1024 * 1024)
        if not ok:
            raise BladeError("bombRejected", reason, exit_code=1)
        with zipfile.ZipFile(path, "r") as zf:
            xml_names = [n for n in zf.namelist() if n.endswith(".xml") and "META-INF" not in n]
            if not xml_names:
                raise BladeError("invalidMedia", "MXL archive contains no MusicXML partwise document.")
            return zf.read(xml_names[0]).decode("utf-8", errors="replace")
    return path.read_text(encoding="utf-8", errors="replace")


def _parse_musicxml_events(xml_text: str) -> Dict[str, Any]:
    # Ban DTD/ENTITY expansion attacks.
    if "<!ENTITY" in xml_text.upper():
        raise BladeError("unsafeXml", "XML entity declarations are forbidden.", exit_code=1)
    root = ET.fromstring(xml_text)
    parts: List[Dict[str, Any]] = []
    events: List[Dict[str, Any]] = []
    tempo_bpm = 120
    for sound in root.iter("sound"):
        if "tempo" in sound.attrib:
            try:
                tempo_bpm = int(round(float(sound.attrib["tempo"])))
            except ValueError:
                pass
    for part in root.findall(".//part"):
        part_id = part.attrib.get("id", "P1")
        parts.append({"partId": part_id})
        divisions = 1
        for measure in part.findall("measure"):
            m_num = max(1, int(measure.attrib.get("number", "1") or "1"))
            div_el = measure.find("./attributes/divisions")
            if div_el is not None and div_el.text and div_el.text.isdigit():
                divisions = max(1, int(div_el.text))
            cursor = 0
            for note in measure.findall("note"):
                dur_el = note.find("duration")
                dur_ticks = int(dur_el.text) if (dur_el is not None and dur_el.text and dur_el.text.isdigit()) else divisions
                voice_el = note.find("voice")
                voice = voice_el.text.strip() if (voice_el is not None and voice_el.text) else "1"
                beat = Fraction(cursor, divisions) + 1
                pitch_el = note.find("pitch")
                if pitch_el is not None:
                    step = (pitch_el.findtext("step") or "C").strip().upper()
                    alter = int(pitch_el.findtext("alter") or "0")
                    octave = int(pitch_el.findtext("octave") or "4")
                    midi = (octave + 1) * 12 + _STEP_SEMITONE.get(step, 0) + alter
                    events.append({
                        "partId": part_id,
                        "measure": m_num,
                        "beatNum": beat.numerator,
                        "beatDen": beat.denominator,
                        "voice": voice,
                        "midi": midi,
                        "step": f"{step}{octave}",
                        "duration": dur_ticks,
                        "divisions": divisions,
                        "anchor": f"score:part={part_id}:m{m_num}:b{beat.numerator}/{beat.denominator}:v{voice}",
                    })
                if note.find("chord") is None:
                    cursor += dur_ticks
    return {"parts": parts, "events": events, "tempoBpm": tempo_bpm}


def _parse_ludus_score_v1(path: Path) -> Dict[str, Any]:
    doc = json.loads(path.read_text(encoding="utf-8"))
    if doc.get("schemaVersion") != "score-v1":
        raise BladeError("invalidSchema", "Expected Ludus score-v1 bundle.")
    events: List[Dict[str, Any]] = []
    for ev in doc.get("events") or []:
        onset = ev.get("onset") or {}
        measure = int(onset.get("measure") or 1)
        beat = onset.get("beat") or {"num": 1, "den": 1}
        b_num = int(beat.get("num", 1))
        b_den = max(1, int(beat.get("den", 1)))
        part_id = str(ev.get("partId") or "P1")
        pitch = ev.get("pitch") or {}
        midi = int(pitch.get("soundingMidi", 60))
        events.append({
            "eventId": ev.get("eventId"),
            "partId": part_id,
            "measure": measure,
            "beatNum": b_num,
            "beatDen": b_den,
            "voice": "1",
            "midi": midi,
            "jianpu": pitch.get("jianpu", ""),
            "anchor": f"score:part={part_id}:m{measure}:b{b_num}/{b_den}:v1",
        })
    timing = doc.get("timing") or {}
    return {
        "schemaVersion": "score-v1",
        "title": (doc.get("work") or {}).get("title") or path.name,
        "parts": doc.get("parts") or [],
        "events": events,
        "tempoBpm": int(timing.get("bpm") or 120),
    }


def _detect_voice_leading_issues(events: List[Dict[str, Any]], max_midi: int = 96, min_midi: int = 24) -> List[Dict[str, Any]]:
    findings: List[Dict[str, Any]] = []
    # Check playable range.
    for ev in events:
        if ev["midi"] > max_midi or ev["midi"] < min_midi:
            findings.append({
                "id": "SCORE-RANGE",
                "anchor": ev["anchor"],
                "severity": "advisory",
                "detail": f"Note MIDI {ev['midi']} outside safe range [{min_midi}, {max_midi}].",
            })
    # Check consecutive parallel fifths between pairs of distinct parts at matching measures.
    by_measure: Dict[int, List[Dict[str, Any]]] = {}
    for ev in events:
        by_measure.setdefault(ev["measure"], []).append(ev)
    prev_pair_interval: Dict[Tuple[str, str], int] = {}
    prev_pair_midi: Dict[Tuple[str, str], Tuple[int, int]] = {}
    for m in sorted(by_measure.keys()):
        part_first: Dict[str, Dict[str, Any]] = {}
        for ev in by_measure[m]:
            part_first.setdefault(ev["partId"], ev)
        part_ids = sorted(part_first.keys())
        for i in range(len(part_ids)):
            for j in range(i + 1, len(part_ids)):
                p1, p2 = part_ids[i], part_ids[j]
                m1, m2 = part_first[p1]["midi"], part_first[p2]["midi"]
                interval = abs(m1 - m2) % 12
                key = (p1, p2)
                if key in prev_pair_interval and prev_pair_interval[key] == 7 and interval == 7:
                    if prev_pair_midi[key] != (m1, m2):
                        findings.append({
                            "id": "SCORE-PARALLEL-FIFTHS",
                            "anchor": part_first[p1]["anchor"],
                            "severity": "advisory",
                            "detail": f"Consecutive parallel fifth between {p1} and {p2} entering measure {m}.",
                        })
                prev_pair_interval[key] = interval
                prev_pair_midi[key] = (m1, m2)
    return findings


def handle_match(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("path") or ""))
    if p is None or not p.is_file():
        return {"matches": False, "confidence": 0, "mediaType": ""}
    head = read_header(p, 512)
    if head.startswith(MIDI_MAGIC):
        return {"matches": True, "confidence": 99, "mediaType": "audio/midi"}
    if p.name.endswith(".score.json"):
        if not is_valid_json_object_file(p):
            return {"matches": False, "confidence": 0, "mediaType": ""}
        return {"matches": True, "confidence": 99, "mediaType": "application/vnd.ludus.score+json"}
    if p.suffix.lower() == ".mxl" and head.startswith(b"PK\x03\x04"):
        return {"matches": True, "confidence": 96, "mediaType": "application/vnd.recordare.musicxml"}
    if p.suffix.lower() in (".musicxml", ".xml") and (b"<score-partwise" in head or b"<score-timewise" in head):
        return {"matches": True, "confidence": 98, "mediaType": "application/vnd.recordare.musicxml+xml"}
    return {"matches": False, "confidence": 0, "mediaType": ""}


def handle_inspect(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file():
        return build_receipt(source="ludus.music-score", status="SKIPPED", findings=[], summary="Score file missing.")
    head = read_header(p, 64)
    if head.startswith(MIDI_MAGIC):
        info = _parse_midi(p)
        findings = []
        if info["ppq"] <= 0:
            findings.append({"id": "SCORE-MIDI-PPQ", "anchor": "score:m1:b1/1", "severity": "blocking", "detail": "Invalid MIDI PPQ division."})
        return build_receipt(
            source="ludus.music-score",
            status="FAIL" if findings else "PASS",
            findings=findings,
            summary=f"MIDI fmt={info['format']} tracks={info['tracks']} ppq={info['ppq']}",
        )
    if p.name.endswith(".score.json"):
        parsed = _parse_ludus_score_v1(p)
        findings = _detect_voice_leading_issues(parsed["events"])
        status = "FAIL" if any(f["severity"] == "blocking" for f in findings) else "PASS"
        return build_receipt(source="ludus.music-score", status=status, findings=findings, summary=f"score-v1 {len(parsed['events'])} events")
    parsed = _parse_musicxml_events(_load_musicxml_text(p))
    findings = _detect_voice_leading_issues(parsed["events"])
    status = "FAIL" if any(f["severity"] == "blocking" for f in findings) else "PASS"
    return build_receipt(source="ludus.music-score", status=status, findings=findings, summary=f"MusicXML {len(parsed['parts'])} parts, {len(parsed['events'])} notes")


def handle_render(params: Dict[str, Any]) -> Dict[str, Any]:
    packet = params.get("packet") or {}
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    metrics: List[Dict[str, Any]] = []
    items: List[Dict[str, Any]] = []
    subtitle = "Rational score review"
    if p and p.is_file():
        head = read_header(p, 64)
        if head.startswith(MIDI_MAGIC):
            info = _parse_midi(p)
            metrics = [
                {"id": "tracks", "label": "Tracks", "value": str(info["tracks"]), "status": "info"},
                {"id": "ppq", "label": "PPQ", "value": str(info["ppq"]), "status": "info"},
            ]
            items = [{"kind": "midi-track", "track": i + 1, "anchor": f"score:part=T{i+1}:m1:b1/1"} for i in range(info["tracks"])]
            subtitle = f"MIDI format {info['format']} · {info['ppq']} PPQ"
        elif p.name.endswith(".score.json"):
            parsed = _parse_ludus_score_v1(p)
            metrics = [
                {"id": "parts", "label": "Parts", "value": str(len(parsed["parts"])), "status": "info"},
                {"id": "events", "label": "Events", "value": str(len(parsed["events"])), "status": "info"},
                {"id": "bpm", "label": "Tempo", "value": f"{parsed['tempoBpm']} BPM", "status": "info"},
            ]
            items = parsed["events"][:120]
            subtitle = f"Ludus score-v1 · {len(parsed['parts'])} parts · {parsed['tempoBpm']} BPM"
        else:
            parsed = _parse_musicxml_events(_load_musicxml_text(p))
            measures = max((e["measure"] for e in parsed["events"]), default=0)
            metrics = [
                {"id": "parts", "label": "Parts", "value": str(len(parsed["parts"])), "status": "info"},
                {"id": "measures", "label": "Measures", "value": str(measures), "status": "info"},
                {"id": "bpm", "label": "Tempo", "value": f"{parsed['tempoBpm']} BPM", "status": "info"},
            ]
            items = parsed["events"][:120]
            subtitle = f"MusicXML · {len(parsed['parts'])} parts · {measures} bars"
    return build_review_view(
        blade_id=MANIFEST["id"],
        packet_id=str(packet.get("packetId") or "pkt_local"),
        revision_id=str(packet.get("revisionId") or "rev_1"),
        surface="score-staves",
        compare_mode=str(params.get("viewMode") or "playback"),
        title=p.name if p else "Music Score",
        subtitle=subtitle,
        metrics=metrics,
        items=items,
        overlays=list(params.get("overlays") or []),
        controls=["play-pause", "seek-measure", "ab-stem", "set-pitch", "set-tempo", "promote-scar"],
    )


def _parse_bpm(params: Dict[str, Any]) -> int:
    raw = params.get("bpm")
    if raw is None:
        return 120
    if isinstance(raw, bool) or not isinstance(raw, int):
        raise BladeError("invalidRequest", "Tempo BPM must be an integer in 20..300.", exit_code=2)
    if not (20 <= raw <= 300):
        raise BladeError("invalidRequest", "Tempo BPM must be 20..300.", exit_code=2)
    return raw


def handle_edit(params: Dict[str, Any]) -> Dict[str, Any]:
    """Optional reversible dry-run patch for MusicXML or score-v1 (`setTempo`, `setPitch`, `setDynamic`)."""
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file():
        raise BladeError("notFound", "Score source file missing.", exit_code=1)
    base_bytes = p.read_bytes()
    actual_digest = sha256_bytes(base_bytes)
    expected = str(params.get("baseDigest") or "")
    if expected and expected != actual_digest:
        raise BladeError("conflict", f"Stale baseDigest ({expected[:12]} != {actual_digest[:12]}).", exit_code=4)
    op = str(params.get("op") or "setTempo")
    if p.name.endswith(".score.json"):
        doc = json.loads(base_bytes.decode("utf-8"))
        before = copy.deepcopy(doc)
        if op == "setTempo":
            bpm = _parse_bpm(params)
            doc.setdefault("timing", {})["bpm"] = bpm
            summary = f"setTempo -> {bpm} BPM"
        elif op == "setPitch":
            idx = int(params.get("eventIndex") or 0)
            midi = 60 if params.get("midi") is None else int(params["midi"])
            if idx < 0 or idx >= len(doc.get("events") or []) or not (0 <= midi <= 127):
                raise BladeError("invalidRequest", "Invalid eventIndex or MIDI note.", exit_code=2)
            doc["events"][idx].setdefault("pitch", {})["soundingMidi"] = midi
            summary = f"setPitch event[{idx}] -> MIDI {midi}"
        else:
            raise BladeError("invalidRequest", f"Unsupported score patch op '{op}'.", exit_code=2)
        after_text = json.dumps(doc, indent=2) + "\n"
        before_text = json.dumps(before, indent=2) + "\n"
        return {
            "ok": True,
            "valid": True,
            "dryRun": bool(params.get("dryRun", True)),
            "mutatedSource": False,
            "baseDigest": actual_digest,
            "candidateDigest": sha256_bytes(after_text.encode("utf-8")),
            "forwardPatch": {"op": op, "fullText": after_text},
            "inversePatch": {"op": "restore", "fullText": before_text},
            "previewSummary": summary,
        }
    # MusicXML minimal tempo/pitch dry-run patch.
    xml_text = base_bytes.decode("utf-8", errors="replace")
    if op == "setTempo":
        bpm = _parse_bpm(params)
        import re

        if 'tempo="' in xml_text:
            after_text = re.sub(r'tempo="[0-9.]+"', f'tempo="{bpm}"', xml_text, count=1)
        else:
            after_text = xml_text.replace("</measure>", f'<sound tempo="{bpm}"/></measure>', 1)
        return {
            "ok": True,
            "valid": True,
            "dryRun": bool(params.get("dryRun", True)),
            "mutatedSource": False,
            "baseDigest": actual_digest,
            "candidateDigest": sha256_bytes(after_text.encode("utf-8")),
            "forwardPatch": {"op": op, "bpm": bpm, "fullText": after_text},
            "inversePatch": {"op": "restore", "fullText": xml_text},
            "previewSummary": f"setTempo -> {bpm} BPM",
        }
    raise BladeError("invalidRequest", f"Unsupported MusicXML patch op '{op}'.", exit_code=2)


def handle_scar(params: Dict[str, Any]) -> Dict[str, Any]:
    def check_score(path: Path, rule: Dict[str, Any]) -> bool:
        max_midi = int(rule.get("maxMidi") or 96)
        min_midi = int(rule.get("minMidi") or 24)
        score_file = path if path.is_file() else next(
            (x for x in sorted(path.rglob("*")) if x.is_file() and x.suffix in (".musicxml", ".xml", ".mxl", ".json")),
            None,
        )
        if not score_file:
            return False
        parsed = _parse_ludus_score_v1(score_file) if score_file.name.endswith(".score.json") else _parse_musicxml_events(_load_musicxml_text(score_file))
        findings = _detect_voice_leading_issues(parsed["events"], max_midi=max_midi, min_midi=min_midi)
        target = rule.get("rule_id")
        return any(f["id"] == target for f in findings) if target else bool(findings)

    return stage_b_scar_check(params.get("issue") or {}, params.get("fixtureBundle") or {}, check_score)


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
