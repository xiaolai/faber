#pragma once
#include <stdint.h>
// Synchronous, borrowed context. The callback returns one on success.
typedef uint32_t (*FaberStorageStep)(void *, uint32_t);
uint32_t faber_review_transaction_v1(void *, FaberStorageStep);
uint32_t faber_review_fits_v1(uint64_t used, uint64_t bytes);
uint64_t faber_review_page_v1(uint64_t count);
const char *faber_review_sql_v1(uint32_t operation);
