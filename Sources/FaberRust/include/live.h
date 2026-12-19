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
uint8_t faber_wall_floor_v1(uint8_t platform);
bool faber_wall_hit_v1(uint8_t platform, bool interactive, bool enabled, double width, double height);
bool faber_wall_text_v1(bool truncated, bool title, bool named, bool cjk, double font, double line);
bool faber_wall_cjk_v1(uint32_t scalar);
uint16_t faber_wall_backoff_v1(bool outage, uint64_t attempt);
uint64_t faber_wall_cursor_v1(uint64_t index, uint64_t count, bool after, bool forward);
uint8_t faber_wall_toggle_v1(bool selected, uint64_t count);
bool faber_wall_missing_v1(uint8_t platform, bool implemented, bool available, bool remote);
bool faber_wall_error_v1(bool missing, bool available, bool mac, bool allow, bool remote, bool matches, bool ssh, bool invalid, bool denied, bool capture);
