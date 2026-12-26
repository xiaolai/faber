#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
// Consolidated umbrella header (12 legacy headers grouped in Wave E).

// --- BEGIN storage.h ---
bool faber_journal_matches_v1(bool session,bool identifier,bool snapshot,bool epoch,bool sent,bool effect,bool settle);
uint8_t faber_journal_replay_v1(bool saved,bool request,bool unsent,bool unverified,bool payload,bool valid,bool snapshot,bool epoch);
uint8_t faber_journal_ack_v1(bool stale,bool matched,bool typing);
// Synchronous, borrowed context. The callback returns one on success.
typedef uint32_t (*FaberStorageStep)(void *, uint32_t);
const char *faber_review_sql_v1(uint32_t operation);

typedef struct {
    uint64_t first, cursor, count, page;
} FaberReviewWindow;
// page is zero on conflict or an invalid cursor.
FaberReviewWindow faber_review_window_v1(uint64_t head, uint64_t position, uint32_t history);
uint32_t faber_review_watch_v1(uint32_t following, uint32_t foreground, uint32_t recent);

// The caller serializes every operation on a connection. kind=0 daemon,
// 1 sandbox ledger without Review, 2 guest reservation store.
typedef struct FaberSQL FaberSQL;
FaberSQL *faber_sql_open_v1(const char *path, uint32_t kind);
void faber_sql_close_v1(FaberSQL *);
const char *faber_sql_error_v1(FaberSQL *);
int32_t faber_sql_changes_v1(FaberSQL *);
typedef uint32_t (*FaberApply)(void *);
// 1 committed, 2 body rejected with successful rollback, 0 SQLite failure.
uint32_t faber_sql_transaction_v1(FaberSQL *, void *, FaberApply);
typedef void (*FaberCell)(void *, int32_t, const uint8_t *, int32_t);
// Text parameters are concatenated UTF-8 spans. A length of -1 denotes NULL.
// Every pointer except the connection is borrowed for the call only.
// Static SQL for a named operation and its binding count. NULL for unknown signatures.
const char *faber_sql_statement_v1(const char *name, size_t count);
uint32_t faber_sql_query_v1(FaberSQL *,const char *,const uint8_t *,size_t,const int32_t *,size_t,void *,FaberCell);
// Call under an existing write transaction. Actions 0 daemon boot, 1 design
// restart, 2 suspend, 3 prepare resume, 4 resumed, 5 resume failed, 6 stop.
// Returns 1 for success, 2 for stale session, 0 for storage failure.
uint32_t faber_sql_session_v1(FaberSQL *, uint8_t, int64_t, const uint8_t *, size_t);
uint8_t faber_journal_start_v1(bool target,bool empty,bool unverified,bool manifest);
uint8_t faber_journal_cached_v1(bool present,bool decoded,bool platform,bool pending);
bool faber_journal_fresh_v1(int64_t now,int64_t expiry,bool session,bool platform,bool epoch,bool reference);
// --- END storage.h ---

// --- BEGIN services.h ---

// All mutations use the caller's open write transaction. The borrowed parameter
// encoding and row visitor are identical to faber_sql_query_v1.
// 0 storage error, 1 success, 2 skipped, 3 missing, 4 conflict, 5 unknown,
// 6 invalid interval or counter overflow, 7 ambiguous target.
uint32_t faber_sql_service_v1(FaberSQL *,uint32_t operation,const uint8_t *,size_t,const int32_t *,size_t,void *,FaberCell);
// 0 reject, 1 read, 2 capture, 3 mutation, 4 stop/revoke, 5 leased mutation.
uint32_t faber_review_route_v1(const char *operation,uint32_t automatic);
int64_t faber_design_advance_v1(int64_t base,int64_t delta);
bool faber_design_schedule_v1(bool accepted,bool replayed,bool job);
bool faber_design_invariant_v1(bool invalid,bool duplicate,bool orphan,bool link);
uint32_t faber_design_provenance_v1(bool project,bool session,int64_t now,int64_t expiry,int64_t captured);
bool faber_design_terminal_v1(const char *state);
int32_t faber_design_exit_v1(const char *state);
// Workload route: 0 skip, 1 unique running target, 2 existing binding.
uint32_t faber_design_workload_v1(bool project,bool session,bool opening,bool target,bool matching);
// 0 absent, 1 usable, 2 stopped or manifest changed.
uint32_t faber_design_binding_v1(bool present,bool running,bool manifest);
bool faber_design_capture_ready_v1(bool ready,bool replayed);
// 0 skip, 1 inspect, 2 stale revision, 3 wrong target, 4 invalid live evidence.
uint32_t faber_design_capture_v1(int64_t revision,int64_t base,bool target,bool matching,bool bound,bool cold,bool receipt);

typedef struct {
    bool tree, gradable, session, epoch, snapshot, revision, platform, frame;
} FaberObservationFacts;
typedef struct {
    uint32_t status;
    bool expired, valid;
} FaberLeaseProjection;

bool faber_design_live_v1(bool bound, bool reference, int64_t expiry, int64_t now);
bool faber_design_observed_v1(FaberObservationFacts facts);
uint32_t faber_design_readback_v1(bool digest, bool decoded, bool requested, bool matching);
FaberLeaseProjection faber_design_projection_v1(bool closed, int64_t expiry, int64_t now, bool frozen, bool epoch, bool generation);
uint32_t faber_design_writer_v1(bool closed, int64_t expiry, int64_t now, bool frozen, bool allowFrozen, bool writer, bool epoch, bool generation);
// --- END services.h ---

// --- BEGIN history.h ---

enum {
    FABER_HISTORY_OPEN = 1, FABER_HISTORY_OBSERVE, FABER_HISTORY_FOLLOW,
    FABER_HISTORY_STOP, FABER_HISTORY_REVOKE, FABER_HISTORY_ISSUE, FABER_HISTORY_DELIVER
};
enum {
    FABER_HISTORY_OK = 0, FABER_HISTORY_INVALID, FABER_HISTORY_CONFLICT, FABER_HISTORY_GAP
};
typedef struct {
    uint64_t sequence;
    uint32_t op, following, foreground, requested_following, requested_foreground;
    uint32_t is_new, automatic, same_head, capture_ok, same_digest, problem_changed;
} FaberHistoryInput;

typedef struct {
    uint64_t sequence;
    uint32_t status, following, foreground, revoked, refresh_activity, insert_revision, append_event;
} FaberHistoryPlan;

