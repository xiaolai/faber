# Editor decisions

The [atlas](atlas.html) maps each host observation to its event. The vectors
cover every byte value and every combination of the three Boolean inputs.
An isolated Linux proof checkout with the pinned Rattle compiler can reproduce
the reviewed artifact from the repository root.

```sh
set -eu
out=$(mktemp -d)
bash verification/prove-model.sh verification/editor editor 1 9 "$RATTLE_SOURCE" "$out/model"
python3 verification/editor/oracle.py --binary "$out/model" > "$out/candidate.json"
cmp "$out/candidate.json" verification/editor/vectors.json
python3 verification/editor/check.py
```

The local verifier compiles the shipped Rust module and ten single-site
mutations. An invalid byte, missing line, unexpected output or surviving
mutation fails verification. The model proves the decision given the
observations. Host tests cover the source of those observations, including
a changed draft with canonically equivalent but byte-distinct text.
