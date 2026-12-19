#pragma once
#include <stdint.h>
// One nibble per requested platform, least significant first, using FaberIcon.h IDs.
// Returns the ordered effect stream (one nibble per effect), UINT64_MAX on rejection.
uint64_t faber_icon_export_plan_v1(uint64_t platforms, uint8_t render_previews);
uint8_t faber_icon_publish_v1(uint8_t car_required, uint8_t car_failed, uint8_t failed);
// Selection n means no selection. After removal n-1 means none, n means invalid.
uint64_t faber_icon_deletion_v1(uint64_t count, uint64_t selected, uint64_t removed);
typedef struct {
    double scale, x, y, rotation, opacity;
} FaberIconTransform;
FaberIconTransform faber_icon_reset_v1(void);
// Invalid scale (bit 0), opacity (bit 1), position or angle (bit 2).
uint8_t faber_icon_transform_issues_v1(FaberIconTransform transform);
