# Conformance decisions

Run `cargo run --manifest-path core/Cargo.toml --frozen -p faber-conformance -- --json`.
Each row contains eleven Boolean flags (0 or 1) and an unsigned finding count.

```text
measured rubric error muted skip available actool sdk_known below_floor toolkit strict count
```

The CLI evaluates three independent decisions per row.

* `blocking` is 1 only for unsuppressed measured errors outside the rubric.
  The one-finding `audit` exit code is 3 for a skip, 1 for a blocking issue and 0
  otherwise. The host passes the aggregate blocking predicate for a full receipt.
* `freshness` is 2 if no tool probe succeeded. Otherwise missing actool, unknown SDK
  or SDK below the required floor gives 1 (stale). A current SDK and actool give
  0 (fresh) even without optional tools.
* `desktop` is 1 if there are desktop source findings. Without findings, toolkit
  evidence gives 0 (pass) and missing evidence gives 2 (review required).
  Strict desktop checks exit 1 on FAIL or REVIEW_REQUIRED, including missing toolkit evidence. Non-strict inspection exits 0 and reports the verdict.

Source scanning, probe execution, parsing version numbers, warning text and
evidence collection remain host responsibilities.
