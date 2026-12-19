"""Perceptual dHash computation and Layer 3 same-OS baseline diff grading."""

from __future__ import annotations

if __package__ in (None, ""):
    from core_adapter import evaluate
else:
    from .core_adapter import evaluate

from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

try:
    from PIL import Image
except ImportError:  # pragma: no cover - Pillow is optional fallback
    Image = None  # type: ignore[assignment]

if __package__ in (None, ""):
    from geometry import GraderFinding, Verdict  # type: ignore[import-not-found]
else:
    from .geometry import GraderFinding, Verdict


def compute_dhash(image_path: Path, hash_size: int = 8) -> int:
    """Compute a 64-bit horizontal difference hash (dHash) for an image."""
    if Image is None:
        raise RuntimeError("Pillow (PIL) is required to compute perceptual dHash.")
    with Image.open(image_path) as img:
        resized = img.convert("L").resize((hash_size + 1, hash_size), Image.Resampling.LANCZOS)
        get_data = getattr(resized, "get_flattened_data", None) or resized.getdata
        pixels = list(get_data())
    return int(evaluate("dhash", hash_size, *pixels), 2)


def hamming_distance(hash_a: int, hash_b: int) -> int:
    width = (max(hash_a.bit_length(), hash_b.bit_length(), 1) + 3) // 4
    return evaluate("hamming", format(hash_a, f"0{width}x"), format(hash_b, f"0{width}x"))


def grade_layer3_dhash(
    candidate_image: Path,
    baseline_image: Optional[Path],
    *,
    candidate_os: str,
    baseline_os: Optional[str] = None,
    cell_id: str = "",
    max_pass_distance: int = 6,
    max_review_distance: int = 12,
) -> Tuple[Verdict, List[GraderFinding], Dict[str, Any]]:
    """Compare candidate screenshot against a same-OS baseline using 64-bit dHash."""
    decision = evaluate("baseline", baseline_image is not None and baseline_image.is_file(),
                        not baseline_os or baseline_os.lower() == candidate_os.lower())
    if decision == 0:
        return Verdict.SKIPPED, [], {"reason": "NO_BASELINE", "candidate_os": candidate_os}

    if decision == 1:
        finding = GraderFinding(
            layer=3,
            code="VIS-DHASH-OS-MISMATCH",
            severity="REVIEW_REQUIRED",
            cell_id=cell_id,
            message=(
                f"Cross-OS baseline diff refused: candidate_os={candidate_os!r} "
                f"!= baseline_os={baseline_os!r}. Same-OS baseline required."
            ),
            metrics={"candidate_os": candidate_os, "baseline_os": baseline_os},
            confidence="measured",
        )
        return Verdict.REVIEW_REQUIRED, [finding], {
            "reason": "CROSS_OS_MISMATCH",
            "candidate_os": candidate_os,
            "baseline_os": baseline_os,
        }

    cand_hash = compute_dhash(candidate_image)
    base_hash = compute_dhash(baseline_image)
    dist = hamming_distance(cand_hash, base_hash)
    meta = {
        "candidate_dhash": f"{cand_hash:016x}",
        "baseline_dhash": f"{base_hash:016x}",
        "hamming_distance": dist,
        "candidate_os": candidate_os,
        "baseline_os": baseline_os or candidate_os,
    }

    decision = evaluate("distance", dist, max_pass_distance, max_review_distance)
    if decision == 2:
        return Verdict.PASS, [], meta
    if decision == 3:
        finding = GraderFinding(
            layer=3,
            code="VIS-DHASH-DRIFT",
            severity="REVIEW_REQUIRED",
            cell_id=cell_id,
            message=(
                f"Perceptual dHash drift {dist}/64 exceeds pass threshold {max_pass_distance} "
                f"(within review band <= {max_review_distance})."
            ),
            metrics=meta,
            confidence="measured",
        )
        return Verdict.REVIEW_REQUIRED, [finding], meta

    finding = GraderFinding(
        layer=3,
        code="VIS-DHASH-FAIL",
        severity="FAIL",
        cell_id=cell_id,
        message=(
            f"Perceptual dHash regression {dist}/64 exceeds maximum threshold {max_review_distance}."
        ),
        metrics=meta,
        confidence="measured",
    )
    return Verdict.FAIL, [finding], meta
