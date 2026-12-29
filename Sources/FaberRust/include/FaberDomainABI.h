#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
// Consolidated umbrella header (6 legacy headers grouped in Wave E).

// --- BEGIN FaberRFB.h ---
typedef struct {
    uint32_t op, width, height, duration;
    double x, y, endX, endY;
    const uint8_t *text;
    size_t length;
} FaberRFBAction;
// Borrowed RGBX pixels in row-major order. The stride is width * 4 bytes.
// Copy width * height * 4 bytes before returning if the frame must be retained.
typedef bool (*FaberRFBPixels)(void *context, uint32_t width, uint32_t height, const uint8_t *pixels);
// Consumes a verified socket. On Darwin callers must set F_SETNOSIGPIPE first.
bool faber_rfb_exchange_v1(int32_t fd, FaberRFBAction action, void *context, FaberRFBPixels pixels);

// Structured result for external TCP / SSH-tunneled VNC/RFB endpoints (RFB 3.3 / 3.7 / 3.8).
// status: 0=OK, 2=AuthRequired, 3=AuthFailed, 4=UnsupportedAppleDH, 5=UnsupportedVeNCrypt,
//         6=UnsupportedOther, 7=IOError, 8=ProtocolError, 9=InvalidInput.
typedef struct {
    int32_t status;
    uint8_t negotiated_auth;
    uint8_t rfb_minor;
    uint32_t width;
    uint32_t height;
    bool suggest_screen_sharing;
} FaberRFBResult;

FaberRFBResult faber_rfb_tcp_exchange_v1(
    const uint8_t *host, size_t host_len,
    uint16_t port,
    const uint8_t *password, size_t password_len,
    FaberRFBAction action,
    void *context,
    FaberRFBPixels pixels);

FaberRFBResult faber_rfb_tcp_exchange_v2(
    const uint8_t *host, size_t host_len,
    uint16_t port,
    const uint8_t *password, size_t password_len,
    bool allow_loopback,
    FaberRFBAction action,
    void *context,
    FaberRFBPixels pixels);

size_t faber_windows_qemu_v1(const uint8_t *src, size_t len, bool hvf, uint8_t *dst, size_t capacity);
bool faber_windows_qemu_owned_v1(const char *base, const char *command);
bool faber_windows_account_v1(const uint8_t *user, size_t len, bool owner, bool endpoint, bool direct);
// --- END FaberRFB.h ---

// --- BEGIN FaberSharing.h ---
uint8_t faber_desktop_v1(uint8_t event, bool bound, bool ready, bool safe);
size_t faber_sharing_url_v1(const uint8_t *host, size_t len, int32_t port, uint8_t *dst, size_t capacity);
typedef struct FaberSharingLease FaberSharingLease;
FaberSharingLease *faber_sharing_begin_v1(int32_t fd);
uint16_t faber_sharing_port_v1(const FaberSharingLease *lease);
void faber_sharing_end_v1(FaberSharingLease *lease);
bool faber_sharing_binding_v1(bool session, bool epoch, size_t owners, bool running, bool same_guest, bool direct);
bool faber_sharing_authenticated_v1(const FaberSharingLease *lease);
// --- END FaberSharing.h ---

// --- BEGIN FaberWorkbench.h ---
uint64_t faber_compare_columns_v1(void);
uint64_t faber_posture_count_v1(void);
uint8_t faber_compare_admit_v1(uint64_t count, uint8_t duplicate, uint8_t same_class, uint8_t cross_class);
uint8_t faber_posture_scope_v1(uint8_t platform, uint64_t declared);
uint8_t faber_posture_broadcast_v1(uint8_t scope, uint8_t selected, uint8_t current);

