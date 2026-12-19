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

#include <stdbool.h>
typedef struct {int64_t x,y,width,height;} FaberVisualRegion;
typedef struct {double ratio,percent,ssim; uint32_t distance; bool passed;} FaberVisualDecision;
typedef struct {double meanRatio,meanSSIM,minSSIM,maxRatio; uint32_t maxDistance; bool passed;} FaberVisualSummary;
typedef struct {size_t cols,rows,width,height,sheetWidth,sheetHeight;} FaberVisualGrid;
typedef struct {double x,y,width,height;} FaberVisualFrame;
typedef struct {size_t count; double center,size;} FaberVisualMovement;
bool faber_visual_valid_v1(FaberVisualRegion);
bool faber_visual_contains_v1(FaberVisualRegion,int64_t,int64_t);
bool faber_visual_threshold_v1(double);
bool faber_visual_directory_v1(bool,bool,bool,bool);
uint8_t faber_visual_pair_v1(bool,bool);
FaberVisualDecision faber_visual_decide_v1(FaberVisualMetrics,double,bool,double,uint64_t,uint64_t);
FaberVisualGrid faber_visual_grid_v1(size_t,intptr_t,intptr_t,intptr_t,bool);
// Buffers borrowed for one call. Output regions hold at least base + extra entries.
void faber_visual_mask_v1(uint8_t*,size_t,size_t,const FaberVisualRegion*,size_t);
size_t faber_visual_merge_v1(const FaberVisualRegion*,size_t,const FaberVisualRegion*,size_t,FaberVisualRegion*);
uint64_t faber_visual_dhash_v1(const uint8_t gray[72]);
FaberVisualSummary faber_visual_summary_v1(const FaberVisualDecision*,size_t,size_t);
FaberVisualMovement faber_visual_movement_v1(const FaberVisualFrame*,size_t);
bool faber_visual_png_v1(const char*,bool);
// Return strings owned by Rust. Release once with faber_visual_release_v1.
char *faber_visual_platform_v1(const char*);
char *faber_visual_component_v1(const char*);
char *faber_visual_baseline_v1(const char*,const char*,const char*,const char*,uint8_t);
void faber_visual_release_v1(char*);
// Borrowed packed UTF-8 names, first the left list, then the right list.
// The result array holds up to count pairs. Absent indices are SIZE_MAX.
typedef struct {size_t left,right; uint8_t action;} FaberVisualPair;
size_t faber_visual_align_v1(const uint8_t*,size_t,const size_t*,size_t,size_t,FaberVisualPair*);
char *faber_visual_label_v1(const char*,const char*);