FaberHistoryPlan faber_review_history_v1(FaberHistoryInput input);
typedef struct {
    uint64_t cursor;
    uint32_t status, include_output, include_revision, save_operation;
} FaberReceiptPlan;
FaberReceiptPlan faber_review_receipt_v1(uint64_t cursor, uint32_t op, uint32_t append, uint32_t automatic);

typedef struct {
    uint32_t revoked, opening, online, connected_build, busy, draft, has_frame, newer, held, earlier;
} FaberReviewSessionState;

typedef struct {
    uint32_t cancelled, selected, moved, expired, note, same_mark, denied, ok, gap;
} FaberReviewSessionInput;

typedef struct {
    uint32_t preview, enable, leave, select, pin, save, reuse, change_access, keep_hold, use_held, earlier, install, reload, accept_page, remove, accept, opened;
} FaberReviewSessionPlan;
FaberReviewSessionPlan faber_review_session_v1(FaberReviewSessionState state, FaberReviewSessionInput input);
bool faber_history_bind_v1(bool output,bool owner,bool cursor,bool events);
uint8_t faber_history_object_v1(bool existing,int64_t used,int64_t bytes,bool commit);
int64_t faber_history_next_v1(int64_t offset,size_t revisions,size_t issues,size_t events);
size_t faber_history_png_limit_v1(void);
uint8_t faber_history_png_v1(const uint8_t *data,size_t len,size_t frames,int64_t w,int64_t h);
uint8_t faber_history_fetch_v1(bool board,bool version,bool digest,bool matching,bool cached);
size_t faber_review_limit_v1(void);
uint8_t faber_review_access_v1(uint8_t op);
uint8_t faber_review_field_v1(uint8_t op,uint8_t key);
int32_t faber_review_exit_v1(bool ok,bool invalid,bool gap,bool conflict);
bool faber_review_text_v1(uint8_t kind,size_t bytes,bool blank,bool control,bool nul,bool absolute);
bool faber_review_offset_v1(int64_t offset);
bool faber_review_values_v1(bool has_x,bool has_y,double x,double y,double zoom,int64_t after,int64_t generation);
uint8_t faber_review_refresh_v1(bool revoked,bool pending,bool opening,bool online,bool cursor);
uint8_t faber_review_amend_v1(uint8_t op,bool permitted);
bool faber_review_advance_v1(bool current,bool matching,bool accepted,bool cancelled);
bool faber_review_preview_v1(bool known,bool same,double elapsed);
bool faber_review_expired_v1(bool agent,double expires,double now);
double faber_review_point_v1(double value);
bool faber_review_reply_v1(uint8_t op);
// --- END history.h ---

// --- BEGIN update.h ---

uint32_t faber_update_gate_v1(const char *ledger, const char *reservations, uint32_t probe);
const char *faber_update_sql_v1(uint32_t table);
// --- END update.h ---

// --- BEGIN scheduling.h ---
// 255 invalid. Lease states 0 queued, 1 reserving, 2 running, 3 paused,
// 4 suspended, 5 unverified, 6 reprobe, 7 cancelled, 8 released.
// Probe 0 pending, 1 alive, 2 unknown, 3 exited. Return lease state or 9 to probe.
uint8_t faber_recover_v1(uint8_t state, uint8_t web, uint8_t zero, uint8_t probe, uint8_t cancelled);
// 0 terminal, 1 withdraw queued, 2 persist request
uint8_t faber_cancel_v1(uint8_t state);
// 0 retain, 1 release, 2 cancel, 3 release with host, 4 cancel with host
uint8_t faber_exit_v1(uint8_t verified,uint8_t cancelled,uint8_t release,uint8_t queued,uint8_t occupied);
// Stage 0 waiting, 1 shortage, 2 lost CAS, 3 contended, 4 promoted.
// 0 skip, 1 attempt, 2 fence, 3 discard, 4 admit, 5 admit and fence
uint8_t faber_queue_v1(uint8_t stage,uint8_t foreground,uint8_t blocked,uint8_t cancelled);
// Operation 0 snapshot, 1 restore, 2 suspend, 3 resume. Initial status
// 0 running, 1 suspended, 2 other. Outcome 0 success, 1 failure, 2 uncertain.
// Steps 0 start, 1 disk, 2 invalidate, 3 invoke, 4 suspend, 5 reserve RAM,
// 6 reserve lease, 7 begin resume, 8 confirm launch, 9 finish resume,
// 10 undo ledger, 11 undo lease, 12 undo RAM, 13 done, 14 failed,
// 15 unverified resume, 16 invalid state.
uint8_t faber_checkpoint_step_v1(uint8_t op,uint8_t status,uint8_t completed,uint8_t outcome);

// Active (1), charged (2), foreground (4). Unknown states retain charges.
uint8_t faber_occupancy_v1(uint8_t state);
// --- END scheduling.h ---

// --- BEGIN document.h ---
// One nibble per requested platform, least significant first, using FaberIcon.h IDs.
// Returns the ordered effect stream (one nibble per effect), UINT64_MAX on rejection.
uint64_t faber_icon_export_plan_v1(uint64_t platforms, uint8_t render_previews);
uint8_t faber_icon_publish_v1(uint8_t car_required, uint8_t car_failed, uint8_t failed);
// Selection n means no selection. After removal n-1 means none, n means invalid.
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
typedef struct { bool reset, name, bundle, scan; } FaberIconLink;
FaberIconLink faber_icon_link_v1(bool available,bool changed,bool force,bool active,bool name,bool bundle,bool identifier);
// Results 0 pending, 1 fallback, 2 native, 3 failed. Effects 0 discard, 1 stop, 2 compile, 3 fallback, 4 native.
uint8_t faber_icon_refine_v1(bool current,bool enabled,bool overridden,uint8_t result);
typedef struct { uint8_t platform; int32_t score; } FaberIconCandidate;
FaberIconCandidate faber_icon_candidate_v1(const char *path, uint32_t size);
// --- END document.h ---

// --- BEGIN icon_edit.h ---
typedef struct { size_t slot; uint8_t hidden, moving; } FaberLayerSlot;
typedef struct { size_t count, selected; } FaberLayerResult;
// One spare slot. Operations insert/replace/remove/toggle/move/visible = 1...6.
// Selected == count means none. SIZE_MAX on rejection.
FaberLayerResult faber_icon_edit_v1(FaberLayerSlot *slots, size_t count, size_t selected, uint8_t command, size_t index);
uint8_t faber_icon_background_v1(uint64_t current,uint64_t expected,bool changed,bool texture,bool asset);
uint8_t faber_icon_tray_v1(double scale,double alpha,bool custom,bool available);
// Synchronous staging, asset writes, manifest, publish or recovery move, abort.
bool faber_icon_snapshot_v1(bool live,void *ctx,bool (*run)(void *,uint8_t));
// --- END icon_edit.h ---

