#!/usr/bin/env python3
"""Standalone Media Blade (`faber.media`): WAV/FLAC/AAC/MP3 metadata, sample-rate, and clipping review."""

from __future__ import annotations

import json
import struct
import sys
import wave
from pathlib import Path
from typing import Any, Dict, List

_ROOT = Path(__file__).resolve().parents[3]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

from conformance.blades.protocol import (
    BladeError,
    build_receipt,
    build_review_view,
    is_safe_input_file,
    read_header,
    run_stdio_blade,
    stage_b_scar_check,
)

MANIFEST = json.loads((Path(__file__).with_name("blade.json")).read_text(encoding="utf-8"))


def _probe_wav(path: Path) -> Dict[str, Any]:
    with wave.open(str(path), "rb") as wf:
        sr = wf.getframerate()
        ch = wf.getnchannels()
        sw = wf.getsampwidth()
        frames = wf.getnframes()
        peaks: List[float] = []
        clipped = 0
        # Compute 48 downsampled peak buckets without loading huge files into RAM.
        buckets = 48
        step = max(frames // buckets, 1)
        max_val = float((1 << (8 * sw - 1)) - 1) if sw in (2, 4) else 127.0
        for _ in range(buckets):
            chunk = wf.readframes(step)
            if not chunk:
                break
            peak = 0.0
            if sw == 2:
                samples = struct.iter_unpack("<h", chunk[: (len(chunk) // 2) * 2])
                for (s,) in samples:
                    av = abs(s) / max_val
                    if av > peak:
                        peak = av
                    if abs(s) >= 32767:
                        clipped += 1
            else:
                peak = min(1.0, max(abs(b - 128) / 128.0 for b in chunk))
            peaks.append(round(peak, 4))
        dur_ms = (frames * 1000) // max(sr, 1)
        return {
            "sampleRate": sr,
            "channels": ch,
            "sampleWidthBytes": sw,
            "frames": frames,
            "durationMs": dur_ms,
            "clippedSamples": clipped,
            "peaks": peaks,
        }


def handle_match(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("path") or ""))
    if p is None or not p.is_file():
        return {"matches": False, "confidence": 0, "mediaType": ""}
    head = read_header(p, 16)
    if head.startswith(b"RIFF") and head[8:12] == b"WAVE":
        return {"matches": True, "confidence": 98, "mediaType": "audio/wav"}
    if head.startswith(b"fLaC"):
        return {"matches": True, "confidence": 98, "mediaType": "audio/flac"}
    ext = p.suffix.lower()
    if ext == ".mp3" and (
        head.startswith(b"ID3")
        or (len(head) >= 2 and head[0] == 0xFF and (head[1] & 0xE0) == 0xE0)
    ):
        return {"matches": True, "confidence": 88, "mediaType": "audio/mpeg"}
    if ext == ".aac" and (
        (len(head) >= 2 and head[0] == 0xFF and (head[1] & 0xF6) == 0xF0)
        or (len(head) >= 12 and head[4:8] == b"ftyp")
    ):
        return {"matches": True, "confidence": 88, "mediaType": "audio/aac"}
    return {"matches": False, "confidence": 0, "mediaType": ""}


def handle_inspect(params: Dict[str, Any]) -> Dict[str, Any]:
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    if p is None or not p.is_file():
        return build_receipt(source="faber.media", status="SKIPPED", findings=[], summary="Media file missing.")
    head = read_header(p, 16)
    if not (head.startswith(b"RIFF") and head[8:12] == b"WAVE"):
        return build_receipt(
            source="faber.media",
            status="SKIPPED",
            findings=[],
            summary="Compressed audio format recognized; full sample analysis skipped without ffprobe.",
        )
    info = _probe_wav(p)
    findings: List[Dict[str, Any]] = []
    if info["sampleRate"] not in (44100, 48000, 96000):
        findings.append({
            "id": "MEDIA-SAMPLE-RATE",
            "anchor": f"media:a1:0..{info['durationMs']}@{info['sampleRate']}Hz#s0..s{info['frames']}",
            "severity": "advisory",
            "detail": f"Non-standard sample rate {info['sampleRate']} Hz (prefer 48000 Hz).",
        })
    if info["clippedSamples"] > 0:
        findings.append({
            "id": "MEDIA-CLIPPING",
            "anchor": f"media:a1:0..{info['durationMs']}@{info['sampleRate']}Hz#s0..s{info['frames']}",
            "severity": "blocking",
            "detail": f"Detected {info['clippedSamples']} full-scale clipped samples.",
        })
    status = "FAIL" if any(f["severity"] == "blocking" for f in findings) else "PASS"
    return build_receipt(source="faber.media", status=status, findings=findings, summary=f"WAV {info['sampleRate']}Hz {info['durationMs']}ms")


def handle_render(params: Dict[str, Any]) -> Dict[str, Any]:
    packet = params.get("packet") or {}
    p = is_safe_input_file(str(params.get("sourcePath") or ""))
    metrics: List[Dict[str, Any]] = []
    items: List[Dict[str, Any]] = []
    subtitle = "Audio stem review"
    if p and p.is_file() and read_header(p, 16).startswith(b"RIFF"):
        info = _probe_wav(p)
        metrics = [
            {"id": "sr", "label": "Sample Rate", "value": f"{info['sampleRate']} Hz", "status": "pass" if info["sampleRate"] == 48000 else "info"},
            {"id": "dur", "label": "Duration", "value": f"{info['durationMs']} ms", "status": "info"},
            {"id": "clip", "label": "Clipped", "value": str(info["clippedSamples"]), "status": "fail" if info["clippedSamples"] > 0 else "pass"},
        ]
        items = [{"kind": "waveform", "peaks": info["peaks"], "sampleRate": info["sampleRate"], "frames": info["frames"], "anchor": f"media:a1:0..{info['durationMs']}@{info['sampleRate']}Hz#s0..s{info['frames']}"}]
        subtitle = f"{info['channels']}ch · {info['sampleRate']} Hz · {info['frames']} samples"
    return build_review_view(
        blade_id=MANIFEST["id"],
        packet_id=str(packet.get("packetId") or "pkt_local"),
        revision_id=str(packet.get("revisionId") or "rev_1"),
        surface="waveform",
        compare_mode=str(params.get("viewMode") or "a-b-audio"),
        title=p.name if p else "Media Asset",
        subtitle=subtitle,
        metrics=metrics,
        items=items,
        overlays=list(params.get("overlays") or []),
        controls=["play-pause", "seek", "pin-sample-range", "a-b-toggle", "promote-scar"],
    )


def handle_edit(_params: Dict[str, Any]) -> Dict[str, Any]:
    raise BladeError("editUnsupported", "Standalone Media blade is non-destructive read-only.", exit_code=1)


def handle_scar(params: Dict[str, Any]) -> Dict[str, Any]:
    def check_wav(path: Path, rule: Dict[str, Any]) -> bool:
        target_sr = rule.get("requireSampleRate")
        wav_file = path if path.is_file() else next(path.glob("*.wav"), None)
        if not wav_file:
            return False
        info = _probe_wav(wav_file)
        if target_sr and info["sampleRate"] != int(target_sr):
            return True
        return info["clippedSamples"] > 0

    return stage_b_scar_check(params.get("issue") or {}, params.get("fixtureBundle") or {}, check_wav)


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
