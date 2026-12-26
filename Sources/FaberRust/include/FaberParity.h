#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    FABER_PARITY_CLIPPED = 1,
    FABER_PARITY_RESTORED = 2,
    FABER_PARITY_ABSENT = 3,
    FABER_PARITY_COMPARE = 4
};

// Coarse parity comparison evaluator consolidating hint, group, difference, geometry, style, scroll, and limits.
typedef struct {
    uint8_t op;
    bool b0, b1, b2, b3, b4, b5;
    size_t count;
    double value;
} FaberParityCompareInput;

typedef struct {
    uint32_t code;
    bool flag;
    size_t limit_elements, limit_history_hints, limit_compare_hints;
} FaberParityCompareResult;

FaberParityCompareResult faber_parity_compare_v2(FaberParityCompareInput input);

// Coarse parity workflow evaluator consolidating web, cell, column, and refresh.
typedef struct {
    uint8_t op, action, stage;
    bool b0, b1, b2, b3, b4, b5;
} FaberParityWorkflowInput;

uint8_t faber_parity_workflow_v2(FaberParityWorkflowInput input);

// Coarse parity evaluator consolidating the remaining 31 pure-threshold/state-machine rules
// behind a single C-ABI entrypoint inside `core/ffi`. Unknown `op` fails closed (`code == UINT32_MAX`).
// Ops:
//   0 frame, 1 capacity, 2 route, 3 publish, 4 intent, 5 fence, 6 session, 7 board,
//   8 effect, 9 field, 10 navigation, 11 address, 12 bounds, 13 viewport, 14 theme,
//   15 locale, 16 note, 17 position, 18 available, 19 mark, 20 peer, 21 budget,
//   22 sample, 23 hit, 24 control, 25 css, 26 lane, 27 lifecycle, 28 resize,
//   29 frame_source, 30 dimension.
typedef struct { double x, y, w, h; } FaberParityBox;

typedef struct {
    uint8_t op, a0, a1, a2;
    bool b0, b1, b2, b3, b4, b5;
    uint64_t u0, u1;
    int64_t i0, i1, i2, i3, i4, i5;
    size_t size0, size1, size2;
    double f0, f1, f2;
    const uint8_t *ptr0;
    const size_t *ptr1;
    const FaberParityBox *boxes;
} FaberParityEvalInput;

typedef struct {
    uint32_t code;
    uint8_t a0;
    bool flag, b0, b1, b2, b3;
    uint64_t u0;
    int64_t i0, i1, i2, i3;
    size_t size0;
    const char *cstr;
} FaberParityEvalResult;

FaberParityEvalResult faber_parity_eval_v1(FaberParityEvalInput input);