// --- BEGIN live.h ---
bool faber_live_frame_v1(bool ok, uint64_t bytes, bool file, bool identity, bool grade);
bool faber_live_finish_v1(uint64_t planned, uint64_t received, uint64_t problems, bool valid);
// 0 abort or initial phase, 1 navigate, 2 act, 3 capture, 4 verify, 5 complete.
uint8_t faber_live_step_v1(uint8_t phase, bool success, bool first);
// op 0 unsupported, 1 equal, 2 different, 3 >=, 4 <=, 5 >, 6 <, 7 contains
typedef struct { size_t start, length; uint8_t op, visual, accessibility; } FaberLiveExpression;
FaberLiveExpression faber_live_expression_v1(const uint8_t *, size_t);
uint8_t faber_live_compare_v1(uint8_t op, bool equal, bool contains, double actual, double expected);
bool faber_live_confirmed_v1(bool identity, bool stable, bool observed, bool matches);
bool faber_wall_hit_v1(uint8_t platform, bool interactive, bool enabled, double width, double height);
bool faber_wall_text_v1(bool truncated, bool title, bool named, bool cjk, double font, double line);
bool faber_wall_cjk_v1(uint32_t scalar);
uint16_t faber_wall_backoff_v1(bool outage, uint64_t attempt);
uint64_t faber_wall_cursor_v1(uint64_t index, uint64_t count, bool after, bool forward);
uint8_t faber_wall_toggle_v1(bool selected, uint64_t count);
bool faber_wall_missing_v1(uint8_t platform, bool implemented, bool available, bool remote);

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
bool faber_wall_clear_error_v1(bool cleared, bool remaining, bool failed);
bool faber_wall_tap_v1(bool direct, bool x, bool y);
uint8_t faber_wall_capability_v1(uint8_t platform, bool implemented, bool available, bool empty, bool remote);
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
uint8_t faber_adapter_probe_status_v1(bool probe, bool fast, bool remote);
uint8_t faber_adapter_profile_status_v1(bool enabled, bool ssh, bool host, bool probe);
bool faber_adapter_profile_config_v1(bool declared, bool ssh, bool enabled);
bool faber_adapter_session_match_v1(bool platform, bool identity, bool host, bool device);
uint8_t faber_adapter_registration_v1(bool platform, bool identity, bool duplicate);
uint8_t faber_adapter_stop_lane_v1(bool owned, bool explicit_id);
uint8_t faber_adapter_stop_result_v1(bool owner, bool ok, bool studio);
bool faber_adapter_stop_target_v1(bool shared, bool identified, bool permitted);
bool faber_adapter_manage_windows_v1(bool windows, bool remote, bool owner);
uint8_t faber_adapter_source_choice_v1(bool bound, bool matches, bool saved, bool exists);
uint8_t faber_adapter_connected_device_v1(bool specified, bool present, bool emulator, bool physical);
bool faber_adapter_device_inventory_v1(bool success, bool header);
uint8_t faber_adapter_simulator_rank_v1(bool family, bool booted);
uint8_t faber_adapter_simulator_start_v1(bool specified, bool known, bool ready);
uint8_t faber_adapter_mac_target_v1(bool remote, bool permitted);
uint8_t faber_adapter_guest_start_v1(bool provisioned, bool running, bool allow_create);
bool faber_adapter_guest_ack_v1(bool success, bool already);
uint8_t faber_adapter_preview_engine_v1(bool blank, bool chromium, bool webkit, bool branded);
uint8_t faber_adapter_mobile_start_v1(bool specified, bool managed, bool present, bool emulator);
uint8_t faber_adapter_boot_capability_v1(bool tool, bool emulator, bool headless);
bool faber_adapter_guest_identity_v1(bool emulator, bool bound, bool matches);
uint8_t faber_adapter_daemon_stop_v1(bool local, bool persistent, bool stored, bool alive);
bool faber_adapter_daemon_confirm_v1(bool ack, bool retired);
uint8_t faber_adapter_live_ax_tier_v1(bool identifier, bool name, bool partial_id, bool partial_name);
uint8_t faber_adapter_input_path_v1(bool targeted, bool typing, bool direct, bool coordinates);
bool faber_adapter_log_header_v1(bool prefix, bool ios, bool dashes);
bool faber_adapter_linux_preview_v1(bool scene, bool theme, bool viewport);
uint8_t faber_adapter_linux_shell_v1(bool native, bool gnome);
bool faber_adapter_linux_identity_v1(bool desktop, bool toolkit, bool process, bool shell);
bool faber_adapter_linux_matches_v1(bool project, bool scene, bool theme, bool size);
uint8_t faber_adapter_flow_evidence_v1(bool verify, bool visual, bool ax);
uint16_t faber_adapter_live_tier_v1(uint8_t tag);
uint16_t faber_adapter_live_order_v1(uint8_t tag);
uint16_t faber_adapter_live_backend_v1(uint8_t tag);
uint16_t faber_adapter_live_family_v1(uint8_t tag);
uint16_t faber_adapter_live_capabilities_v1(uint8_t tag);
uint16_t faber_adapter_live_width_v1(uint8_t tag);
uint16_t faber_adapter_live_height_v1(uint8_t tag);
uint16_t faber_adapter_live_android_v1(uint8_t tag);
uint16_t faber_adapter_live_ax_score_v1(bool identifier, bool name, bool partial_id, bool partial_name, bool visible, bool enabled, uint64_t depth);
const char *faber_adapter_label_v1(uint8_t tag, uint8_t field);
uint8_t faber_adapter_tag_v1(uint8_t kind, FaberWallString value);
uint8_t faber_adapter_daemon_reservation_v1(bool formal, bool remote, bool desktop);
bool faber_adapter_checkpoint_peer_v1(bool same, bool named, bool windows, bool host);
bool faber_adapter_isolated_guest_v1(bool local, bool opted, bool matching);
uint8_t faber_adapter_shutdown_lane_v1(bool mobile, bool windows, bool suspended, bool web);
uint8_t faber_adapter_guest_shutdown_v1(bool remote, bool managed, bool shared);
bool faber_adapter_baseline_v1(bool contrast, bool scale, bool locale);
uint8_t faber_adapter_target_lane_v1(bool linux, bool web, bool valid, bool route);
bool faber_adapter_guest_match_v1(bool present, bool matching, bool suspended);
bool faber_adapter_restore_driver_v1(bool driver, bool bundle, bool browser, bool revision);
bool faber_adapter_effect_proof_v1(bool changed, bool matched, bool gradable, bool consistent);
bool faber_adapter_effect_change_v1(bool route, bool focus, bool inputs, bool nodes);
uint8_t faber_adapter_preview_reply_v1(bool closed, bool engine, bool version, bool geometry);
uint8_t faber_adapter_preview_delta_v1(bool same, bool changed, bool warning);
uint8_t faber_adapter_driver_owner_v1(bool verified, bool exists, bool same);
bool faber_adapter_matrix_ready_v1(bool stable, bool gradable, bool identity, bool route);
uint8_t faber_adapter_bridge_geometry_v1(bool width, bool height, bool positive, bool scale);
bool faber_adapter_driver_context_v1(bool known, bool matching, bool observed, bool ready);
uint16_t faber_adapter_driver_limit_v1(uint8_t tag);
double faber_adapter_driver_scale_v1(double width, double height, uint64_t px, uint64_t py);
bool faber_adapter_manifest_match_v1(bool root, bool saved, bool exact, bool standard);
uint8_t faber_adapter_manifest_bind_v1(bool provided, bool direct, bool same);
uint8_t faber_adapter_effect_status_v1(bool ok, bool studio);
// --- END live.h ---

