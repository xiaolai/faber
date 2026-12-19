#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
bool faber_live_frame_v1(bool ok, uint64_t bytes, bool file, bool identity, bool grade);
bool faber_live_finish_v1(uint64_t planned, uint64_t received, uint64_t problems, bool valid);
// 0 abort or initial phase, 1 navigate, 2 act, 3 capture, 4 verify, 5 complete.
uint8_t faber_live_step_v1(uint8_t phase, bool success, bool first);
// op 0 unsupported, 1 equal, 2 different, 3 >=, 4 <=, 5 >, 6 <, 7 contains
typedef struct { size_t start, length; uint8_t op, visual, accessibility; } FaberLiveExpression;
FaberLiveExpression faber_live_expression_v1(const uint8_t *, size_t);
uint8_t faber_live_compare_v1(uint8_t op, bool equal, bool contains, double actual, double expected);
bool faber_live_confirmed_v1(bool identity, bool stable, bool observed, bool matches);
uint8_t faber_wall_floor_v1(uint8_t platform);
bool faber_wall_hit_v1(uint8_t platform, bool interactive, bool enabled, double width, double height);
bool faber_wall_text_v1(bool truncated, bool title, bool named, bool cjk, double font, double line);
bool faber_wall_cjk_v1(uint32_t scalar);
uint16_t faber_wall_backoff_v1(bool outage, uint64_t attempt);
uint64_t faber_wall_cursor_v1(uint64_t index, uint64_t count, bool after, bool forward);
uint8_t faber_wall_toggle_v1(bool selected, uint64_t count);
bool faber_wall_missing_v1(uint8_t platform, bool implemented, bool available, bool remote);
bool faber_wall_error_v1(bool missing, bool available, bool mac, bool allow, bool remote, bool matches, bool ssh, bool invalid, bool denied, bool capture);

typedef struct { const uint8_t *data; size_t count; } FaberWallString;
bool faber_wall_replace_v1(uint64_t current, uint64_t next);
uint8_t faber_wall_pin_v1(uint8_t op, bool same, bool handled);
bool faber_wall_visible_v1(bool platform, bool route);
uint8_t faber_wall_bundle_v1(uint8_t platform, bool custom);
uint8_t faber_wall_restore_v1(bool error, bool path);
bool faber_wall_attach_v1(uint8_t platform);
uint8_t faber_wall_navigation_v1(FaberWallString error, FaberWallString current, bool loading, bool previous);
bool faber_wall_stale_message_v1(FaberWallString message, FaberWallString host, bool missing, bool available, bool mac, bool allow);
bool faber_wall_string_v1(uint8_t kind, FaberWallString text);
size_t faber_wall_note_v1(bool explicit_note, FaberWallString value, FaberWallString title, uint8_t *output, size_t capacity);
typedef struct {uint8_t action; uint16_t delay; uint64_t count;} FaberRecoveryPlan;
FaberRecoveryPlan faber_wall_recovery_v1(bool active, bool outage, uint64_t count);
uint64_t faber_wall_advance_v1(uint64_t current, uint64_t incoming);
uint8_t faber_wall_plan_v1(uint8_t platform, bool missing);
bool faber_wall_edit_present_v1(bool exists, uint8_t op);
bool faber_wall_export_v1(bool explicit_format, bool json, bool preferred);
bool faber_wall_refresh_v1(uint8_t op, bool success);
bool faber_wall_edits_v1(uint8_t op, uint8_t *flags, size_t count);
uint8_t faber_wall_selection_v1(bool explicit_id, bool valid, bool fallback);
uint8_t faber_wall_draft_v1(bool explicit_note, bool route);
uint8_t faber_wall_flow_v1(bool ok, bool shot, bool error);
uint8_t faber_wall_snapshot_v1(bool changed, bool attempted, bool loaded);
bool faber_wall_sync_v1(bool force, bool present, bool changed);
uint8_t faber_wall_banner_v1(bool structured, bool legacy, bool action);
uint8_t faber_wall_metadata_v1(uint8_t platform, bool web, bool mac);
uint8_t faber_wall_launch_v1(bool explicit_manifest, bool synced, bool restored);
uint8_t faber_wall_base_v1(uint8_t platform, bool custom, bool session);
uint64_t faber_wall_clamp_v1(uint64_t index, uint64_t count);
uint8_t faber_wall_commit_v1(bool current, bool success, bool action);
bool faber_wall_clear_error_v1(bool cleared, bool remaining, bool failed);
bool faber_wall_tap_v1(bool direct, bool x, bool y);
uint8_t faber_wall_capability_v1(uint8_t platform, bool implemented, bool available, bool empty, bool remote);
bool faber_wall_pin_write_v1(bool bound, bool same);
uint8_t faber_wall_pin_receipt_v1(bool saved, bool matched, bool draft);
bool faber_wall_incoming_v1(bool current, bool same, bool newer);
uint8_t faber_wall_read_v1(bool absent, bool decoded, bool supported);
uint64_t faber_wall_errors_v1(uint64_t platforms, bool banner, bool legacy);
uint8_t faber_wall_reservation_v1(uint8_t platform, bool browser, bool local, bool vm);
bool faber_wall_runner_status_v1(bool previous, bool enabled, bool available);
bool faber_wall_matches_v1(bool filtered, bool same);
uint8_t faber_wall_clear_frame_v1(bool failed, bool path, uint64_t bytes, bool explicit_clear);
bool faber_wall_dismiss_v1(bool filtered, bool structured, bool same, bool empty, bool prefix);
uint8_t faber_wall_record_v1(bool message, bool platform, bool frame);
uint64_t faber_wall_history_v1(uint64_t count);
bool faber_wall_begin_action_v1(uint8_t op, bool busy, bool missing);
bool faber_wall_receipt_v1(bool ok, bool identity, bool capture, uint64_t bytes, bool path);
uint8_t faber_wall_operation_v1(uint8_t op, bool current, bool valid);
uint8_t faber_wall_install_v1(bool repo, bool defaults, bool web, bool bundle);
uint8_t faber_wall_refresh_reply_v1(bool ticket, bool project, bool host, bool failed);
bool faber_wall_capture_reply_v1(bool project, bool scene, bool runner, bool session);
bool faber_wall_continue_v1(bool current, bool cancelled, bool pending);
bool faber_wall_publish_v1(bool deliberate, bool bound, bool local, bool same);
uint8_t faber_wall_cursor_face_v1(bool valid, bool after);
uint8_t faber_wall_pick_v1(bool flow, bool found, bool has_step);
uint8_t faber_wall_session_read_v1(bool failed, bool duplicate, bool prior);
