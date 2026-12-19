#pragma once
#include <stdint.h>

// Platforms 1 macOS, 2 iOS, 3 Android, 4 Windows, 5 Linux, 6 Harmony, 7 Web.
// Postures 0 absent, 1 desktop, 2 phone, 3 tablet, 4 folded, 5 unfolded, 6 half-open.
uint8_t faber_project_posture_v1(uint8_t platform, uint8_t posture);
uint8_t faber_project_foldable_v1(uint8_t platform, uint8_t posture, uint8_t flow_foldable);
uint8_t faber_project_rank_v1(uint8_t platform);
// Viewport kind 0 desktop, 1 phone, 2 profiled Linux desktop.
uint8_t faber_project_kind_v1(uint8_t platform, uint8_t posture, uint8_t profiled);
uint16_t faber_project_dimension_v1(uint8_t kind, uint8_t height);