// --- BEGIN FaberProject.h ---

// Platforms 1 macOS, 2 iOS, 3 Android, 4 Windows, 5 Linux, 6 Harmony, 7 Web.
// Postures 0 absent, 1 desktop, 2 phone, 3 tablet, 4 folded, 5 unfolded, 6 half-open.
uint8_t faber_project_posture_v1(uint8_t platform, uint8_t posture);
uint8_t faber_project_foldable_v1(uint8_t platform, uint8_t posture, uint8_t flow_foldable);
uint8_t faber_project_rank_v1(uint8_t platform);
// Viewport kind 0 desktop, 1 phone, 2 profiled Linux desktop.
uint8_t faber_project_kind_v1(uint8_t platform, uint8_t posture, uint8_t profiled);
uint16_t faber_project_dimension_v1(uint8_t kind, uint8_t height);

// Synchronous postorder visitor. UTF-8 spans are borrowed and can contain NUL.
// 0 null, 1 bool, 2 integer, 3 double, 4 string, 5 array, 6 object, 7 error.
// Collections report child count in integer. Object entries are key/value pairs.
typedef void (*FaberYAMLVisit)(void *, uint8_t, int64_t, double, const uint8_t *, size_t, size_t, size_t);
uint8_t faber_project_parse_v1(const uint8_t *, size_t, void *, FaberYAMLVisit);
uint8_t faber_project_validate_v1(const uint8_t *, size_t, void *, FaberYAMLVisit);
uint8_t faber_project_upgrade_v1(const uint8_t *, size_t, void *, FaberYAMLVisit);
// Bits 0...6 are target IDs minus 1, then Apple marker, Next.js, tokens,
// text probe required. Bits 16...23 contain the route candidate priority.
uint32_t faber_project_probe_v1(const uint8_t *, size_t, const uint8_t *, size_t);
// 0 no executable, 1 build, 2 build with demo controls
uint8_t faber_project_recipe_v1(bool shared, bool build, bool entry, bool demo);
typedef struct { size_t start, size; uint8_t result; } FaberEra;
FaberEra faber_project_era_v1(uint8_t op, const char *text, const char *platform, const char *field, const char *version);
bool faber_era_attention_v1(bool pinned, bool era, bool floor, bool stale);
uint8_t faber_project_desktop_v1(bool linuxTarget,bool profile,bool tool,bool matching);
bool faber_project_command_v1(bool executable,bool invalid,bool blank,bool timed);
uint8_t faber_project_location_v1(bool directory,bool legacy,bool contracts);
bool faber_project_publish_v1(bool matches,bool parsed,bool current);
bool faber_project_pairs_v1(bool gtk,bool adwaita,bool qt,bool kirigami);
uint8_t faber_project_scope_v1(bool web,bool desktop,bool custom,bool manifest);
uint8_t faber_era_source_v1(uint8_t platform,uint8_t desktop,bool mac,bool ios,bool gtk);
bool faber_era_sdk_v1(int64_t minimum,int64_t target,int64_t compile);
bool faber_era_apple_v1(bool shared,bool mac,bool ios);
uint8_t faber_era_range_v1(const char *target,const char *since,const char *until,bool harmony);
const char *faber_project_starter_v1(void);
uint8_t faber_project_manifest_v1(bool loaded,bool missing,bool legacy);
bool faber_project_editable_v1(bool yaml,bool yml,bool exists);
const char *faber_project_toolkit_v1(bool gnome);
uint8_t faber_project_selection_v1(bool web,bool desktop,bool route,bool valid);
// --- END FaberProject.h ---

// --- BEGIN FaberResources.h ---

// Pressure 0 normal, 1 warning, 2 critical. Disk 0 skip, 1 unknown, 2 measured.
// Result 0 admit, 1 critical, 2 heavy limit, 3 RAM, 4 unknown disk, 5 insufficient disk.
uint8_t faber_admission_v1(uint8_t pressure, uint8_t heavy, uint64_t active, uint64_t slots,
                           uint64_t reserved, uint64_t request, uint64_t limit,
                           uint8_t disk, uint64_t available, uint64_t required);
uint8_t faber_evictable_v1(uint8_t pressure, uint8_t background, uint8_t suspended, uint8_t web);
// Signed host priorities are encoded in ascending order with their sign bit flipped.
uint8_t faber_evict_before_v1(uint8_t pressure, uint64_t priority, uint64_t last_use,
                              uint64_t other_priority, uint64_t other_last_use);

uint8_t faber_observation_input_allowed_v1(uint8_t session, uint8_t frame, uint8_t input);
uint8_t faber_host_allowed_v1(uint8_t opt_in);
uint8_t faber_transport_dispatch_v1(uint8_t pending);

