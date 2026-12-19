#pragma once
#include <stdbool.h>
#include <stdint.h>
enum {
    FABER_PARITY_CLIPPED = 1, FABER_PARITY_RESTORED = 2,
    FABER_PARITY_ABSENT = 3, FABER_PARITY_COMPARE = 4
};
uint32_t faber_parity_hint_v1(bool history, bool prior_clipped, bool clipped,
                              bool missing, bool control, bool same_tag);
bool faber_parity_geometry_v1(double spread);
bool faber_parity_style_v1(double spread);
bool faber_parity_scroll_v1(double distance);
// Operations 0 up, 1 matrix, 2 down, 3 set, 4 inspect, 5 act.
// Stage 0 start, 1 opened, 2 inspected. Results 0 unknown, 1 busy,
// 2 needs inspection, 3 open, 4 inspect, 5 publish, 6 close,
// 7 edit, 8 dispatch, 9 close failed matrix session, 10 abort.
uint8_t faber_parity_web_v1(uint8_t op, bool known, bool busy, bool bound, uint8_t stage, bool failed);
// 0 skip, 1 reject, 2 desktop, 3 explicit viewport.
uint8_t faber_parity_cell_v1(bool selected, bool admitted, bool viewport);
// Actions 0 open, 1 navigate, 2 reload, 3 scroll, 4 capture, 5 close.
// Results 0 perform, 1 reuse, 2 retry open, 3 capture.
uint8_t faber_parity_column_v1(uint8_t action, bool exists, bool closing, bool other, bool problem, bool started, bool resize);
// 0 skip, 1 status, 2 capture.
uint8_t faber_parity_refresh_v1(bool archived, bool working, bool pending, bool attached, bool live, bool pinned);
bool faber_parity_frame_v1(bool ok, bool board, bool revision, bool bytes, bool digest);
