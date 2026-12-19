#pragma once
#include <stdint.h>

// Agent IDs are opaque equality keys local to a single call. Zero means absent.
// All clocks and deadlines are Unix milliseconds.
typedef struct {
    uint64_t owner, generation, expires_ms;
} FaberReviewLease;

typedef struct {
    FaberReviewLease lease;
    uint32_t status, observed;
} FaberReviewDecision;

typedef struct {
    uint64_t a, b, c, d;
} FaberReviewFingerprint;

enum {
    FABER_CLAIM = 1, FABER_RENEW = 2, FABER_RELEASE = 3,
    FABER_DELIVER = 4, FABER_OBSERVE = 5, FABER_REPLY = 6
};
enum {
    FABER_ACCEPTED = 0, FABER_BUSY = 1, FABER_STALE = 2,
    FABER_OVERFLOW = 3, FABER_MISMATCH = 4, FABER_INVALID = 5
};
FaberReviewDecision faber_review_apply_v1(FaberReviewLease lease, uint64_t now_ms,
    uint32_t op, uint64_t agent, uint64_t expected_generation, uint32_t matches);
uint32_t faber_review_active_v1(FaberReviewLease lease, uint64_t now_ms);

// Return 0 for conflict, 1 for historical receipt, 2 for current receipt.
// token_agent == 0 selects cursor-based replay.
uint32_t faber_review_replay_v1(FaberReviewLease lease, uint64_t now_ms,
    uint64_t token_agent, uint64_t token_generation, uint64_t saved_cursor, uint64_t cursor,
    FaberReviewFingerprint saved_digest, FaberReviewFingerprint digest);
