# VM startup recovery

The [atlas](atlas.html) describes the two decisions. Each vector has two
outputs. The first consumes pending launch, unchanged snapshot, and confirmed
exit. The second consumes cached owner, same durable owner, and closed lease.
Rows run from 000 through 111. The pinned Rattle compiler proves two total
functions and nine postconditions. Reproduce on the Linux proof runner from
the repository root.

```sh
set -eu
out=$(mktemp -d)
bash verification/prove-model.sh verification/startup startup 2 9 "$RATTLE_SOURCE" "$out/model"
python3 verification/startup/oracle.py --binary "$out/model" > "$out/candidate.json"
cmp "$out/candidate.json" verification/startup/vectors.json
python3 verification/startup/check.py
```

The local verifier compares the production Rust decisions with the frozen
vectors and checks six single-site mutations. The proof assumes accurate
input observations. GuestLeaseTests separately exercise two SQLite
connections, including a CLI confirmation inside a daemon recovery probe.
