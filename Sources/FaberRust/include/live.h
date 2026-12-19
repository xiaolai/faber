#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
bool faber_live_frame_v1(bool ok, uint64_t bytes, bool file, bool identity, bool grade);
bool faber_live_finish_v1(uint64_t planned, uint64_t received, uint64_t problems, bool valid);
// 0 abort or initial phase, 1 navigate, 2 act, 3 capture, 4 verify, 5 complete.
uint8_t faber_live_step_v1(uint8_t phase, bool success, bool first);
// op 0 unsupported, 1 equal, 2 different, 3 >=, 4 <=, 5 >, 6 <, 7 contains
typedef struct { size_t start, length; uint8_t op, visual, accessibility; } FaberLiveExpression;
FaberLiveExpression faber_live_expression_v1(const uint8_t *, size_t);
uint8_t faber_live_compare_v1(uint8_t op, bool equal, bool contains, double actual, double expected);
bool faber_live_confirmed_v1(bool identity, bool stable, bool observed, bool matches);
