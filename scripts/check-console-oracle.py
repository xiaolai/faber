"""Validate Rattle output independently before emitting candidate console vectors."""
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "verification" / "console"))
from vectors import reproduce


def validate(candidate):
    # Construct allowable commands per observable device state. All other
    # command bytes, including reserved ones, must be rejected.
    decisions = bytearray(b"0" * 4096)
    for state in range(8, 16):
        frozen, frame, owner = state & 4, state & 2, state & 1
        decisions[64 + state] = ord("6" if frozen else "5")
        if frozen and owner:
            decisions[48 + state] = ord("4")
            if frame:
                decisions[32 + state] = ord("3")
        if not frozen and frame:
            decisions[state] = ord("1")
            decisions[16 + state] = ord("2")
    if candidate["steps"] != decisions.decode():
        raise ValueError("Console ownership or command mismatch")
    # Only 1 and 4096 are legal lengths in the boundary sweep. Within
    # each row only contained areas, points and their union are legal.
    if candidate["shapes"] != "00000000" + "00000111" * 2 + "00000000" * 2:
        raise ValueError("Console note or geometry mismatch")


if __name__ == "__main__":
    candidate = reproduce(sys.argv[1])
    validate(candidate)
    print(json.dumps(candidate, indent=2))