// Phase 0 operation succeeded, 1 backend failed, 2 confirmation failed,
// 3 stop receipt. Flag is temporary for launches, stopped for stop receipts.
// Kind is error tag (0..8 preflight, 9+ uncertain), or receipt.ok for stop.
// Returns 0 retain, 1 record running, 2 release, 3 require recovery probe.
uint8_t faber_vm_reservation_v1(uint8_t phase, uint8_t durable, uint8_t flag, uint8_t kind);
typedef struct {uint64_t ram,disk;} FaberGuestCost;
typedef struct {
    bool existing,suspended,heavy,measured,conflict;
    FaberGuestCost host,guest,used,limits;
    uint64_t ceiling,growth,slots;
} FaberBudgetRequest;
typedef struct {
    FaberGuestCost incremental;
    uint64_t usable, required;
    bool heavy;
    uint8_t decision;
    bool conflict,busy_ram,busy_disk;
} FaberBudgetPlan;
FaberGuestCost faber_workload_cost_v1(uint8_t);
FaberGuestCost faber_guest_cost_v1(uint8_t,bool,bool,uint64_t);
bool faber_capacity_fits_v1(uint64_t limit,uint64_t a,uint64_t b,uint64_t c,uint64_t d);
uint8_t faber_capacity_v1(bool ram,bool disk,bool local,uint8_t platform,bool full,bool guest,bool storage);
uint64_t faber_retained_v1(bool holds,uint64_t prior,uint64_t requested);
uint8_t faber_placement_v1(uint8_t platform,bool browser,bool device);
uint8_t faber_memory_source_v1(bool instance,bool record,bool legacy);
uint64_t faber_guest_memory_v1(uint8_t platform,uint64_t bytes,bool defaults);
bool faber_guest_heavy_v1(uint8_t,uint64_t);
uint64_t faber_guest_ceiling_v1(uint64_t);
size_t faber_guest_slots_v1(uint64_t,int64_t);
FaberBudgetPlan faber_budget_plan_v1(FaberBudgetRequest);
uint8_t faber_budget_result_v1(FaberBudgetPlan,bool,uint64_t,uint8_t);

// Resource transactions, guest recovery, checkpoint and canary decisions.
bool faber_resource_resume_claim_v1(bool suspended,bool unchanged,bool generation);
bool faber_resource_lease_fields_v1(bool host,bool guest,bool job,bool lease);
bool faber_resource_foreground_claim_v1(bool exclusive,bool foreground);
bool faber_resource_synchronize_v1(bool held,bool generation);
bool faber_resource_stop_claim_v1(bool same,bool generation,bool held,bool outgoing);
bool faber_resource_stop_owner_v1(bool identity,bool unique);
bool faber_resource_settle_claim_v1(bool host,bool guest,bool identity,bool process);
bool faber_resource_promote_claim_v1(bool queued,bool allowed,bool generation);
bool faber_resource_instance_fields_v1(bool platform,bool configured,bool ram,bool disk);
bool faber_resource_release_fenced_v1(bool released,bool held);
bool faber_resource_repair_match_v1(bool job,bool platform,bool unused);
bool faber_resource_repair_unique_v1(bool target,bool reservation);
bool faber_resource_guest_orphan_v1(bool missing,bool unbound);
bool faber_resource_stop_receipt_v1(bool success,bool stop,bool identity);
bool faber_resource_checkpoint_tag_v1(bool prefix,bool distinct);
bool faber_resource_checkpoint_name_v1(bool valid,bool local);
bool faber_resource_tart_state_v1(bool known,bool consistent);
bool faber_resource_tart_ready_v1(bool matches,bool alive);
bool faber_resource_tart_discard_v1(bool known,bool idle);
bool faber_resource_lima_state_v1(bool guest,bool known);
bool faber_resource_lima_snapshot_v1(bool unique,bool named);
bool faber_resource_canary_ios_v1(bool valid,bool runtime,bool device);
bool faber_resource_canary_pair_v1(bool distinct,bool phone,bool fold,bool runtime);
bool faber_resource_canary_frame_v1(bool source,bool scale,bool raster,bool tree);
bool faber_resource_canary_idle_v1(bool disconnected,bool exited);
bool faber_resource_canary_browser_v1(bool readable,bool absolute,bool executable);
bool faber_resource_canary_boot_v1(bool connected,bool ready);
bool faber_resource_canary_bound_v1(bool mobile,bool matching);
bool faber_resource_canary_child_v1(bool stopped,bool failed);
bool faber_resource_canary_match_v1(bool platform,bool instance,bool isolated);
bool faber_resource_canary_memory_v1(bool browser,bool memory);
bool faber_resource_preflight_queue_v1(bool temporary,bool enqueue);
bool faber_resource_queue_owner_v1(bool requested,bool active);
uint8_t faber_startup_recover_v1(bool pending,bool unchanged,bool exited);
uint8_t faber_startup_projection_v1(bool active,bool replacement,bool warm);
bool faber_startup_prune_v1(bool cached,bool same,bool closed);
bool faber_resource_restore_owner_v1(bool exclusive,bool running);
bool faber_resource_settle_target_v1(bool present,bool unchanged);
bool faber_resource_release_idle_v1(bool verified,bool job_only,bool owns_host);
bool faber_resource_linux_preview_v1(bool managed,bool remote);
bool faber_resource_stop_peer_v1(bool detached,bool native);
bool faber_resource_launch_match_v1(bool platform,bool driver);
uint8_t faber_resource_sync_instance_v1(bool retain,bool release);
uint8_t faber_resource_os_probe_v1(bool exists,bool permission,bool gone);
uint8_t faber_resource_vm_probe_v1(bool gone,bool alive,bool stopped,bool registered);
uint8_t faber_resource_checkpoint_backend_v1(bool mac,bool linux);
uint8_t faber_resource_lima_action_v1(bool resume,bool stopped,bool qemu,bool running);

// Canonical VM stop, pre-launch refusal, and start-failure rollback reducer.
typedef struct {
    uint8_t status;
    bool release_host;
    bool release_legacy_governor;
    bool verified_dead;
    bool detached;
} FaberStopPlan;

typedef struct {
    uint8_t action;
    bool confirmed_not_running;
    bool release_host_if_idle;
    bool prelaunch_refusal;
} FaberStartFailurePlan;

// outcome: 0 = stopped, 1 = detached, 2 = remote_detached, 3 = external_detached, 4 = physical_detached.
FaberStopPlan faber_resource_stop_plan_v1(uint8_t outcome, bool platform_is_web,
                                          bool has_covering_peer, uint64_t match_count,
                                          bool record_is_local);
