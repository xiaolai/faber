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

// Existing, absent and incomplete project pins. Codes 0..4 map to missing, create,
// incomplete, resolve, or resolve and retain the embedded release.
uint8_t faber_cli_pin_v1(bool release, bool digest, bool valid, bool write, bool bundled);
bool faber_cli_baseline_v1(bool provenance, bool key, bool tier, bool same, bool visual, bool message);
// 0 pass, 1 fail, 2 infrastructure error, 3 review required, 4 skipped.
uint8_t faber_cli_aggregate_v1(bool fail, bool infra, bool review, bool skip, bool pass);
int32_t faber_cli_audit_exit_v1(uint8_t result, size_t count);
bool faber_cli_block_v1(bool measured, bool muted, bool error, bool warning, bool strict);
int32_t faber_cli_hig_exit_v1(bool error, bool fail, bool skip, int32_t first);
bool faber_cli_shared_v1(bool ios, bool mac, bool remaining);
uint8_t faber_cli_gate_v1(bool skipped, bool blocking, bool mandatory);
uint8_t faber_cli_tier_v1(bool failed, bool mismatch, bool skipped);
bool faber_cli_hig_limit_v1(int64_t value, bool allow_zero);
size_t faber_cli_hig_page_v1(size_t total, size_t offset, size_t limit);

// Select the first present candidate, or 6 when none is present.
uint8_t faber_repo_choose_v1(bool a, bool b, bool c, bool d, bool e, bool f);
bool faber_repo_prefix_v1(size_t count, bool tokens);
uint8_t faber_repo_apple_v1(bool known, bool ios);
uint8_t faber_repo_inspect_v1(uint8_t mode, const char *value);
const char *faber_repo_era_v1(const char *platform, bool gtk, bool qt);
size_t faber_repo_slug_v1(const char *value, uint8_t *output, size_t capacity);

bool faber_digest_adopt_v1(bool present, bool valid, bool safe, bool earlier);
bool faber_digest_proposed_v1(bool present, bool moved);

bool faber_cli_worktree_v1(bool directory, bool locked, bool children);
uint8_t faber_cli_proof_v1(bool passed, bool failed, bool finding);
bool faber_cli_folder_v1(bool declared, bool missing, bool unscoped);
bool faber_cli_path_v1(bool same, bool ancestor);
bool faber_cli_route_v1(bool slash, bool authority, bool parent, size_t count);
bool faber_cli_token_order_v1(bool lhs, bool rhs, bool more, bool equal, bool alphabetical);
// mac records followed by ios records. Each carries six UInt64LE length-prefixed
// UTF-8 fields in order (rule, path, line, snippet, severity, confidence).
bool faber_cli_apple_duplicates_v1(const uint8_t *input, size_t size, size_t mac, size_t ios, uint8_t *flags);

bool faber_cmd_init_v1(bool exists, bool force);
uint8_t faber_cmd_selection_v1(bool provided, bool folder);
size_t faber_cmd_identifier_v1(const char *name, uint8_t *output, size_t capacity);
bool faber_cmd_tray_v1(bool selected, bool apple, bool windows, bool is_linux);
uint8_t faber_cmd_skill_v1(bool exists, bool same, bool force);
uint8_t faber_cmd_parent_v1(bool link, bool directory, bool target);
uint8_t faber_cmd_file_v1(bool link, bool directory, bool regular);
const char *faber_cmd_skill_path_v1(const char *target);
bool faber_cmd_vm_v1(bool start, bool setup, bool resolve);
bool faber_cmd_iso_v1(bool windows, bool supplied, bool skip, bool resolve);
uint8_t faber_cmd_ram_v1(bool managed, bool is_linux);
bool faber_cmd_drift_v1(bool present, bool same);
bool faber_cmd_status_v1(bool listed, bool active, bool clean, bool current, bool healthy);
uint8_t faber_cmd_session_v1(bool exact, bool duplicate, bool matched);
uint8_t faber_cmd_cached_v1(bool available, bool verified, bool unknown);
uint8_t faber_cmd_record_v1(bool unknown, bool dated, bool verified, bool quarantined);
bool faber_cmd_mobile_options_v1(bool hardware, bool checkpoint, bool nofetch, bool image);
bool faber_cmd_checkpoint_v1(bool checkpoint, bool is_linux);
uint8_t faber_cmd_destination_v1(bool targets, bool directory);
bool faber_cmd_starter_v1(bool obsidian, bool emerald);
bool faber_cmd_listing_v1(bool success, bool decoded);

bool faber_cmd_mcp_error_v1(bool failed, bool rejected, bool outcome, bool embedded);
bool faber_cmd_rejected_v1(const char *label);
uint8_t faber_cmd_inventory_v1(bool listed, bool active, bool clean, bool current, bool healthy, bool recent);
uint8_t faber_cmd_inventory_exit_v1(bool listed, bool reachable);
uint8_t faber_cmd_target_edit_v1(bool daemon, bool theme, bool restricted, bool invalid);
bool faber_cmd_target_inventory_v1(bool accepted, bool decoded, bool identified);
bool faber_cmd_health_v1(bool pid, bool accepted, bool version);
uint8_t faber_cmd_session_state_v1(bool running, bool paused, bool refresh, bool identity);
bool faber_cmd_diagnostics_v1(bool clean, bool valid, bool recent);
