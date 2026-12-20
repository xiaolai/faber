# Desktop decisions

The [atlas](atlas.html) maps each host observation to its event. The vectors
cover every byte value and every combination of the three Boolean inputs, plus all 16 automatic inspection combinations.
An isolated Linux proof checkout with the pinned Rattle compiler can reproduce
the reviewed artifact from the repository root.

```sh
set -eu
out=$(mktemp -d)
bash verification/prove-model.sh verification/desktop desktop 2 16 "$RATTLE_SOURCE" "$out/model"
python3 verification/desktop/oracle.py --binary "$out/model" > "$out/candidate.json"
cmp "$out/candidate.json" verification/desktop/vectors.json
python3 verification/desktop/check.py
```

The local verifier compiles the shipped Rust module and seventeen single-site
mutations. An invalid byte, missing line, unexpected output or surviving
mutation fails verification. The model proves the decision given the
observations. Separate socket and host tests cover the QMP display, RFB negotiation, relay lifetime and endpoint validation.