bool faber_resource_prelaunch_refusal_v1(uint8_t error_domain, int32_t error_code);
FaberStartFailurePlan faber_resource_start_failure_v1(uint8_t rollback_kind,
                                                      uint8_t error_domain,
                                                      int32_t error_code);
// Returns 0 reject state, 1 running, 2 start stopped, 3 missing vmType, 4 requires qemu.
uint8_t faber_resource_lima_reuse_v1(bool is_running, bool is_stopped, bool is_paused,
                                     bool has_vm_type, bool is_qemu,
                                     bool requires_desktop_qemu);
// Returns true when a detach receipt is allowed to release the lease and host charge.
bool faber_resource_detach_refund_v1(bool is_detach, bool is_physical, bool is_remote);
uint8_t faber_resource_checkpoint_verb_v1(bool snapshot,bool suspend,bool resume,bool restore);
uint8_t faber_resource_canary_source_v1(bool mobile,bool browser,bool linux,bool observed);
uint8_t faber_resource_canary_status_v1(bool success,bool incompatible);
uint8_t faber_resource_tart_resume_v1(bool known,bool running,bool suspended);
uint8_t faber_resource_canary_driver_v1(bool mobile,bool candidate,bool installed);
typedef struct {uint8_t process; bool runtime,alive,stopped,registered,running,eligible,fallback;} FaberLeaseProbe;
// 1 alive, 2 unknown (retain), 3 exited.
uint8_t faber_resource_probe_v1(FaberLeaseProbe);
// --- END FaberResources.h ---

// --- BEGIN FaberVisual.h ---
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
// --- END FaberVisual.h ---

// --- BEGIN FaberIcon.h ---
uint64_t faber_icon_canvas_max_v1(void);
uint8_t faber_icon_issues_v1(uint64_t schema, uint8_t name_present, uint64_t targets, uint64_t canvas);
// Platform IDs 1-6: Apple, Android, Windows, Linux, HarmonyOS, Web.
// Styles 0-2: default, freeform, plated.
uint8_t faber_icon_plate_v1(uint8_t platform, uint8_t style);
// Invalid input returns count. Rank is within selected or retained layers.

typedef struct { size_t count, selection, toggle; bool ok; } FaberIconComparePlan;
FaberIconComparePlan faber_icon_compare_v1(uint8_t op, const uint8_t *flags, size_t n,
                                       size_t target, size_t selected, int64_t delta, size_t *out);
intptr_t faber_icon_layer_gap_v1(size_t index, size_t count, int64_t delta);
bool faber_icon_restore_order_v1(const size_t *indices, size_t n, size_t count);
// Operations: probe, backup, install, withdraw, restore. UINT8_MAX signals I/O failure.
// Probe returns source-present + 2 * destination-kind (absent, file, directory).
uint8_t faber_icon_commit_v1(const uint8_t *paths, size_t length, void *context,
                             uint8_t (*perform)(void *, size_t, uint8_t));
size_t faber_icon_app_id_v1(const uint8_t *input, size_t length, uint8_t *output, size_t capacity);

uint8_t faber_icon_authorize_v1(bool fixture, bool picker, uint64_t count, bool busy);
bool faber_icon_fresh_v1(uint64_t previous, uint64_t now);
typedef struct { uint8_t status; bool active; uint8_t appearance, selection; } FaberIconLaunch;
FaberIconLaunch faber_icon_launch_v1(const char *scene, const char *appearance, const char *targets);

