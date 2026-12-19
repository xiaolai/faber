#pragma once
#include <stdint.h>
#include <stdbool.h>
bool faber_journal_matches_v1(bool session,bool identifier,bool snapshot,bool epoch,bool sent,bool effect,bool settle);
uint8_t faber_journal_replay_v1(bool saved,bool request,bool unsent,bool unverified,bool payload,bool valid,bool snapshot,bool epoch);
uint8_t faber_journal_ack_v1(bool stale,bool matched,bool typing);
// Synchronous, borrowed context. The callback returns one on success.
typedef uint32_t (*FaberStorageStep)(void *, uint32_t);
uint32_t faber_review_transaction_v1(void *, FaberStorageStep);
uint32_t faber_review_fits_v1(uint64_t used, uint64_t bytes);
uint64_t faber_review_page_v1(uint64_t count);
const char *faber_review_sql_v1(uint32_t operation);

typedef struct {
    uint64_t first, cursor, count, page;
} FaberReviewWindow;
// page is zero on conflict or an invalid cursor.
FaberReviewWindow faber_review_window_v1(uint64_t head, uint64_t position, uint32_t history);
uint32_t faber_review_watch_v1(uint32_t following, uint32_t foreground, uint32_t recent);

// The caller serializes every operation on a connection. kind=0 daemon,
// 1 sandbox ledger without Review, 2 guest reservation store.
#include <stddef.h>
typedef struct FaberSQL FaberSQL;
FaberSQL *faber_sql_open_v1(const char *path, uint32_t kind);
void faber_sql_close_v1(FaberSQL *);
const char *faber_sql_error_v1(FaberSQL *);
int32_t faber_sql_changes_v1(FaberSQL *);
typedef uint32_t (*FaberApply)(void *);
// 1 committed, 2 body rejected with successful rollback, 0 SQLite failure.
uint32_t faber_sql_transaction_v1(FaberSQL *, void *, FaberApply);
typedef void (*FaberCell)(void *, int32_t, const uint8_t *, int32_t);
// Text parameters are concatenated UTF-8 spans. A length of -1 denotes NULL.
// Every pointer except the connection is borrowed for the call only.
// Static SQL for a named operation and its binding count. NULL for unknown signatures.
const char *faber_sql_statement_v1(const char *name, size_t count);
uint32_t faber_sql_query_v1(FaberSQL *,const char *,const uint8_t *,size_t,const int32_t *,size_t,void *,FaberCell);
// Call under an existing write transaction. Actions 0 daemon boot, 1 design
// restart, 2 suspend, 3 prepare resume, 4 resumed, 5 resume failed, 6 stop.
// Returns 1 for success, 2 for stale session, 0 for storage failure.
uint32_t faber_sql_session_v1(FaberSQL *, uint8_t, int64_t, const uint8_t *, size_t);
uint8_t faber_journal_start_v1(bool target,bool empty,bool unverified,bool manifest);
uint8_t faber_journal_cached_v1(bool present,bool decoded,bool platform,bool pending);
bool faber_journal_fresh_v1(int64_t now,int64_t expiry,bool session,bool platform,bool epoch,bool reference);
