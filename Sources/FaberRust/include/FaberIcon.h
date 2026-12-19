#pragma once
#include <stdint.h>
uint64_t faber_icon_canvas_max_v1(void);
uint8_t faber_icon_issues_v1(uint64_t schema, uint8_t name_present, uint64_t targets, uint64_t canvas);
// Platform IDs 1-6: Apple, Android, Windows, Linux, HarmonyOS, Web.
// Styles 0-2: default, freeform, plated.
uint8_t faber_icon_plate_v1(uint8_t platform, uint8_t style);
// Invalid input returns count. Rank is within selected or retained layers.
uint64_t faber_icon_rank_v1(uint64_t count, uint64_t selected, uint64_t destination,
                            uint64_t before, uint8_t moving, uint64_t rank);

#include <stddef.h>
// Operations: probe, backup, install, withdraw, restore. UINT8_MAX signals I/O failure.
// Probe returns source-present + 2 * destination-kind (absent, file, directory).
uint8_t faber_icon_commit_v1(const uint8_t *paths, size_t length, void *context,
                             uint8_t (*perform)(void *, size_t, uint8_t));
size_t faber_icon_app_id_v1(const uint8_t *input, size_t length, uint8_t *output, size_t capacity);

#include <stdbool.h>
uint8_t faber_icon_authorize_v1(bool fixture, bool picker, uint64_t count, bool busy);
uint8_t faber_icon_timing_v1(uint64_t runs, uint64_t pairs, uint64_t percent, bool disabled, bool metrics);
uint8_t faber_icon_safety_v1(bool picker, bool write, bool isolated);
bool faber_icon_fresh_v1(uint64_t previous, uint64_t now);
bool faber_icon_spacing_v1(uint64_t points);
typedef struct { uint8_t status; bool active; uint8_t appearance, selection; } FaberIconLaunch;
FaberIconLaunch faber_icon_launch_v1(const char *scene, const char *appearance, const char *targets);

typedef struct { uint64_t code, state, target; } FaberIconManifestIssue;
FaberIconManifestIssue faber_icon_manifest_v1(const uint8_t *bytes, size_t length);
