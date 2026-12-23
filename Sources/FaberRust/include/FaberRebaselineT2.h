#pragma once
#include <stdint.h>

// Coarse-grained C-ABI entrypoints for the 4 proved Rattle T2 kernels (`#2865` / `#2880`).
// Fail-closed: unknown `op` returns `UINT64_MAX`.

typedef struct {
    uint8_t op;
    uint64_t a0, a1, a2, a3, a4, a5, a6, a7;
} FaberT2EvidenceInput;

typedef struct {
    uint8_t op;
    uint64_t a0, a1, a2, a3, a4, a5, a6, a7;
} FaberT2CoverageInput;

typedef struct {
    uint8_t op;
    uint64_t a0, a1, a2, a3, a4, a5, a6, a7;
} FaberT2AuthorityInput;

typedef struct {
    uint8_t op;
    uint64_t a0, a1, a2, a3, a4, a5, a6, a7;
} FaberT2AdmissionInput;

uint64_t faber_t2_evidence_eval_v1(FaberT2EvidenceInput input);
uint64_t faber_t2_coverage_eval_v1(FaberT2CoverageInput input);
uint64_t faber_t2_authority_eval_v1(FaberT2AuthorityInput input);
uint64_t faber_t2_admission_eval_v1(FaberT2AdmissionInput input);
