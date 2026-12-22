"""Verification Gate entrypoint delegating to real-target replay & mutant kill (`verify.py`)."""
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import verify

if __name__ == "__main__":
    print(json.dumps(verify.verify_all(), sort_keys=True))
