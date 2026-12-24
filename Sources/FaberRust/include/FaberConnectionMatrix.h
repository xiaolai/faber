#pragma once
#include <stdint.h>

// Coarse-grained C-ABI entrypoint for the proved Rattle T2 `connection_matrix` kernel (`#3074`).
// Fail-closed: unknown `op` returns `UINT64_MAX`.

typedef struct {
    uint8_t op;
    uint64_t a0, a1, a2, a3, a4, a5, a6, a7;
} FaberConnectionMatrixInput;

uint64_t faber_connection_matrix_eval_v1(FaberConnectionMatrixInput input);
