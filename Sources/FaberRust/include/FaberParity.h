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
