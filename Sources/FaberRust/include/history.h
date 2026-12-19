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

typedef struct {
    uint32_t revoked, opening, online, connected_build, busy, draft, has_frame, newer, held, earlier;
} FaberReviewSessionState;

typedef struct {
    uint32_t cancelled, selected, moved, expired, note, same_mark, denied, ok, gap;
} FaberReviewSessionInput;

typedef struct {
    uint32_t preview, enable, leave, select, pin, save, reuse, change_access, keep_hold, use_held, earlier, install, reload, accept_page, remove, accept, opened;
} FaberReviewSessionPlan;
FaberReviewSessionPlan faber_review_session_v1(FaberReviewSessionState state, FaberReviewSessionInput input);
#include <stddef.h>
#include <stdbool.h>
bool faber_history_bind_v1(bool output,bool owner,bool cursor,bool events);
uint8_t faber_history_object_v1(bool existing,int64_t used,int64_t bytes,bool commit);
int64_t faber_history_next_v1(int64_t offset,size_t revisions,size_t issues,size_t events);
size_t faber_history_png_limit_v1(void);
uint8_t faber_history_png_v1(const uint8_t *data,size_t len,size_t frames,int64_t w,int64_t h);
uint8_t faber_history_fetch_v1(bool board,bool version,bool digest,bool matching,bool cached);
size_t faber_review_limit_v1(void);
uint8_t faber_review_access_v1(uint8_t op);
uint8_t faber_review_field_v1(uint8_t op,uint8_t key);
int32_t faber_review_exit_v1(bool ok,bool invalid,bool gap,bool conflict);
bool faber_review_text_v1(uint8_t kind,size_t bytes,bool blank,bool control,bool nul,bool absolute);
bool faber_review_offset_v1(int64_t offset);
bool faber_review_values_v1(bool has_x,bool has_y,double x,double y,double zoom,int64_t after,int64_t generation);
uint8_t faber_review_refresh_v1(bool revoked,bool pending,bool opening,bool online,bool cursor);
uint8_t faber_review_amend_v1(uint8_t op,bool permitted);
bool faber_review_advance_v1(bool current,bool matching,bool accepted,bool cancelled);
bool faber_review_preview_v1(bool known,bool same,double elapsed);
bool faber_review_expired_v1(bool agent,double expires,double now);
double faber_review_point_v1(double value);
bool faber_review_reply_v1(uint8_t op);
