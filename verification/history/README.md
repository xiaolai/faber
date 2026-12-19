# Review observation model

The model evaluates six Boolean facts for an existing authorized output. The
adapter compares the original and current revision IDs and supplies the current
follow flag, whether the call is automatic, the capture outcome, digest equality
and whether the stored problem would change.

A concurrent head change invalidates any capture. Stopping a watcher also
invalidates its pending capture. Only a successful observation with different
bytes creates a revision. A manual observation always emits an event, while an
automatic check emits one only for new bytes or a changed problem. The comparison
enumerates all 64 combinations and discards writes for conflicts.

These contracts cover decisions over supplied facts. The daemon tests separately
exercise signed counters, reopening, transaction rollback, events and evidence.

The same 64 rows independently enumerate the session inputs for installing a
frame (revocation, cancellation, pending draft and current selection) and
reloading history (revocation, cursor movement and expired leases). This proves
the decisions at the instant of evaluation. Host integration tests cover
resuming an asynchronous read and preserving the selected revision.
