#pragma once
#include <stdbool.h>
#include "storage.h"

// All mutations use the caller's open write transaction. The borrowed parameter
// encoding and row visitor are identical to faber_sql_query_v1.
// 0 storage error, 1 success, 2 skipped, 3 missing, 4 conflict, 5 unknown,
// 6 invalid interval or counter overflow, 7 ambiguous target.
uint32_t faber_sql_service_v1(FaberSQL *,uint32_t operation,const uint8_t *,size_t,const int32_t *,size_t,void *,FaberCell);
// 0 reject, 1 read, 2 capture, 3 mutation, 4 stop/revoke, 5 leased mutation.
uint32_t faber_review_route_v1(const char *operation,uint32_t automatic);
int64_t faber_design_advance_v1(int64_t base,int64_t delta);
bool faber_design_schedule_v1(bool accepted,bool replayed,bool job);
bool faber_design_invariant_v1(bool invalid,bool duplicate,bool orphan,bool link);
uint32_t faber_design_provenance_v1(bool project,bool session,int64_t now,int64_t expiry,int64_t captured);
bool faber_design_terminal_v1(const char *state);
int32_t faber_design_exit_v1(const char *state);
