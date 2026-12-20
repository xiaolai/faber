# Standalone Studio relaunch

The [atlas](atlas.html) shows the launch flow. The first decision consumes
started, file present and valid read. The second consumes enabled, preview
only and blocked. The eight binary rows cover each decision. The proof
assumes truthful host observations. Swift tests check file and image handling,
window reappearance and debounced writes.

```sh
set -eu
out=$(mktemp -d)
bash verification/prove-model.sh verification/reopen reopen 2 10 "$RATTLE_SOURCE" "$out/model"
python3 verification/reopen/oracle.py --binary "$out/model" > "$out/verified.json"
cmp "$out/verified.json" verification/reopen/vectors.json
python3 verification/reopen/check.py
```
