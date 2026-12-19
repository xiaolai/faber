# Native host decisions

The verification runner builds this model on the proof host before running
the production Rust comparison. No generated model code or Rattle runtime
is linked into Faber.

The 448 inputs cross six flags with seven operation tags. Each row compares
the ten decisions in source order. These check update eligibility, manual
and periodic scheduling, cancellation recovery, platform filtering and
fallback, link selection, artifact eligibility, direct input and frame reuse.
The negative control reverses the publisher signature guard. A build failure
without the expected proof diagnostic does not count as a rejection.

The model reasons about flags. Native signature verification, pixel decoding,
string classification, geometry and numeric bounds require separate tests.
The Swift bridge tests exercise the actual linked archive.
