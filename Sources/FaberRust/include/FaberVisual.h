#pragma once
#include <stdint.h>
#include <stddef.h>
typedef struct {
    size_t evaluated;
    size_t changed;
    double ssim;
    uint32_t status;
} FaberVisualMetrics;
// All non-null pointers are borrowed for the call. Inputs are RGBA8 (width*height*4)
// and optional mask (width*height). Optional output must not alias any input.
FaberVisualMetrics faber_visual_compare_v1(
    const uint8_t *before, const uint8_t *after, size_t width, size_t height,
    const uint8_t *mask, uint8_t *heatmap, uint8_t tolerance, uint8_t allow_sparse);
