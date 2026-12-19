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
// Local rect is centered at the origin. Zero alpha means skip the draw.
typedef struct {
    double x, y, radians, width, height, alpha, shadow_offset, shadow_blur;
} FaberIconDraw;
FaberIconDraw faber_icon_draw_v1(FaberIconTransform transform, uint32_t canvas, uint32_t width, uint32_t height);
// Snapshot decisions 1 live, 2 recovery, 3 busy, 4 conflict, 5 restore, 6 ignore.
uint8_t faber_icon_save_v1(uint8_t recovery, uint8_t exporting, uint8_t exists);
uint8_t faber_icon_restore_v1(uint8_t same_process, uint8_t allow_same);
uint8_t faber_icon_undo_v1(uint8_t background_changed, uint8_t mode_changed);
#include <stdbool.h>
typedef struct { bool reset, name, bundle, scan; } FaberIconLink;
FaberIconLink faber_icon_link_v1(bool available,bool changed,bool force,bool active,bool name,bool bundle,bool identifier);
// Results 0 pending, 1 fallback, 2 native, 3 failed. Effects 0 discard, 1 stop, 2 compile, 3 fallback, 4 native.
uint8_t faber_icon_refine_v1(bool current,bool enabled,bool overridden,uint8_t result);
bool faber_icon_subject_v1(uint64_t alpha);
typedef struct { uint8_t platform; int32_t score; } FaberIconCandidate;
FaberIconCandidate faber_icon_candidate_v1(const char *path, uint32_t size);
