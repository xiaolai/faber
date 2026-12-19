#pragma once
#include <stdint.h>

uint8_t faber_audit_blocks_v1(uint8_t measured, uint8_t rubric, uint8_t error, uint8_t muted);
uint8_t faber_audit_result_v1(uint8_t skipped, uint8_t blocking);
uint8_t faber_spec_freshness_v1(uint8_t available, uint8_t actool, uint8_t sdk_known, uint8_t below_floor);
uint8_t faber_desktop_verdict_v1(uint64_t findings, uint8_t toolkit);
uint8_t faber_desktop_exit_v1(uint8_t verdict, uint8_t strict);

#include <stdbool.h>
#include <stddef.h>
int32_t faber_harvest_exit_v1(bool unknown, bool drift, bool dry);
bool faber_harvest_consistent_v1(bool exit_matches, bool mode_matches, bool unknown, bool coverage, bool sources);
bool faber_harvest_decodable_v1(int32_t exit_code, bool output);
int32_t faber_missing_pack_exit_v1(bool rubric, bool source, bool live);
uint8_t faber_grade_v1(bool pass, bool fail, bool infra);
uint8_t faber_rule_rank_v1(bool id, bool alias, bool scoped, bool engine);
uint8_t faber_rule_scope_v1(bool start, bool end, bool valid, bool applies);
bool faber_rule_search_v1(const uint8_t *value, size_t n, const uint8_t *term, size_t m);
// 0 keep, 1 add, 2 replace, 3 abort. Flags encode linked, needed, executable, exists, owned.
uint8_t faber_helper_plan_v1(bool linked, bool needed, bool executable, bool exists, bool owned);

// Project root traversal returns 0 ascend, 1 select, 2 stop at the boundary.
uint8_t faber_project_root_v1(bool yaml, bool lock, bool git, bool top);
bool faber_orphan_pin_v1(bool release, bool hash);
bool faber_valid_pack_v1(bool platform, bool rules);
bool faber_pack_binding_v1(bool present, bool occupied);
// Registry source returns 0 embedded, 1 locked installation, 2 explicit files.
uint8_t faber_registry_source_v1(bool explicit_path, bool pin, bool stacks);
bool faber_registry_directory_v1(bool dir, bool crosswalk, bool web);
size_t faber_rule_selection_v1(const uint8_t *ranks, size_t count);
// Contrast returns 0 unmeasured, 1 run grader, 2 deliver receipt.
uint8_t faber_contrast_plan_v1(bool stable, bool unstable, bool finished, bool measured);

size_t faber_static_limit_v1(uint8_t field);
const char *faber_static_catalog_v1(const char *key);
uint8_t faber_static_rule_v1(bool skip, bool token, bool hex, bool apple, bool color, bool web,
                             bool font, bool kit, bool image, bool outline);
// 1 empty, 2 invalid SVG, 3 undecodable, 4 incorrect master dimensions, 8 over budget.
uint8_t faber_static_asset_v1(int64_t bytes, bool svg, bool root, bool raster, bool decoder,
                              int64_t width, int64_t height, bool icon);
uint8_t faber_desktop_rule_v1(bool gnome, bool window, bool allow, bool qml, bool token, bool hex);
bool faber_desktop_path_v1(bool absolute, bool parent, bool ignored, bool safe, bool dir);
#include "FaberUpdatePolicy.h"