typedef struct { uint64_t code, state, target; } FaberIconManifestIssue;
FaberIconManifestIssue faber_icon_manifest_v1(const uint8_t *bytes, size_t length);
bool faber_icon_writable_v1(bool enabled, bool preview, bool blocked);
uint8_t faber_icon_startup_v1(bool project, bool restored);
uint8_t faber_icon_asset_v1(const uint8_t*, size_t, bool safe, bool valid);
typedef void (*FaberIconFieldSink)(void*, uint8_t, const uint8_t*, size_t);
bool faber_icon_fields_v1(uint8_t, const uint8_t*, size_t, void*, FaberIconFieldSink);
bool faber_icon_autosave_v1(bool enabled, bool rendered, bool fixture);
uint8_t faber_icon_starter_v1(bool hasTemplate, bool hasEmblem);
uint8_t faber_icon_preview_source_v1(bool foreground, bool ink, bool rendered);
uint8_t faber_icon_preview_job_v1(uint64_t index);
double faber_icon_preview_value_v1(uint8_t job, bool plated, bool available);
// 0 failure, 1 success without CAR, 2 success with CAR.
uint8_t faber_icon_run_v1(const uint8_t*, size_t, bool, bool, bool, void*, bool (*)(void*,uint8_t));
double faber_icon_clamp_v1(uint8_t kind, double value);
bool faber_icon_valid_v1(uint8_t kind, double value);
bool faber_icon_srgb_v1(const uint8_t*, size_t, double*);
typedef struct {
    uint16_t pixels, scale, legacy, notify;
    const char *label, *filename, *chunk;
} FaberIconRendition;
FaberIconRendition faber_icon_rendition_v1(uint8_t family, size_t index);
double faber_icon_fit_v1(uint8_t kind, double weight, double scale);
bool faber_icon_bg_group_v1(size_t,size_t,bool,bool,bool,double,bool);
bool faber_icon_filename_v1(const uint8_t*,size_t,bool);
uint8_t faber_icon_geometry_v1(double,size_t,double,double);
uint8_t faber_icon_restore_action_v1(bool,bool);
bool faber_icon_render_current_v1(bool,bool,bool);
double faber_icon_color_v1(uint8_t,uint8_t,size_t,double,double);
uint8_t faber_icon_compiler_v1(bool,bool);
double faber_icon_tint_v1(bool);
bool faber_icon_master_v1(bool,bool,bool);
uint8_t faber_icon_mask_name_v1(size_t);
bool faber_icon_prepare_v1(bool, void*, bool(*)(void*,uint8_t));
uint32_t faber_icon_studio_order_v1(uint8_t mask);
uint8_t faber_icon_render_plan_v1(bool,bool,bool,bool,bool);
uint8_t faber_icon_scan_v1(bool,bool);
typedef struct {
    size_t x,y,w,h;
    double fill, overshoot, cx, cy, dx, dy, coverage;
} FaberInkMeasurement;
typedef struct {
    double canvas_w,canvas_h,ink_w,ink_h,dx,dy,scale,overshoot;
    size_t size;
    bool empty,trim,weight,center;
} FaberInkLayout;
typedef struct {
    double x,y,w,h,dx,dy,scale,overshoot,span;
    size_t size;
} FaberInkFrame;
typedef struct { double android,pwa; } FaberInkZones;
FaberInkMeasurement faber_icon_ink_v1(const uint8_t*,size_t,size_t,size_t,uint8_t);
FaberInkFrame faber_icon_place_v1(FaberInkLayout);
bool faber_icon_desktop_warning_v1(bool,bool,uint8_t,uint32_t);
double faber_icon_overshoot_v1(double);
uint8_t faber_icon_alpha_v1(uint8_t,uint8_t,uint8_t);
typedef struct { double x,y,w,h; uint8_t error; } FaberLayerFit;
typedef struct { size_t size; double scale, threshold; uint8_t mode; } FaberTrayPlan;
typedef struct { double x,y,d,halo; } FaberTrayDot;
typedef struct { size_t w,h,target; double threshold,r,g,b; uint8_t mode; } FaberTrayMask;
FaberLayerFit faber_icon_layer_v1(size_t,size_t,int64_t,bool);
FaberTrayPlan faber_icon_tray_plan_v1(bool,uint8_t,size_t,double,double);
FaberTrayDot faber_icon_dot_v1(size_t,size_t);
bool faber_icon_mask_v1(uint8_t*,size_t,FaberTrayMask);
typedef struct {
    double a[4],b[4],c[4],middle,x,y,u,v,radius;
    size_t width,height;
    bool extend;
} FaberPaint;
uint8_t faber_icon_material_steps_v1(uint8_t);
FaberPaint faber_icon_material_v1(uint8_t,uint8_t,size_t);
bool faber_icon_grain_v1(uint8_t,size_t,uint8_t*,size_t);
FaberPaint faber_icon_gradient_v1(size_t,bool,double);
uint8_t faber_icon_tray_asset_v1(bool custom, bool resolve);
uint8_t faber_icon_variant_v1(uint8_t kind, bool available, bool ink);
FaberLayerFit faber_icon_aspect_v1(size_t,size_t,double,double);
bool faber_icon_identifier_v1(const uint8_t*,size_t);
typedef struct { size_t side,len; } FaberICOFrame;
bool faber_icon_ico_dimension_v1(size_t,size_t);
uint8_t faber_icon_ico_count_v1(size_t);
bool faber_icon_ico_v1(const FaberICOFrame*,size_t,uint8_t*,size_t);
typedef struct { double corner,safe,optical,trimmed,tight,margin,side; bool circular; } FaberMaskPlan;
typedef struct { double p,c1,c2,p1x,p1y,c3x,c3y; } FaberSquircle;
typedef struct { double inset,size,offset,blur; } FaberDock;
typedef struct { size_t x,y,w,h; } FaberInkBounds;
FaberMaskPlan faber_icon_platform_v1(uint8_t,double,double);
FaberSquircle faber_icon_squircle_v1(double);
FaberDock faber_icon_dock_v1(size_t,bool);
bool faber_icon_dock_fit_v1(size_t,size_t,size_t,FaberInkBounds,bool);
bool faber_icon_corners_v1(const uint8_t*,size_t,size_t,size_t,FaberInkBounds);
bool faber_icon_visible_v1(bool,bool);
uint8_t faber_icon_treatment_v1(uint8_t,bool);
FaberPaint faber_icon_wash_v1(uint8_t,double,double,double);
typedef struct { double base[3],dx[3],dy[3],sigma; } FaberTexture;
bool faber_icon_texture_v1(const uint8_t*,size_t,size_t,size_t,FaberTexture*);
bool faber_icon_texture_fill_v1(uint8_t*,size_t,size_t,FaberTexture,double);
uint8_t faber_icon_cutout_source_v1(bool,bool,bool);
bool faber_icon_transparent_v1(const uint8_t*,size_t,uint8_t,double);
bool faber_icon_flood_v1(uint8_t*,size_t,size_t,size_t,double,double);
uint8_t faber_icon_discover_v1(const char*,bool);
bool faber_icon_raster_rank_v1(uint64_t,uint64_t,uint64_t,uint64_t);
typedef struct { uint64_t score,pixels; size_t end; uint8_t platform,kind; } FaberDiscoveryEntry;
size_t faber_icon_curate_v1(const FaberDiscoveryEntry*,size_t,const uint8_t*,size_t,size_t*);
uint8_t faber_icon_manifest_size_v1(uint64_t,uint64_t);
uint8_t faber_icon_reserve_v1(bool,bool,bool);
bool faber_icon_bake_v1(double);
typedef struct { size_t size; double scale,radians; } FaberIconRotation;
FaberIconRotation faber_icon_rotation_v1(size_t,size_t,double,double);
size_t faber_icon_unique_v1(const uint8_t*,size_t,const uint8_t*,size_t,uint8_t*,size_t);
typedef struct {
    uint16_t pixels,scale;
    bool opaque;
    const char *label,*prefix,*idiom,*platform;
} FaberAppleSlot;
FaberAppleSlot faber_icon_apple_slot_v1(uint8_t,size_t);
const char *faber_icon_apple_label_v1(uint8_t);
size_t faber_icon_apple_pixels_v1(int64_t,int64_t,int64_t);
uint8_t faber_icon_import_kind_v1(bool,bool,bool);
bool faber_icon_tray_merge_v1(bool,bool,bool);
bool faber_icon_perimeter_v1(const uint8_t*,size_t,size_t,size_t);
typedef struct {
    size_t size;
    double scale;
    bool glass,contact;
    const char *prefix,*ext;
} FaberIconImportPlan;
FaberIconImportPlan faber_icon_import_plan_v1(uint8_t,bool,bool);
// Synchronous drawing operations. The double buffer is borrowed until each callback returns.
// 1..4 save, restore, concat matrix, begin path. 5..12 path primitives and clipping.
// 13..18 begin/end transparency, set brush, solid color, gradient stop, gradient geometry.
typedef void (*FaberSVGDraw)(void*,uint8_t,const double*,size_t);
bool faber_icon_svg_v1(const uint8_t*,size_t,size_t,void*,FaberSVGDraw);
bool faber_icon_relative_v1(const uint8_t*,size_t);
bool faber_icon_svg_admit_v1(const char*,const char*,const char*,const char*,size_t);
typedef struct { uint8_t id[16]; double values[5]; size_t slot; } FaberEditRow;
uint8_t faber_icon_command_v1(FaberEditRow*,size_t,uint8_t,uint64_t,uint8_t,FaberEditRow);
typedef struct FaberIconGenerations FaberIconGenerations;
FaberIconGenerations *faber_icon_generations_v1(void);
void faber_icon_generations_free_v1(FaberIconGenerations*);
uint64_t faber_icon_generation_v1(FaberIconGenerations*,uint8_t);
uint8_t faber_icon_job_v1(const FaberIconGenerations*,uint64_t,uint8_t,bool);
uint8_t faber_icon_completion_v1(const FaberIconGenerations*,uint64_t,bool,bool,uint8_t);
uint8_t faber_icon_init_route_v1(bool,bool,bool);
bool faber_icon_strength_v1(double);
uint8_t faber_icon_manual_v1(bool,bool);
uint8_t faber_icon_direction_v1(bool,double);
uint8_t faber_icon_overflow_kind_v1(uint8_t);