// Input, activate, annotate, dismiss, status (0..4). Results: reject,
// send, freeze, save without thawing, thaw, live status, frozen status.
uint8_t faber_console_transition_v1(uint8_t operation, bool bound, bool frozen, bool frame_matches, bool token_matches);
uint8_t faber_editor_v1(uint8_t event, bool current, bool available, bool valid);
bool faber_console_region_v1(double x, double y, double w, double h, uint64_t trimmedNoteBytes);
bool faber_frame_accept_v1(bool held, uint64_t minimum, uint64_t old, uint64_t seq, uint64_t generation, uint64_t next);
uint8_t faber_input_queue_v1(bool current, bool merge, uint64_t count);
bool faber_input_allowed_v1(bool focused, bool interactive, bool browser, bool pin, bool draft, bool held, bool asleep, bool busy, bool applying, bool error, bool offline);
bool faber_input_frame_v1(bool same_session, bool same_hash, uint64_t epoch, uint64_t generation, uint64_t display, uint64_t seq, uint64_t shown, bool size);
uint8_t faber_target_scope_v1(uint8_t scope, bool compare);
uint8_t faber_route_scope_v1(uint64_t targets, uint64_t bound, uint64_t desktops, uint64_t populated);
uint8_t faber_route_selection_v1(bool available, bool explicit, bool same_scope);
bool faber_target_match_v1(bool platform, bool desktop, bool device, bool known_path, bool same_path, bool same_session);
uint8_t faber_primary_target_v1(bool known, bool was_desktop, uint64_t width, bool desktop, uint64_t new_width);
bool faber_linux_viewport_v1(int64_t width, int64_t height);
uint8_t faber_scenario_gate_v1(bool populated, bool declared, bool bound, bool desktop, bool contrast, bool size);
bool faber_target_action_v1(uint8_t op, bool busy, bool session, bool verified, bool web, bool pin);
bool faber_pin_commit_v1(bool applying, bool scene_missing, bool session, bool epoch, bool screen);
bool faber_pin_visible_v1(bool scene_missing, bool target, bool platform, bool screen, bool desktop, bool size, bool appearance);
uint8_t faber_pin_snapshot_v1(uint8_t op, bool a, bool b);
uint8_t faber_board_read_v1(bool current, bool status, bool ok, bool conflict, bool closed, bool archived, bool mark, bool columns, bool same, bool refresh, bool pinned);
uint8_t faber_board_access_v1(bool archived, bool board, bool revision, bool frames, bool working, bool pin, bool review, bool draft, bool same);
uint8_t faber_board_change_v1(bool current, bool own, bool previous, bool same);
uint8_t faber_session_step_v1(bool listed, bool busy, bool same, uint64_t current, uint64_t incoming, bool desktop);
uint8_t faber_session_status_v1(bool media_error, bool refresh_error, bool preserve, bool prior_error, bool asleep, bool sampled, bool extra);
bool faber_session_capability_v1(bool desktop, bool prior, bool verified);
uint8_t faber_session_preview_v1(bool desktop, bool bound, bool applied, bool failed, bool applying, uint64_t frame, uint64_t epoch);
bool faber_session_subscribe_v1(bool bound, bool sleeping, bool stopping);
uint8_t faber_session_inspect_v1(uint8_t stage, bool current, bool matching, bool failed);
uint8_t faber_session_result_v1(bool current, bool received, bool failed, bool media_error, uint64_t epoch, uint64_t incoming);
uint8_t faber_session_matrix_v1(bool sandbox, bool attached, bool current, uint8_t capture, bool formal);
bool faber_session_pin_merge_v1(bool project, bool pending);
uint8_t faber_session_route_v1(bool declared, bool alias_match);
uint8_t faber_session_failure_v1(bool remote, bool uncertain);
bool faber_session_scene_v1(bool populated, bool elevated, bool shifting);
uint8_t faber_sync_next_v1(uint8_t stage, bool live, bool more, bool ready);
uint8_t faber_lifecycle_v1(uint8_t stage, bool live, bool valid, bool ok, bool restart, bool bound);
uint8_t faber_runtime_failure_v1(bool incompatible, bool unavailable, bool desktop, bool known);

typedef struct {
    double x, y, width, height;
} FaberPinRect;
typedef struct {
    FaberPinRect bounds, hit;
    uint64_t reference, parent, row;
    bool interactive, has_hit, hidden;
} FaberPinNode;
typedef struct {
    size_t indices[3], count;
    double gap, nx, ny;
} FaberPinSelection;

typedef struct { double values[6]; } FaberPinTransform;
FaberPinSelection faber_pin_select_v1(const FaberPinNode *nodes, size_t count,
                                     double nx, double ny, double width, double height, FaberPinTransform transform);
bool faber_pin_finding_v1(bool measured, bool matching, bool muted, bool runtime);

