# Resource decisions

The command accepts one row of unsigned decimal integers per line.

```sh
printf '1 1 1 2 10 10 20 2 30 30 1 0 0 5 7 4 8\n' | cargo run --manifest-path core/Cargo.toml --frozen -q -p faber-resources -- --json
```

```text
pressure heavy active slots reserved request limit disk free required background suspended web priority last_use other_priority other_last_use
```

Pressure is normal (0), warning (1) or critical (2). Disk checking is skipped (0), missing a measurement (1) or measured (2). All flags are 0 or 1. Memory and disk quantities are bytes. Lower priority ranks and smaller use tokens are evicted first under critical pressure. Warning uses the tokens alone.

Output is an array containing the admission status, eligibility flag and pair ordering flag. Admission is allowed (0), critical (1), out of heavy slots (2), over the memory ceiling (3), missing disk data (4) or below the required disk headroom (5). Eligibility and ordering are independent. Apply ordering only to eligible candidates. The example produces `[0,1,1]`.
