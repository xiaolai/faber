#pragma once
#include <stdint.h>

enum {
    FABER_HISTORY_OPEN = 1, FABER_HISTORY_OBSERVE, FABER_HISTORY_FOLLOW,
    FABER_HISTORY_STOP, FABER_HISTORY_REVOKE, FABER_HISTORY_ISSUE, FABER_HISTORY_DELIVER
};
enum {
    FABER_HISTORY_OK = 0, FABER_HISTORY_INVALID, FABER_HISTORY_CONFLICT, FABER_HISTORY_GAP
};
typedef struct {
    uint64_t sequence;
    uint32_t op, following, foreground, requested_following, requested_foreground;
    uint32_t is_new, automatic, same_head, capture_ok, same_digest, problem_changed;
} FaberHistoryInput;

typedef struct {
    uint64_t sequence;
    uint32_t status, following, foreground, revoked, refresh_activity, insert_revision, append_event;
} FaberHistoryPlan;

FaberHistoryPlan faber_review_history_v1(FaberHistoryInput input);
typedef struct {
    uint64_t cursor;
    uint32_t status, include_output, include_revision, save_operation;
} FaberReceiptPlan;
FaberReceiptPlan faber_review_receipt_v1(uint64_t cursor, uint32_t op, uint32_t append, uint32_t automatic);
