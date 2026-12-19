#pragma once
#include "storage.h"

// All mutations use the caller's open write transaction. The borrowed parameter
// encoding and row visitor are identical to faber_sql_query_v1.
// 0 storage error, 1 success, 2 skipped, 3 missing, 4 conflict, 5 unknown.
uint32_t faber_sql_service_v1(FaberSQL *,uint32_t operation,const uint8_t *,size_t,const int32_t *,size_t,void *,FaberCell);
// 0 reject, 1 read, 2 capture, 3 mutation, 4 stop/revoke, 5 leased mutation.
uint32_t faber_review_route_v1(const char *operation,uint32_t automatic);
