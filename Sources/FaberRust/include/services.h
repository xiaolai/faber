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
// Workload route: 0 skip, 1 unique running target, 2 existing binding.
uint32_t faber_design_workload_v1(bool project,bool session,bool opening,bool target,bool matching);
// 0 absent, 1 usable, 2 stopped or manifest changed.
uint32_t faber_design_binding_v1(bool present,bool running,bool manifest);
bool faber_design_capture_ready_v1(bool ready,bool replayed);
// 0 skip, 1 inspect, 2 stale revision, 3 wrong target, 4 invalid live evidence.
uint32_t faber_design_capture_v1(int64_t revision,int64_t base,bool target,bool matching,bool bound,bool cold,bool receipt);

typedef struct {
    bool tree, gradable, session, epoch, snapshot, revision, platform, frame;
} FaberObservationFacts;
typedef struct {
    uint32_t status;
    bool expired, valid;
} FaberLeaseProjection;

bool faber_design_live_v1(bool bound, bool reference, int64_t expiry, int64_t now);
bool faber_design_observed_v1(FaberObservationFacts facts);
uint32_t faber_design_readback_v1(bool digest, bool decoded, bool requested, bool matching);
FaberLeaseProjection faber_design_projection_v1(bool closed, int64_t expiry, int64_t now, bool frozen, bool epoch, bool generation);
uint32_t faber_design_writer_v1(bool closed, int64_t expiry, int64_t now, bool frozen, bool allowFrozen, bool writer, bool epoch, bool generation);
