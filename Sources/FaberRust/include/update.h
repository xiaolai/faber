#pragma once
#include <stdint.h>

uint32_t faber_update_gate_v1(const char *ledger, const char *reservations, uint32_t probe);
const char *faber_update_sql_v1(uint32_t table);