bool faber_pin_reply_v1(bool context, bool identity, bool pending, bool present);
uint8_t faber_preview_effect_v1(bool current, bool same, bool scroll, bool previous);
uint8_t faber_rebind_v1(bool changed, bool media);
uint8_t faber_phone_rank_v1(uint64_t platform);
bool faber_remove_column_v1(uint64_t count, bool member);
bool faber_era_match_v1(bool direct, bool apple, uint64_t platform);
uint8_t faber_workspace_mode_v1(bool icon, bool atlas);
uint8_t faber_focus_rank_v1(bool selected, bool frame, bool session);
uint8_t faber_pin_transition_v1(bool resolved, bool human);
size_t faber_pin_plan_v1(const uint8_t *input, size_t len, bool desktop, uint64_t width, uint64_t height, uint8_t *output, size_t capacity);

uint8_t faber_workbench_key_v1(bool blocked, bool key, bool text, bool restricted);
bool faber_workbench_scalar_v1(uint32_t scalar);
typedef struct { uint8_t operation; double x, y; } FaberScrollPlan;
FaberScrollPlan faber_workbench_dispatch_v1(bool current, bool same, bool scroll, bool previous, uint64_t count, double x, double y, double dx, double dy);
bool faber_workbench_reopen_v1(bool local, bool file, bool png, bool replace);
bool faber_workbench_running_v1(bool bound, bool asleep);
uint8_t faber_workbench_resubscribe_v1(bool media, bool same, bool other, bool sampled);
bool faber_workbench_order_v1(bool diff, bool less, bool classes, bool desktop, bool name);
uint64_t faber_workbench_duration_v1(double seconds);
double faber_workbench_pixel_v1(double position, uint64_t size);
bool faber_workbench_tap_v1(double x, double y);
uint8_t faber_workbench_drain_v1(bool failure, bool same, bool current, bool head);
uint8_t faber_workbench_verify_pin_v1(bool context, bool unchanged, bool remote, bool valid);
bool faber_workbench_provision_v1(const uint8_t *data, size_t count);
bool faber_queue_invalidate_v1(bool context, bool held, bool pin);
bool faber_queue_project_v1(uint8_t operation, uint8_t *flags, size_t count);
uint8_t faber_workbench_reset_v1(bool changed, bool media);
bool faber_workbench_summary_v1(uint64_t count);
uint8_t faber_workbench_browser_v1(const uint8_t *data, size_t count);
uint8_t faber_pin_screen_v1(bool applied, bool selected, bool first);
uint8_t faber_pin_save_v1(bool connected, bool session, bool resolved);
uint8_t faber_pin_response_v1(bool context, bool pending, bool identity, bool present, bool selected);
uint8_t faber_workbench_cells_v1(bool existing,bool declared,uint64_t count);
bool faber_workbench_restore_v1(bool saved,bool available);
uint8_t faber_workbench_project_v1(bool targets,bool posture);
typedef struct { const char *fixture, *route, *status; } FaberReviewDefaults;
FaberReviewDefaults faber_workbench_review_defaults_v1(void);
uint8_t faber_app_rank_v1(uint8_t platform, const uint8_t *data, size_t count);
uint8_t faber_workbench_linux_pair_v1(bool gnome, bool kde, bool valid);
uint8_t faber_workbench_viewport_v1(bool chosen, bool current);
bool faber_workbench_option_v1(bool nonempty, bool duplicate);
uint8_t faber_workbench_frame_status_v1(bool applying, bool error, bool failed, bool sampled, bool unverified);
uint8_t faber_workbench_external_v1(bool context, bool epoch, bool applying, bool matched, bool error);
uint8_t faber_workbench_observed_v1(bool route, bool desktop, bool focused);
uint8_t faber_workbench_outcome_v1(bool remote, bool transport, bool ambiguous);
bool faber_pin_verify_remote_v1(bool connected, bool pending);
bool faber_pin_identity_v1(bool project, bool target, bool id, bool screen, bool state);
uint8_t faber_pin_ack_v1(bool context, bool present, bool expected, bool valid);
uint8_t faber_pin_stage_v1(bool resolve, bool present, bool pending, bool connected, bool session);
uint8_t faber_pin_rebase_v1(bool current, bool pending, bool valid, bool resolved, bool verified);
bool faber_pin_projection_v1(bool project, bool filtered, bool same);
bool faber_workbench_sampled_v1(uint64_t platform);
bool faber_workbench_initial_v1(bool explicit_manifest, bool saved, bool available);
typedef struct {
    size_t index;
    uint8_t platform;
    bool phone, selected, frame, session;
} FaberCompareItem;
typedef struct { size_t matched, focus; uint8_t columns; } FaberComparePlan;
FaberComparePlan faber_workbench_compare_v1(FaberCompareItem *items, size_t count, bool phone, bool cross);
uint8_t faber_workbench_change_status_v1(const uint8_t *data, size_t count, bool failed);
uint8_t faber_workbench_sync_reply_v1(bool current, bool ticket, bool failed, bool preserve);
uint8_t faber_workbench_idle_v1(bool asleep, bool frame, bool error);
uint64_t faber_board_delay_v1(bool cancelled, bool current);
uint8_t faber_board_scroll_v1(bool current, bool working, bool pending, bool same);
uint8_t faber_board_release_v1(bool owned, bool attached, bool archived, bool closing, bool refresh);
uint64_t faber_board_width_v1(uint64_t preset);
uint64_t faber_board_height_v1(uint64_t preset);
uint8_t faber_driver_product_v1(bool webkit, bool chromium, bool firefox);
uint8_t faber_driver_step_v1(uint64_t action, bool exists, bool endpoint);
uint8_t faber_driver_capture_v1(uint64_t action, bool verified, bool version, bool same, bool scroll);
bool faber_driver_evidence_v1(bool width, bool height, bool pixels);
uint8_t faber_driver_warning_v1(bool system_theme, bool system_locale, bool scroll, bool aligned);
uint8_t faber_workbench_dismiss_v1(bool draft, bool pin, bool overlay, bool diff);
uint8_t faber_workbench_diff_v1(bool found, bool inline_cell, bool target);
uint8_t faber_workbench_restart_v1(bool present, bool busy, bool session);
uint8_t faber_workbench_draft_v1(bool draft, bool target, bool valid, bool scenario);
uint8_t faber_web_admit_v1(bool web, bool id, bool url, bool viewport);
uint8_t faber_web_join_v1(bool absolute, bool path, bool base);
uint8_t faber_web_selector_v1(bool operation, bool latest, bool direct);
uint8_t faber_web_result_v1(bool expected, bool observed, bool same);
uint8_t faber_web_action_v1(bool point, bool end, bool budget, bool scroll, bool located);
uint8_t faber_web_route_v1(bool fragment, bool path);
uint8_t faber_web_probe_v1(bool driver, bool permission);
uint8_t faber_web_identity_v1(bool preview, bool driver, bool browser, bool bundle);
uint8_t faber_web_revision_v1(bool browser, bool driver, bool browser_match, bool driver_match);
uint8_t faber_web_capability_v1(bool screenshot, bool video, bool dom, bool system);
uint8_t faber_web_desktop_v1(bool capture, bool tree);
uint8_t faber_web_helper_v1(bool busy, bool running, bool known, bool opening, bool closing);
uint8_t faber_web_reply_v1(bool success, bool stale, bool unknown);
bool faber_web_current_v1(bool known, bool epoch, bool generation, bool latest);
bool faber_web_snapshot_v1(bool stable, bool location, bool identity, bool ready, bool geometry);
uint8_t faber_web_resize_v1(bool valid, bool matched, bool attempts);
uint64_t faber_web_outer_v1(uint64_t target, uint64_t inner, uint64_t outer);
uint8_t faber_web_record_v1(bool present, bool matching, bool receipt);
bool faber_web_shape_v1(uint64_t width, uint64_t height, double scale);
bool faber_web_settle_v1(uint64_t frames);
uint8_t faber_web_epoch_v1(uint64_t current, bool supplied);
bool faber_web_epoch_binding_v1(bool present, bool snapshot, bool epoch, bool fresh, bool ready);
bool faber_web_grid_v1(bool selected, bool scenario, bool filtered, bool target);

