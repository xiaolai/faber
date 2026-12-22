#pragma once
#include <stddef.h>
#include <stdint.h>

// Universal Artifact Reviewer (review.v2) pure Rust C-ABI bridge.
// Anchor scheme tags: 0=invalid, 1=ui, 2=doc.v1, 3=code, 4=asset, 5=score, 6=video, 7=media, 8=ext.
uint32_t faber_anchor_validate_v2(const uint8_t *ptr, size_t len);

// 3-state re-anchor FSM: 0=EXACT, 1=RELOCATED_CANDIDATE, 2=ORPHANED.
uint32_t faber_anchor_reanchor_v2(uint64_t same_digest, uint64_t exact_match,
                                  uint64_t content_fp_match, uint64_t ambiguous);

// INV_ANCHOR_NO_PHANTOM_SIGNOFF check (returns 1 iff valid human approval for exact revision/anchor).
uint32_t faber_anchor_approval_valid_v2(uint64_t approved_sha, uint64_t current_sha,
                                        uint64_t approved_anchor, uint64_t current_anchor,
                                        uint64_t reanchor_state, uint64_t human_actor);

// INV_ZERO_SILENT_MUTATION routing for review.v2 actions.
uint64_t faber_review_v2_patch_route(uint64_t op, uint64_t blade_has_edit_cap,
                                     uint64_t source_write_requested, uint64_t dry_run,
                                     uint64_t base_sha_flag, uint64_t live_sha_flag,
                                     uint64_t explicit_human_commit);

// Committed CAS candidate must differ from non-zero base SHA-256.
uint64_t faber_review_v2_candidate_distinct(uint64_t base_sha_flag,
                                            uint64_t candidate_sha_flag,
                                            uint64_t committed);

// Magic-byte sniffing & capability lattice gate: packs (magic_tag << 8) | gate_decision.
uint32_t faber_blade_magic_gate_v2(const uint8_t *ptr, size_t len,
                                   uint8_t declared_tier, uint8_t max_tier,
                                   uint8_t sandbox_ok, uint8_t trusted_t2);

// review.v2 op access: 0=local-only, 1=read, 2=write, 255=invalid.
uint8_t faber_review_v2_op_access(uint8_t op_tag);

// Per-blade derived-artifact quota check.
uint32_t faber_review_v2_quota_fits(uint64_t used_bytes, uint64_t new_bytes,
                                    uint64_t max_folder_bytes);

// Additive review_v2_* SQLite statements (never alters review.v1 schema version 1).
const char *faber_review_v2_sql(uint32_t id);
