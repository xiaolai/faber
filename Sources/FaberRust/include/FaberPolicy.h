#pragma once
#include <stdint.h>

// 0 ink, 1 stroke, 2 overflow, 3 contrast. Unknown indices return NaN.
double faber_optical_limit_v1(uint8_t index);
// Bit i corresponds to argument i. Zero contrast denotes an unavailable background.
uint8_t faber_optical_warnings_v1(double coverage, double survival, double android,
                                  double pwa, double light, double dark);