bool faber_linux_qemu_plan_v1(const char *base, bool supported, bool hvf, char *buffer, size_t capacity);
bool faber_linux_qemu_owned_v1(const char *base, const char *command);
bool faber_auto_inspect_v1(bool qemuRFB, bool boundPID, bool windows, bool linuxConsoleOnly);
bool faber_linux_console_only_v1(bool managed, bool project, bool bundle);

// Canonical Workbench & Runtime Session state machine reducer (`workbench_sm.rs`).
typedef struct {
    bool focus_target;
    bool clear_guest_keys;
    bool clear_hover;
    bool clear_empty_pin_draft;
    bool disable_pin_mode;
} FaberFocusPlan;

typedef struct {
    bool allow;
    uint8_t mode;
    bool clear_pin_ticket_on_defer;
    bool clear_background_awaiting_on_defer;
} FaberTicketPlan;

typedef struct {
    bool clear_diagnostic;
    bool reset_epoch_and_session_meta;
    bool clear_media;
    bool clear_observations;
    bool clear_scene;
    bool clear_settings;
} FaberResetMask;

typedef struct {
    bool detach;
    bool clear_asleep;
    bool set_offline;
} FaberSessionDetachPlan;

uint8_t faber_workbench_focus_target_v1(bool target_exists, bool has_posture);
FaberFocusPlan faber_workbench_focus_frozen_v1(bool user_initiated, bool guest_keys_on_target,
                                               bool hover_on_target, bool draft_on_target,
                                               bool draft_note_empty, bool target_is_focused_after);