typedef struct {double red,green,blue,alpha,tint;} FaberIconEffects;
FaberIconEffects faber_icon_effects_v1(uint8_t,double,double,double,double,bool);
uint8_t faber_icon_mask_path_v1(uint8_t);
uint8_t faber_icon_bg_source_v1(bool,bool);
uint8_t faber_icon_layer_role_v1(size_t,size_t);
bool faber_icon_admit_layer_v1(bool,bool,bool);
bool faber_icon_audit_input_v1(bool,bool,bool);
bool faber_icon_trim_frame_v1(bool,bool);
bool faber_icon_flag_v1(FaberIconGenerations*,uint8_t,uint8_t);
void faber_icon_mode_v1(FaberIconGenerations*,bool,bool);
double faber_icon_bound_v1(uint8_t,bool);
typedef struct {size_t foreground,reference,tiny,tray,corner; } FaberIconSampling;
FaberIconSampling faber_icon_sampling_v1(void);
typedef struct {const uint8_t *pixels; size_t count;} FaberIconSample;
typedef struct {double coverage,survival,android,pwa,light,dark;} FaberIconAudit;
FaberIconAudit faber_icon_audit_v1(FaberIconSample,FaberIconSample,FaberIconSample,FaberIconSample,FaberIconSample,FaberIconSample,uint8_t);
uint32_t faber_icon_corner_alpha_v1(const uint8_t*,size_t);
typedef struct {
    double scale,x,y,angle,opacity;
    uint8_t kind;
    bool first,second;
} FaberProjectCheck;
// Kinds 0 material, 1 solid, 2 gradient, 3 image, 4 foreground, 5 tray.
// Emits one diagnostic mask for each input, in document order.
bool faber_icon_check_project_v1(const FaberProjectCheck*,size_t,uint8_t*);
uint8_t faber_icon_document_slot_v1(uint8_t,bool,bool);
uint8_t faber_icon_restore_asset_v1(bool,bool);

uint8_t faber_icon_loader_kind_v1(bool,bool,bool,bool);
uint8_t faber_icon_loader_svg_v1(bool,bool,bool);
uint8_t faber_icon_loader_raster_v1(bool,bool,bool,bool);
typedef struct {size_t key; bool tray,safe;} FaberIconAssetRef;
size_t faber_icon_loader_references_v1(const FaberIconAssetRef*,size_t,bool,size_t*);
typedef struct {double x,y,scale,opacity;} FaberIconPose;
FaberIconPose faber_icon_loader_pose_v1(size_t,double,double,bool,double,bool,double);
const char *faber_icon_loader_name_v1(const char*);

// Canonical IconWorkspace mode/recovery state machine & comparison hydration.
typedef struct {
    uint8_t action;
    bool cancel_autosave;
    bool set_standalone_opened;
    bool detach_project;
} FaberWorkspaceResumePlan;

typedef struct {
    bool proceed;
    bool clear_session_issue;
    bool mark_checked_for_autosave;
    bool mark_standalone_opened;
} FaberWorkspaceRecoveryPlan;

typedef struct {
    bool cancel_autosave;
    bool inspect_session_dir;
    bool set_standalone_opened;
    bool reset_blank_canvas;
} FaberWorkspaceStandalonePlan;

FaberWorkspaceResumePlan faber_icon_workspace_resume_v1(bool standalone_opened, bool has_snapshot,
                                                        bool has_session_issue);
FaberWorkspaceStandalonePlan faber_icon_workspace_enter_standalone_v1(bool has_session_directory);
FaberWorkspaceRecoveryPlan faber_icon_workspace_recover_v1(bool has_snapshot);
bool faber_icon_workspace_autosave_gate_v1(bool enabled, bool rendered, bool fixture,
                                           bool has_session_issue, bool is_preview_only);
bool faber_icon_compare_initial_load_v1(bool reload, bool has_comparison_file);
uint8_t faber_icon_compare_hydrate_source_v1(uint8_t row_kind, bool reload,
                                             bool has_cached_matching_image, bool has_url,
                                             bool decoded_image,
                                             bool matches_discovered_project_icon);
uint64_t faber_icon_compare_next_snapshot_number_v1(const uint64_t *existing, size_t count);

// Live file watching & autosave race kernel (`core/icon/src/live_reload.rs`).
typedef struct {
    uint8_t action;
    bool cancel_autosave;
    bool render_preview_only;
    bool clear_error;
    uint8_t error_kind;
} FaberExternalReloadPlan;

typedef struct {
    bool update_last_disk_digest;
    bool clear_local_dirty;
    bool record_self_digest;
} FaberAutosaveOutcomePlan;

FaberExternalReloadPlan faber_icon_external_event_v1(
    bool active_mode_matches,
    bool has_valid_read,
    bool digest_changed_from_disk,
    bool is_self_echo,
    bool has_pending_autosave,
    bool autosave_is_dirty_doc
);

FaberAutosaveOutcomePlan faber_icon_autosave_outcome_v1(
    bool write_ok,
    bool doc_gen_matches_snapshot,
    bool has_external_conflict
);

// Additive composable background texture overlay exports (`core/icon/src/material.rs`).
// Kinds: 1 paper-grain, 2 frosted-ceramic, 3 brushed-titanium, 4 custom-image.
uint8_t faber_icon_texture_validate_v1(uint8_t kind, double intensity, bool has_asset, bool safe_asset);
FaberPaint faber_icon_texture_overlay_v1(uint8_t kind, size_t size, double intensity);
bool faber_icon_texture_cells_v1(uint8_t kind, size_t size, uint64_t seed, uint8_t *out, size_t len);
// --- END FaberIcon.h ---
