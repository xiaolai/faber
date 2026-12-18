# Review a local PNG

Use matching direct macOS builds of `faber` and `faberd` in the same profile. Start the companion daemon through its installed LaunchAgent and check `faber daemon status --json`. The CLI and MCP share `review.v1` receipts. Discover operations with `faber review describe --json`, which also works while the daemon is down.

## Open and hand off

Run this from a shell with `jq`. Set `PNG` to the absolute path of a working copy of your original PNG. Keep that path and its parent directory in place for the review. Save new versions as complete PNGs by atomically replacing the file at that path.

```sh
RUN=$(uuidgen)
review() { faber review "$1" --request "$2" --json; }
OPEN=$(faber review open "$PNG" --json)
O=$(printf '%s' "$OPEN" | jq -er 'select(.ok) | .outputId')
R=$(printf '%s' "$OPEN" | jq -er 'select(.ok) | .revisionId')
MARK=$(review mark "$(jq -nc --arg id "$RUN-mark" --arg o "$O" --arg r "$R" \
  '{operationId:$id,outputId:$o,revisionId:$r,note:"Make the selected platforms clearer. Keep Apple and Web selected.",x:0.5,y:0.5}')")
I=$(printf '%s' "$MARK" | jq -er 'select(.ok) | .issueId')
CURSOR=$(printf '%s' "$MARK" | jq -er 'select(.ok) | .cursor')
review context "$(jq -nc --arg o "$O" '{outputId:$o}')"
```

Share the output and issue IDs with the agent. Grant any editing or export access separately in the agent's own tools. Local `open` grants review of one regular, single-frame PNG at the chosen path, defaulting to follow mode. The parent directory must retain its identity. PNGs are capped at 8 MiB and 32 megapixels, with a transport limit that can be lower. Agents use the output ID and receive the filename, review metadata, notes and authorized evidence. MCP exposes neither filesystem paths nor the ability to grant or revoke access. Review is local to the daemon profile, so share the local MCP connection with agents permitted to use its grants.

## Claim, edit, deliver and observe

Configure the agent's stdio MCP server with command `faber` and args `["mcp"]` using the same direct profile. Call `faber_review_read` for reads and `faber_review_run` for mutations. For example, send this `tools/call` parameter object after replacing `OUTPUT`, `ISSUE` and `RUN` with the values above.

```json
{"name":"faber_review_run","arguments":{"op":"claim","outputId":"OUTPUT","issueId":"ISSUE","operationId":"RUN-claim","agent":"first"}}
```

Save the returned `generation` as `G`. The lease lasts 90 seconds. Use `renew` with the same output, issue, agent and generation before it expires. Every distinct mutation needs a new `operationId`. If a result is lost, resend the identical request with its original ID and check `replayed` and `current`. CLI requests take the same fields, with `op` implied by the subcommand. Use `--request -` to send a JSON object on stdin.

After making the edit and producing the new PNG externally, compute `D=$(shasum -a 256 "$PNG" | cut -d ' ' -f 1)`. Use this CLI example or the same fields with `op: "deliver"` via `faber_review_run`.

```sh
LEASE=$(jq -nc --arg o "$O" --arg i "$I" --argjson g "$G" \
  '{outputId:$o,issueId:$i,agent:"first",generation:$g}')
review deliver "$(printf '%s' "$LEASE" | jq -c --arg id "$RUN-deliver" --arg d "$D" \
  '. + {operationId:$id,digest:$d}')"
review events "$(jq -nc --arg o "$O" --argjson c "$CURSOR" '{outputId:$o,after:$c}')"
```

`deliver` records the agent's declaration and digest. It has no top-level `revisionId`. With follow enabled, look for a separate `observe` event whose digest matches `D`, including events that may have arrived before the delivery declaration. Advance `after` to the returned cursor on each poll. For an explicit observation, send the following request. A `gap` means you need to check the recovery message and use a fresh operation ID when retrying an observation that already produced a receipt.

```sh
OBS=$(review observe "$(jq -nc --arg id "$RUN-observe" --arg o "$O" --arg d "$D" \
  '{operationId:$id,outputId:$o,digest:$d}')")
NEW_R=$(printf '%s' "$OBS" | jq -er 'select(.ok) | .revisionId')
review evidence "$(jq -nc --arg o "$O" --arg r "$NEW_R" '{outputId:$o,revisionId:$r}')"
```

`evidence` returns the stored PNG as base64 `data`, with its digest and dimensions under `revisions`. The original evidence remains accessible with `R`. Comments are anchored to the named revision. A matching digest establishes which PNG Faber observed. Runtime state, semantic identity across frames, branch selection, formal approval and readiness to ship require separate evidence or workflows.

## Resume and switch agents

The app requests foreground updates. Polling `status` keeps these active, and they pause within three seconds of the last poll. Explicit CLI follow continues across window closure and daemon restarts until stopped. Stopping updates leaves earlier notes accessible. Revocation blocks access to the review through this profile. File permissions and the ability to run the local CLI remain operating-system responsibilities.

For older records, pass `nextOffset` from a `get`, `context` or `export` receipt as `offset` to the same operation. Each page holds up to 100 of each kind, starting with the newest page, ordered chronologically inside it. If the cursor changes while paging, start again to avoid combining snapshots. For continuous processing use `events` with `after`. A failed observation has a non-success event code and carries no image digest.

To exercise a daemon restart on a stable installation, run `launchctl kickstart -k "gui/$(id -u)/review.faber.daemon"` and check `faber daemon status --json` again. For a dev installation, use its own job label and `faber-dev` throughout. Resume with the same output ID and last consumed cursor. Read `context` to obtain current issues and lease status, then read `events` after the saved cursor. A restart does not extend an active lease.

Release the first agent's lease or let it expire. Claim the same issue as `second` using a fresh operation ID and save the new generation. Verify the boundary by sending a fresh `reply` using the old agent and generation while the second lease is active. Expect `code: "conflict"` and CLI exit 4. Read `context` and make subsequent writes with the current lease. Local `revokeAccess` with a fresh operation ID and the output ID ends the grant. Subsequent agent reads return `denied`. Use `unfollow` to pause automatic observation while keeping the grant active.

## Run the export sheet pilot

Use the [synthetic A–E cases](review-pilot.v1.json) for controlled PNGs at one size. The [isolated export sheet procedure](export-sheet.md) supplies the scene for capturing the original. B and C preserve the two selected platforms. D introduces a visible third selection. E corrects the image and leaves independent companion evidence missing. The expected results are operator judgments. These fixture labels do not represent captured screenshots or completed trials.

For the real pilot, start with your own original and repeat the handoff for three actual edits. Use both CLI and MCP, restart once, and switch agents once. Keep pre- and post-edit evidence and the original remarks in the review. Use the same scene return procedure for the comparison and record setup, first discovery, waiting, manual refreshes, relocalization, repeated instructions, copied material and any behind-the-scenes help per round. Check that preserved selections carry forward and that any alignment ambiguity is visible. Keep the synthetic fixture and the real session observations distinct when reporting results.
