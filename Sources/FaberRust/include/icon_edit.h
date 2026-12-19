#pragma once
#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>
typedef struct { size_t slot; uint8_t hidden, moving; } FaberLayerSlot;
typedef struct { size_t count, selected; } FaberLayerResult;
// One spare slot. Operations insert/replace/remove/toggle/move/visible = 1...6.
// Selected == count means none. SIZE_MAX on rejection.
FaberLayerResult faber_icon_edit_v1(FaberLayerSlot *slots, size_t count, size_t selected, uint8_t command, size_t index);
uint8_t faber_icon_background_v1(uint64_t current,uint64_t expected,bool changed,bool texture,bool asset);
uint8_t faber_icon_tray_v1(double scale,double alpha,bool custom,bool available);
// Synchronous staging, asset writes, manifest, publish or recovery move, abort.
bool faber_icon_snapshot_v1(bool live,void *ctx,bool (*run)(void *,uint8_t));
