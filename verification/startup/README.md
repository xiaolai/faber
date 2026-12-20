# VM startup recovery

The [atlas](atlas.html) describes the three decisions. Each vector has three
outputs. The first consumes pending launch, unchanged snapshot, and confirmed
exit. The second consumes cached owner, same durable owner, and closed lease.
The third consumes active original lease, replacement owner and charged instance.
Rows run from 000 through 111. The pinned Rattle compiler proves three total
functions and fifteen postconditions. Reproduce on the Linux proof runner from
the repository root.

```sh
set -eu
out=$(mktemp -d)
bash verification/prove-model.sh verification/startup startup 3 15 "$RATTLE_SOURCE" "$out/model"
python3 verification/startup/oracle.py --binary "$out/model" > "$out/candidate.json"
cmp "$out/candidate.json" verification/startup/vectors.json
python3 verification/startup/check.py
```

The local verifier compares the production Rust decisions with the frozen
vectors and checks nine single-site mutations. The proof assumes accurate
input observations. GuestLeaseTests separately exercise two SQLite
connections, including a CLI confirmation inside a daemon recovery probe.