uint8_t faber_workbench_annotate_mutex_v1(bool has_console, bool console_busy,
                                          bool console_frozen, bool live_frame_held);
FaberTicketPlan faber_workbench_inspection_ticket_v1(bool target_matched, bool is_applying,
                                                     bool is_pin_request, bool has_active_pin_ticket);
uint8_t faber_workbench_pin_place_v1(bool target_exists, bool console_blocks_input,
                                     bool has_pending_draft, bool daemon_connected,
                                     bool has_session, bool live_frame_held,
                                     bool has_active_pin_ticket);
uint8_t faber_workbench_pin_feedback_v1(bool placed, bool same_context, bool same_focus,
                                        bool pin_mode_enabled, bool has_pending_draft,
                                        bool preview_changed, bool has_last_error);
FaberResetMask faber_workbench_reset_mask_v1(uint8_t reset_bits);
FaberSessionDetachPlan faber_workbench_session_detach_v1(bool session_bound, bool is_busy,
                                                         bool preserve_errors, bool has_last_error);
bool faber_workbench_needs_preview_producer_v1(uint8_t platform_id, bool managed_linux_desktop,
                                               bool remote_linux, bool known_web_product);
uint8_t faber_runtime_discard_start_v1(bool is_web, bool has_w3c_session);
uint8_t faber_runtime_linux_console_owner_v1(bool is_linux, bool is_qemu_rfb,
                                             bool pid_matches, bool instance_matches);

// 13-Surface Matrix & Multi-Simulator Orchestration (`surface.rs`).
typedef struct {
    bool valid;
    uint8_t surface_id;
    uint8_t platform_id;
    uint8_t sim_family;
    uint32_t default_width;
    uint32_t default_height;
    bool is_paired;
    bool supports_crown;
    bool supports_remote_focus;
    bool supports_rfb_direct;
} FaberSurfaceProfile;

uint64_t faber_surface_count_v1(void);
FaberSurfaceProfile faber_surface_profile_v1(uint8_t surface_id);
uint8_t faber_surface_duo_bind_v1(bool primary_valid, bool secondary_valid,
                                  bool distinct, bool both_running);
bool faber_surface_input_kind_v1(uint8_t surface_id, uint8_t op);

// Live Workbench project switching kernel (`core/workbench/src/live_switch.rs`).
uint8_t faber_workbench_switch_v1(
    bool has_valid_manifest,
    uint64_t incoming_seq,
    uint64_t last_applied_seq,
    bool is_self_origin,
    bool can_replace_review
);
// --- END FaberWorkbench.h ---

// --- BEGIN FaberInteraction.h ---

typedef struct {
    uint8_t accepted, stage, next_action;
} FaberRouteStep;

FaberRouteStep faber_route_step_v1(uint8_t surface, uint8_t stage, uint8_t action);
// --- END FaberInteraction.h ---

// --- BEGIN FaberStageMock.h ---

// Coarse-grained C-ABI entrypoint for the proved Rattle T2 `stage_mock` kernel (`#2973`).
// Fail-closed: unknown `op` returns `UINT64_MAX`.

typedef struct {
    uint8_t op;
    uint64_t a0, a1, a2, a3, a4, a5, a6, a7;
} FaberStageMockInput;

uint64_t faber_stage_mock_eval_v1(FaberStageMockInput input);
// --- END FaberStageMock.h ---

// --- BEGIN FaberConnectionMatrix.h ---

// Coarse-grained C-ABI entrypoint for the proved Rattle T2 `connection_matrix` kernel (`#3074`).
// Fail-closed: unknown `op` returns `UINT64_MAX`.

typedef struct {
    uint8_t op;
    uint64_t a0, a1, a2, a3, a4, a5, a6, a7;
} FaberConnectionMatrixInput;

uint64_t faber_connection_matrix_eval_v1(FaberConnectionMatrixInput input);
// --- END FaberConnectionMatrix.h ---
