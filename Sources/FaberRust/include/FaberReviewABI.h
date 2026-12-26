#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
// Consolidated umbrella header (5 legacy headers grouped in Wave E).

// --- BEGIN FaberUniversalReview.h ---

// Universal Artifact Reviewer (review.v2) pure Rust C-ABI bridge.
// Anchor scheme tags: 0=invalid, 1=ui, 2=doc.v1, 3=code, 4=asset, 5=score, 6=video, 7=media, 8=ext.
uint32_t faber_anchor_validate_v2(const uint8_t *ptr, size_t len);

// 3-state re-anchor FSM: 0=EXACT, 1=RELOCATED_CANDIDATE, 2=ORPHANED.

// INV_ANCHOR_NO_PHANTOM_SIGNOFF check (returns 1 iff valid human approval for exact revision/anchor).
uint32_t faber_anchor_approval_valid_v2(uint64_t approved_sha, uint64_t current_sha,
                                        uint64_t approved_anchor, uint64_t current_anchor,
                                        uint64_t reanchor_state, uint64_t human_actor);

// INV_ZERO_SILENT_MUTATION routing for review.v2 actions.
uint64_t faber_review_v2_patch_route(uint64_t op, uint64_t blade_has_edit_cap,
                                     uint64_t source_write_requested, uint64_t dry_run,
                                     uint64_t base_sha_flag, uint64_t live_sha_flag,
                                     uint64_t explicit_human_commit);

// Committed CAS candidate must differ from non-zero base SHA-256.
uint64_t faber_review_v2_candidate_distinct(uint64_t base_sha_flag,
                                            uint64_t candidate_sha_flag,
                                            uint64_t committed);

// Magic-byte sniffing & capability lattice gate: packs (magic_tag << 8) | gate_decision.
uint32_t faber_blade_magic_gate_v2(const uint8_t *ptr, size_t len,
                                   uint8_t declared_tier, uint8_t max_tier,
                                   uint8_t sandbox_ok, uint8_t trusted_t2);

// review.v2 op access: 0=local-only, 1=read, 2=write, 255=invalid.
uint8_t faber_review_v2_op_access(uint8_t op_tag);

// Per-blade derived-artifact quota check.
uint32_t faber_review_v2_quota_fits(uint64_t used_bytes, uint64_t new_bytes,
                                    uint64_t max_folder_bytes);

// Additive review_v2_* SQLite statements (never alters review.v1 schema version 1).
const char *faber_review_v2_sql(uint32_t id);
// --- END FaberUniversalReview.h ---

// --- BEGIN FaberEvidence.h ---
bool faber_pin_gate_v1(bool unique, bool visible, bool enabled, bool gradable, bool rules, bool route, bool frame);
uint32_t faber_pin_verdict_v1(bool eligible, bool failed, bool complete);
typedef struct {const uint8_t *data; size_t len;} FaberMatrixText;
// Status codes 0 incomparable, 1 pass, 2 fail, 3 observed, 4 skipped, 5 incomplete.
// Reasons 0 none, 1 missing, 2 explicit, 3 observed, 4 skipped, 5 both, 6 before, 7 after, 8 verdict.
typedef struct {uint8_t status,reason;} FaberMatrixDecision;
typedef struct {size_t total,observed,passed,failed,incomplete;uint8_t verdict;} FaberMatrixCounts;
FaberMatrixDecision faber_matrix_display_v1(FaberMatrixText,bool,bool,bool,bool);
FaberMatrixDecision faber_matrix_assess_v1(bool,FaberMatrixText,FaberMatrixText,bool,uint8_t,bool,bool,bool,bool);
FaberMatrixCounts faber_matrix_count_v1(FaberMatrixCounts,FaberMatrixText,bool,bool,bool,bool,bool);
bool faber_evidence_viewport_v1(int64_t,int64_t,int64_t,int64_t,double);
// Strings in design descriptors and failures are borrowed static UTF-8.
typedef struct {
    const char *group,*stage,*sensitivity,*requirements;
    size_t timeout;
    bool current,enabled,listed,dryRun,readOnly,idempotent,destructive,fast;
} FaberDesignDescriptor;
typedef struct {const char *retry; int32_t code; bool pilot;} FaberDesignFailure;
typedef struct {bool project,operation,writer,session,epoch,generation,revision,owner;} FaberDesignFields;
FaberDesignDescriptor faber_design_descriptor_v1(const char*,const char*);
FaberDesignFailure faber_design_failure_v1(const char*);
bool faber_design_bytes_v1(const uint8_t*,size_t,bool);
int64_t faber_design_constant_v1(uint8_t);
bool faber_design_number_v1(int64_t,uint8_t);
bool faber_design_verified_v1(bool,const char*,bool);
const char* faber_design_protocol_v1(const char*);
uint8_t faber_design_preflight_v1(const char*,FaberDesignFields);
uint8_t faber_design_status_route_v1(bool,bool,bool,bool);
uint8_t faber_design_dispatch_v1(bool,bool,bool,bool,bool,bool);
uint8_t faber_design_frame_source_v1(bool,bool,bool);
bool faber_design_evidence_allowed_v1(bool,bool,bool,bool,bool,bool);
bool faber_design_query_scope_v1(bool,bool);
uint8_t faber_design_job_route_v1(bool,bool,bool,bool);
uint8_t faber_design_result_route_v1(bool,bool,bool);
uint8_t faber_design_submit_v1(bool,bool);
const char *faber_design_next_v1(const char*,bool);
uint8_t faber_design_describe_v1(bool,const char*);
uint8_t faber_design_dry_error_v1(bool,bool,bool);
typedef struct {size_t index; uint8_t action;} FaberProvenanceChoice;
FaberProvenanceChoice faber_design_choose_provenance_v1(const uint8_t*,size_t);

// Guest and package decisions. Boolean facts come from one host snapshot.
uint8_t faber_provision_vm_signal_v1(bool gone,bool live,bool owned,bool same);
uint8_t faber_provision_pid_cleanup_v1(bool missing,bool same);
uint8_t faber_provision_guest_setup_v1(bool checkpoint,bool qemu,bool measured,bool equal);
uint8_t faber_provision_vm_template_v1(bool existing,bool desktop,bool custom);
uint8_t faber_provision_backend_v1(bool tart,bool lima,bool qemu,bool resolve,bool fetch);
bool faber_provision_portable_file_v1(bool regular,bool folder,bool clean);
uint8_t faber_provision_digest_check_v1(bool present,bool valid,bool matches,bool required,bool sidecar);
bool faber_provision_mobile_input_v1(bool stable,bool local,bool valid);
bool faber_provision_android_image_v1(bool version,bool abi,bool tag,bool payload);
bool faber_provision_android_device_v1(bool image,bool abi,bool profile,bool hinge);
bool faber_provision_ios_pin_v1(bool identifier,bool version,bool available);
uint8_t faber_provision_wda_cache_v1(bool plan,bool exists);
bool faber_provision_harmony_candidate_v1(bool image,bool explicit_input,bool checksum);
uint8_t faber_provision_harmony_portal_v1(bool path,bool execute);
bool faber_provision_installation_v1(bool same,bool mobile,bool runtime,bool sdk,bool paths);
uint8_t faber_provision_lan_golden_v1(bool host,bool file,bool digest,bool matches);
uint8_t faber_provision_windows_import_v1(bool symlink,bool intel,bool arch,bool magic);
uint8_t faber_provision_vm_source_v1(bool cache,bool download,bool lan);
uint8_t faber_provision_vm_inventory_v1(bool existing,bool paused,bool running);
void faber_provision_release_v1(char*);
typedef struct {intptr_t cpu,memory,disk;} FaberGuestCapacity;
FaberGuestCapacity faber_provision_capacity_v1(intptr_t,intptr_t,intptr_t,bool);
size_t faber_provision_ram_v1(uint64_t,uint64_t,uint64_t);
int64_t faber_provision_headroom_v1(bool,intptr_t,int64_t,int64_t);
uint8_t faber_provision_desktop_v1(const char*,const char*);
char* faber_provision_render_v1(const char*,const char*,intptr_t);
char* faber_provision_tart_v1(const char*);
uint8_t faber_provision_target_v1(const char*);
bool faber_provision_guest_memory_v1(size_t,bool,bool,uint64_t);
bool faber_provision_microsoft_v1(const char*,uint8_t,bool);
bool faber_provision_windows_name_v1(const char*,uint8_t);
bool faber_provision_http_v1(intptr_t,bool);
bool faber_provision_cached_iso_v1(int64_t,int64_t);
uint8_t faber_provision_harmony_kind_v1(const char*);
bool faber_provision_mobile_text_v1(const uint8_t*,size_t,uint8_t);
bool faber_provision_regular_v1(bool,bool,intptr_t,bool);
bool faber_provision_harmony_api_v1(intptr_t);
bool faber_provision_harmony_less_v1(intptr_t,intptr_t,intptr_t,bool);
char* faber_provision_hvd_v1(const char*);
char *faber_provision_missing_v1(const char*,const char*);

// Guest and package decisions. Boolean facts come from one host snapshot.
uint8_t faber_provision_sim_action_v1(bool present,bool multiple);
uint8_t faber_provision_mobile_device_v1(bool exists,bool execute,bool preferred,bool fallback);
uint8_t faber_provision_runtime_format_v1(bool ios,bool regular,bool directory,bool dmg,bool bundle);
uint8_t faber_provision_harmony_source_v1(bool tools,bool installer,bool provided);
bool faber_provision_harmony_cli_v1(bool supported,bool list,bool start,bool create);
uint8_t faber_provision_harmony_verify_v1(bool app);
uint8_t faber_provision_vm_iso_v1(bool resolve,bool local,bool fetch);
uint8_t faber_provision_vm_qualification_v1(bool tool,bool installed,bool image,bool required);
bool faber_provision_vm_proof_v1(bool success,bool fingerprint);
uint8_t faber_provision_vm_catalog_v1(bool arm,bool windows,bool secure,bool approved);
bool faber_provision_vm_watcher_v1(bool images,bool image,bool checksum);
uint8_t faber_provision_vm_checkpoint_v1(bool checkpoint,bool supported,bool name,bool local);
bool faber_provision_vm_can_start_v1(bool existing,bool running,bool paused);

// Image import and staging. Boolean facts come from one host snapshot.
uint8_t faber_provision_image_kind_v1(bool directory,bool packed,bool raw,bool optical);
uint8_t faber_provision_image_stage_v1(bool install,bool download,bool packed,bool raw,bool execute);
bool faber_provision_image_unattend_v1(bool tpm,bool online,bool account);
bool faber_provision_image_produced_v1(bool execute,bool exists);
uint8_t faber_provision_image_golden_v1(bool link,bool sidecar,bool agrees);
uint8_t faber_provision_image_copy_v1(bool same,bool present);
bool faber_provision_disk_admit_v1(bool equal,bool greater);

// Observation decisions. Boolean facts come from one host snapshot.
bool faber_observe_ax_keep_v1(bool within,bool filter,bool interact);
bool faber_observe_guest_launch_v1(bool local,bool handle);
bool faber_observe_guest_rollback_v1(bool registered,bool stopped);
bool faber_observe_wda_url_v1(bool http,bool local,bool clean,bool port);
bool faber_observe_wda_ready_v1(bool ready,bool version);
bool faber_observe_tree_available_v1(bool populated,bool visible,bool children);
bool faber_observe_identity_required_v1(bool mac,bool observe,bool remote,bool enforce);
uint8_t faber_observe_identity_pid_v1(bool multiple,bool valid,bool exact,bool reused);
bool faber_observe_foreground_v1(bool front,bool owner,bool known);
bool faber_observe_scene_sheet_v1(bool required,bool active,bool owner);
uint8_t faber_observe_scene_selection_v1(bool unknown,bool covered,bool exact);
uint8_t faber_observe_scene_verdict_v1(bool missing,bool failure);
bool faber_observe_scene_frame_v1(bool stable,bool unstable);
uint8_t faber_observe_capture_save_v1(bool studio,bool created,bool url);
bool faber_observe_capture_valid_v1(bool success,bool bytes);
bool faber_observe_capture_origin_v1(bool web,bool http,bool https);
uint8_t faber_observe_scene_occlusion_v1(bool occluded,bool explicit,bool verified,bool clear);
bool faber_observe_scene_snapshot_v1(bool unique,bool present);
bool faber_observe_scene_window_v1(bool owner,bool title);
bool faber_observe_desktop_mac_v1(bool host,bool local);
bool faber_observe_video_live_v1(bool harmony,bool sampled,bool enabled,bool fallback);
uint8_t faber_observe_video_recovery_v1(bool android,bool existing,bool harmony);
uint8_t faber_observe_video_wait_v1(bool frame,bool finished);
bool faber_observe_device_bound_v1(bool local,bool valid,bool matching,bool named);
bool faber_observe_avd_verified_v1(bool matches,bool booted);
bool faber_observe_scene_enforce_v1(bool primary,bool mode);
bool faber_observe_capture_count_v1(bool platform,bool route,bool theme);

typedef struct {uint8_t status; size_t begin,end,searched,width,height; uint32_t serial;} FaberMobilePacket;
FaberMobilePacket faber_observe_packet_v1(const uint8_t*,size_t,uint8_t,uint32_t,size_t);
bool faber_observe_decoded_v1(intptr_t,intptr_t,size_t);
double faber_observe_density_v1(double);
double faber_observe_coord_v1(double,double);
double faber_observe_viewport_v1(double,double,intptr_t,intptr_t);
typedef struct {double x,y,w,h; bool valid;} FaberFoldRect;
FaberFoldRect faber_observe_fold_v1(double,double,double,double,double,double,intptr_t,double);
uint8_t faber_observe_text_v1(const char*,uint8_t);

// Observation decisions. Boolean facts come from one host snapshot.
uint8_t faber_observe_ax_step_v1(bool root,bool parent,bool included);
uint8_t faber_observe_ax_toggle_v1(bool known,bool toggle);
uint8_t faber_observe_selection_item_v1(bool found,bool duplicate,bool checked,bool off_state);
bool faber_observe_capture_status_v1(bool valid,bool visual,bool failed);
uint8_t faber_observe_capture_target_v1(bool all,bool matched);
uint8_t faber_observe_capture_session_v1(bool save,bool created,bool url);
typedef struct {size_t route,theme;} FaberCaptureCell;
intptr_t faber_observe_plan_v1(const uint8_t*,size_t,size_t,FaberCaptureCell*,size_t);
typedef struct {size_t parent; bool matching;} FaberAXLink;
bool faber_observe_path_v1(const FaberAXLink*,size_t,size_t);

// Observation decisions. Boolean facts come from one host snapshot.
bool faber_observe_linux_recipe_v1(bool linux,bool device,bool app,bool target);
bool faber_observe_linux_inputs_v1(bool command,bool simple,bool sources);
bool faber_observe_linux_demo_v1(bool declared,bool known);
bool faber_observe_linux_bound_v1(bool local,bool device,bool instance,bool target);
bool faber_observe_linux_evidence_v1(bool project,bool desktop,bool scene,bool theme);
bool faber_observe_linux_running_v1(bool pid,bool shell,bool native);
bool faber_observe_linux_watch_v1(bool active,bool manifest,bool known,bool matching);
bool faber_observe_pilot_target_v1(bool mac,bool bundle,bool pairs);
bool faber_observe_pilot_config_v1(bool scene,bool name,bool appearance,bool selection);
bool faber_observe_pilot_identity_v1(bool helper,bool bundle,bool pid,bool generation);
bool faber_observe_pilot_binary_v1(bool path,bool hash);
bool faber_observe_pilot_launch_v1(bool local,bool vz,bool bundle);
bool faber_observe_pilot_quit_v1(bool pid,bool bundle,bool matches);
bool faber_observe_input_linux_v1(bool local,bool instance,bool backend,bool clean);
bool faber_observe_input_managed_v1(bool desktop,bool project,bool pid);
bool faber_observe_input_remote_v1(bool matching,bool foreign);
bool faber_observe_input_windows_v1(bool remote,bool transport);
bool faber_observe_input_owner_v1(bool machine,bool pid);
bool faber_observe_sample_geometry_v1(bool size,bool scale,bool source);
bool faber_observe_sample_stable_v1(bool geometry,bool semantic,bool pixels,bool timely);
bool faber_observe_activity_epoch_v1(bool session,bool epoch,bool snapshot,bool platform);
bool faber_observe_activity_binding_v1(bool unique,bool interactive,bool enabled,bool visible);
bool faber_observe_activity_hit_v1(bool bounds,bool hit,bool width,bool height);
bool faber_observe_activity_inside_v1(bool start,bool end);
bool faber_observe_matrix_row_v1(bool unique,bool run,bool fixture,bool viewport);
bool faber_observe_matrix_version_v1(bool browser,bool driver);
bool faber_observe_matrix_capture_v1(bool bundle,bool capture,bool fresh);
bool faber_observe_matrix_product_v1(bool product,bool driver,bool canonical);
bool faber_observe_matrix_target_v1(bool complete,bool declared);
bool faber_observe_matrix_baseline_v1(bool exists,bool passed);
bool faber_observe_matrix_web_origin_v1(bool scheme,bool local);
bool faber_observe_matrix_route_v1(bool route,bool matches);
bool faber_observe_matrix_ready_v1(bool visible,bool marker);
bool faber_observe_input_mac_v1(bool local,bool vz,bool remote,bool runner);
bool faber_observe_sample_finish_v1(bool retry,bool stable,bool expired);
uint8_t faber_observe_matrix_exit_v1(bool rejected,bool pending,bool failure,bool gap);
uint8_t faber_observe_matrix_session_v1(bool missing,bool ambiguous,bool platform,bool desktop);
uint8_t faber_observe_matrix_settings_v1(bool settings,bool fixture,bool seeded,bool ready);
bool faber_observe_matrix_candidate_v1(bool present,bool reused);
double faber_observe_position_v1(double,double,double,bool);
bool faber_observe_duration_v1(uint64_t,uint64_t);
bool faber_observe_near_v1(double,double,double,double);
uint8_t faber_observe_classify_v1(const char*,uint8_t);
typedef struct {bool gap;uint8_t outcome;bool attributed;} FaberMatrixObservation;
FaberMatrixObservation faber_observe_cell_v1(bool,bool,bool,bool);

// Design, review and update decisions. Boolean facts come from one host snapshot.
bool faber_flow_design_record_v1(bool decoded,bool digest,bool operation,bool session);
bool faber_flow_design_frame_v1(bool bytes,bool size,bool positive);
bool faber_flow_design_scope_v1(bool project,bool session);
bool faber_flow_review_path_v1(bool absolute,bool clean,bool flat,bool png);
bool faber_flow_review_lease_v1(bool issue,bool lease);
bool faber_flow_review_match_v1(bool operation,bool output,bool cursor);
bool faber_flow_update_hash_v1(bool supplied,bool equal);
bool faber_flow_update_length_v1(bool positive,bool same);
bool faber_flow_update_target_v1(bool app,bool exists,bool directory);
bool faber_flow_update_candidate_v1(bool present,bool newer);
bool faber_flow_update_validator_v1(bool parsed,bool supplied);
bool faber_flow_update_response_v1(bool present,bool success);
bool faber_flow_update_helper_v1(bool required,bool missing);
bool faber_flow_update_cleanup_v1(bool available,bool pending);
bool faber_flow_update_team_v1(bool valid,bool trimmed);
bool faber_flow_swap_agent_v1(bool stopped,bool plist);
uint8_t faber_flow_design_replay_v1(bool missing,bool conflict,bool unknown,bool valid);
uint8_t faber_flow_design_result_v1(bool job,bool unknown,bool valid);
bool faber_flow_design_count_v1(bool positive,bool counter,bool safe);
bool faber_flow_review_root_v1(bool required,bool allowed);
uint8_t faber_flow_review_capture_v1(bool automatic,bool open,bool path);
bool faber_flow_review_follow_v1(bool automatic,bool following);
uint8_t faber_flow_review_source_v1(bool created,bool authorized,bool exists);
uint8_t faber_flow_review_emit_v1(bool output,bool issue,bool revision);
bool faber_flow_update_archive_check_v1(bool key,bool signature,bool length);
bool faber_flow_update_url_v1(bool secure,bool allowed,bool http);
uint8_t faber_flow_update_retry_v1(bool success,bool remaining);
bool faber_flow_swap_cleanup_v1(bool committed,bool rollback);
uint8_t faber_flow_swap_target_v1(bool swapped,bool backup,bool present);
uint8_t faber_flow_swap_plist_v1(bool modified,bool backup);
uint8_t faber_flow_swap_assets_v1(bool source,bool exists,bool owned);
// --- END FaberEvidence.h ---

// --- BEGIN FaberPolicy.h ---

typedef struct { double x,y,w,h; bool eligible; } FaberLinkBounds;
size_t faber_link_selection_v1(const FaberLinkBounds*,size_t,double,double,double,double,uint8_t*);
bool faber_native_construct_v1(const uint8_t*,size_t,bool,uint8_t);
size_t faber_after_crop_v1(const uint8_t*,size_t,uint8_t*,size_t);
uint8_t faber_update_checks_v1(bool enabled,bool fixture,bool started,bool failure,bool disabled);
uint8_t faber_update_destination_v1(bool enabled,bool busy,bool available,bool download,bool signedPublisher,bool page);
uint8_t faber_construct_fallback_v1(bool apple,bool matched,bool notes);
uint8_t faber_update_manual_v1(bool enabled,bool fixture,bool requested,bool disabled);
uint8_t faber_update_recover_v1(bool snapshot,bool failed,bool logged);
bool faber_frame_reuse_v1(bool board,bool digest,bool image);
typedef struct {
    bool session, selector, norm, xy;
    uint8_t op;
    int64_t width, height;
    uint64_t duration;
    size_t text, key;
    double x, y, end_x, end_y, dx, dy;
} FaberSurfaceInput;
// 0 accepted, 1 invalid surface, 2 invalid operation
uint8_t faber_surface_input_v1(FaberSurfaceInput);
typedef struct {bool present; size_t count; double x,y;} FaberActionPair;
typedef struct {
    uint8_t op;
    bool reference, valid_ref, target, empty_target, text, key, empty_key, duration;
    FaberActionPair norm, xy, end, delta;
} FaberActionShape;
uint8_t faber_action_shape_v1(FaberActionShape);
bool faber_receipt_v1(bool,bool,bool,bool);
bool faber_snapshot_v1(bool,bool,bool,bool);
uint8_t faber_proof_state_v1(bool identity,bool recorded,bool platform,bool digest,bool recognized,bool incompatible);
uint8_t faber_mobile_stamp_v1(uint8_t platform,bool fingerprint,bool mobile,bool cached);
uint8_t faber_proof_status_v1(const uint8_t *status,size_t len);
bool faber_doctor_cache_v1(bool platform,bool identity,bool verified,bool clean,bool complete,bool mirror);
uint8_t faber_doctor_mode_v1(bool candidate,bool pair,bool deep,bool mobile,bool active);
uint8_t faber_doctor_result_v1(bool present,bool complete,bool failed,bool running);
uint8_t faber_doctor_probe_v1(bool required,bool passed,bool failed);
uint8_t faber_doctor_source_v1(bool remote,bool driver,bool linux_guest,bool lima);
uint8_t faber_doctor_lima_v1(bool managed,bool running,bool stopped);
bool faber_pair_inputs_v1(bool sdk,bool host,bool tool,bool agent,bool image,bool paths);
uint8_t faber_pair_rotate_v1(bool current,bool valid,bool skip,bool previous);
bool faber_pair_copy_v1(bool cross,bool ios,bool image,bool plist,bool regular,int64_t size);
bool faber_pair_path_v1(const uint8_t *name,size_t n,const uint8_t *path,size_t p);
bool faber_mobile_owner_v1(size_t count,bool live,bool session,bool local,bool device,bool same);
uint8_t faber_mobile_stop_v1(uint8_t platform,bool identified,bool registered,bool named,bool shared,bool ambiguous);
uint8_t faber_driver_stop_v1(bool passed,bool failed,bool windows,bool pid,bool same,bool gone);
bool faber_canary_identity_v1(bool platform,bool instance,bool isolated);
bool faber_android_serial_v1(const uint8_t *serial,size_t len);
uint8_t faber_stream_publish_v1(bool prior,uint64_t generation,uint64_t seq,uint64_t previous,uint64_t last,bool h264,bool key);
uint8_t faber_stream_buffer_v1(uint64_t generation,uint64_t minimum,size_t count);
uint8_t faber_stream_listener_v1(bool pending,bool bound,bool closed);
uint8_t faber_stream_subscribe_v1(bool named,int64_t rate,bool peer,bool dedicated,bool reuse,size_t count);
bool faber_stream_write_v1(bool writing,bool socket,bool frames);
uint64_t faber_stream_interval_v1(int64_t rate);
uint32_t faber_stream_expiry_v1(void);
uint8_t faber_proof_requirement_v1(bool,bool,bool,bool);
bool faber_remote_guest_v1(bool,bool,bool,bool,bool,bool);
bool faber_mobile_match_v1(bool,bool,bool,bool,bool,bool);
bool faber_log_sequence_v1(uint64_t,uint64_t,uint64_t);
uint8_t faber_action_retry_v1(bool);
bool faber_inspect_request_v1(bool,uint64_t,int64_t);
bool faber_inspect_rect_v1(double,double,double,double);
bool faber_inspect_image_v1(bool,size_t,int64_t,int64_t);
uint8_t faber_inspect_frame_v1(size_t,bool,bool,bool,bool);
bool faber_logs_valid_v1(size_t,uint64_t,uint64_t);
bool faber_inspect_token_v1(const uint8_t*,size_t,bool,bool);
typedef struct {size_t offset,count; uint64_t next,lost;} FaberLogPage;
FaberLogPage faber_log_page_v1(uint64_t,size_t,uint64_t,int64_t);
size_t faber_log_capacity_v1(int64_t);
// Borrowed static storage. Zero length ends the selected operation's list.
typedef struct {const uint8_t *data; size_t len;} FaberProbeName;
FaberProbeName faber_probe_name_v1(uint8_t platform,uint8_t operation,size_t index);
bool faber_native_guest_v1(bool session,bool active,bool identity,bool device,bool host,bool mode);
uint8_t faber_linux_stamp_v1(bool baseline,bool same,bool pending);
uint8_t faber_route_observed_v1(bool clean,bool gradable,bool present,bool matches);
uint8_t faber_route_request_v1(bool explicitRoute,bool launch,bool home,bool single);
uint8_t faber_build_hook_v1(bool build,bool relative,bool inside,bool directory,bool executable,bool timed);
typedef struct {
    uint8_t op,platform;
    bool selector,has_text,has_key;
    uint64_t duration;
    int64_t width,height;
    double scale,x,y,ex,ey;
} FaberMotion;
typedef struct { uint8_t status,op; uint64_t duration; double x,y,ex,ey; } FaberMotionDispatch;
FaberMotionDispatch faber_native_motion_v1(FaberMotion);
uint8_t faber_linux_source_v1(const uint8_t *,size_t,bool,bool,bool);
const char *faber_linux_scene_v1(size_t);
uint8_t faber_linux_refresh_v1(bool changed,bool resumed,bool missing,bool prior);
bool faber_snapshot_nodes_v1(const uint8_t *,size_t,const intptr_t *,size_t);
typedef struct { uint64_t next; uint8_t effect; } FaberLogEffect;
FaberLogEffect faber_log_effect_v1(uint64_t,size_t,size_t,bool,uint64_t);
typedef struct { uint8_t token; bool menu; size_t canvas; } FaberPlatformDefaults;
FaberPlatformDefaults faber_platform_defaults_v1(uint8_t);
const char *faber_token_filename_v1(uint8_t);
bool faber_registry_release_v1(int64_t,bool,int64_t,bool);
bool faber_registry_stack_v1(bool,uint8_t,uint8_t,size_t,size_t,size_t);
typedef struct { uint8_t platform; int64_t canvas; bool exponent; } FaberRegistryIcon;
typedef struct { uint8_t owner,platform; size_t id; } FaberRegistryMask;
bool faber_registry_records_v1(const FaberRegistryIcon *,size_t,const uint8_t *,size_t,const FaberRegistryMask *,size_t);
bool faber_sdk_below_v1(double,double);
bool faber_baseline_year_v1(uint32_t);
typedef struct { uint8_t shape; double exponent,bleed,diameter,corner; } FaberMaskInput;
typedef struct { double x,y; } FaberMaskPoint;
size_t faber_contour_count_v1(uint8_t,int64_t);
bool faber_contour_v1(FaberMaskInput,FaberMaskPoint *,size_t);
uint8_t faber_registry_archive_v1(bool valid,bool bundled,bool exists);
uint8_t faber_registry_binding_v1(bool expected,bool release,bool digest,bool records);
bool faber_registry_artifact_v1(bool stack,bool declared,bool present,bool matching);
bool faber_registry_digest_v1(const uint8_t *,size_t);
uint8_t faber_portable_dispatch_v1(bool design,bool list,bool describe);
bool faber_portable_full_v1(bool cli,bool full,bool has,bool compact);
uint8_t faber_portable_frame_v1(int64_t length,size_t available);
uint8_t faber_portable_query_v1(bool target,bool product,bool operation);
const char *faber_portable_catalog_v1(uint8_t group,size_t index);
const char *faber_portable_product_v1(const char *target);
uint8_t faber_portable_probe_v1(const char *target,const char *product,const char *operation,bool mac,bool daemon,bool guest);
typedef struct { uint8_t status; size_t limit,offset,start,end; } FaberPortablePage;
FaberPortablePage faber_portable_page_v1(bool has_limit,int64_t limit,int64_t offset,size_t total);
uint8_t faber_portable_pack_v1(bool mapping,bool sequence,bool rule,bool named);
const char *faber_portable_platform_v1(const char *);
typedef struct { uint8_t method; bool ok; size_t route; } FaberSmokeEvidence;
bool faber_smoke_trace_v1(const FaberSmokeEvidence *,size_t count,size_t routes,bool web);
bool faber_smoke_confirm_v1(bool owned,bool identity,bool stable,bool verified,bool frame,bool distinct);
uint8_t faber_smoke_observe_v1(bool session,bool epoch,bool platform,bool complete,bool sampled);
bool faber_smoke_digest_v1(const uint8_t *,size_t);
bool faber_finding_v1(bool rule,bool element,int64_t line,bool muted,bool rubric,bool advisory);
typedef struct { double x,y; size_t count; int64_t width,height; bool node,parent,empty_rule,empty_identity,newline; } FaberPinInput;
bool faber_pin_admit_v1(FaberPinInput);
uint8_t faber_pin_match_v1(bool stable,size_t matches,bool reference,bool audit,size_t rules);
uint8_t faber_toggle_v1(const uint8_t *,size_t);
uint8_t faber_session_select_v1(size_t matches,bool explicit_id,bool platform);
uint8_t faber_session_update_v1(bool exact,bool known,bool insert);
uint8_t faber_session_precedence_v1(bool requested,bool existing);
bool faber_session_owner_v1(bool platform,bool identified,bool matching);
uint8_t faber_session_workspace_v1(bool studio,bool requested,bool available,bool same);
bool faber_session_limit_v1(bool port,int64_t value);
const char *faber_log_rule_v1(size_t,bool);
size_t faber_log_prefix_v1(const uint8_t *,size_t,size_t);
bool faber_log_rotate_v1(int64_t,size_t,int64_t);
bool faber_log_keep_v1(uint8_t,uint8_t,double,double);
double faber_log_duration_v1(double,uint8_t);
bool faber_log_before_v1(double,int64_t,double,int64_t);
uint64_t faber_log_window_v1(void);
const char *faber_dom_plan_v1(void);
bool faber_mcp_tool_v1(bool,bool,bool,bool,bool,bool);
uint8_t faber_mcp_dispatch_v1(bool,bool,bool,bool,bool,bool);
uint8_t faber_mcp_set_v1(bool,bool,bool,bool);
uint8_t faber_mcp_scope_v1(bool,bool,bool,bool,bool,bool);
uint8_t faber_named_ready_v1(bool,bool,bool,bool,bool,bool);
uint8_t faber_scene_status_v1(bool,bool,bool,bool,bool);
bool faber_registry_sha256_v1(const uint8_t*,size_t,uint8_t*,size_t);
uint8_t faber_app_call_v1(uint8_t,bool,bool,bool,bool,bool,bool);
uint8_t faber_host_activity_v1(bool,bool);
uint8_t faber_host_reclaim_v1(bool,bool,bool,bool);
uint8_t faber_host_resume_v1(bool,bool,bool);
bool faber_host_victim_v1(bool,bool,bool,bool);
size_t faber_host_slot_limit_v1(int64_t);
uint64_t faber_host_charge_v1(uint64_t,uint64_t,bool);
uint8_t faber_runner_source_v1(bool,bool,bool,bool,bool);
bool faber_runner_enabled_v1(bool,bool,bool,bool);
const char *faber_runner_vm_v1(uint8_t);
bool faber_capture_identity_v1(bool,bool,bool,bool,bool);
uint8_t faber_windows_marker_v1(uint8_t,uint8_t);
bool faber_windows_rule_v1(bool,bool,bool);
bool faber_windows_pin_v1(uint8_t,bool,bool,bool,bool,double,double);
bool faber_pin_measure_v1(const char*,bool,bool,double,double,bool);
bool faber_pin_refresh_v1(bool,bool,bool,bool);
bool faber_audit_choice_v1(bool,bool,bool,bool);
uint8_t faber_audit_capture_v1(bool,bool,bool,bool);
bool faber_audit_region_v1(int64_t,int64_t,int64_t,int64_t);
int64_t faber_audit_limit_v1(int64_t);
bool faber_pin_position_v1(double,double);
char *faber_route_string_v1(uint8_t,const char*,const char*);
void faber_route_free_v1(char*);
bool faber_link_admit_v1(bool,bool,bool,bool);
bool faber_flow_input_v1(uint8_t,bool,bool,bool,bool,bool,bool);
uint8_t faber_route_start_v1(bool,bool,bool);
uint8_t faber_graph_edge_v1(bool,bool,bool);
bool faber_route_valid_v1(uint8_t,const char*);
uint8_t faber_cli_snapshot_v1(bool,bool,bool,bool);
uint8_t faber_cli_target_v1(bool,bool,bool,bool,bool,bool);
bool faber_media_grade_v1(bool,bool,bool,bool);
bool faber_url_proof_v1(bool,bool,bool,bool);
bool faber_media_frame_v1(bool,bool,bool,bool,bool);
uint8_t faber_web_matrix_v1(bool,bool,bool);
double faber_preview_delay_v1(bool,size_t);
bool faber_preview_rate_v1(int64_t);
bool faber_open_viewport_v1(size_t,int64_t,int64_t);
uint8_t faber_pin_option_v1(bool,const char*);
uint8_t faber_inventory_status_v1(bool,bool,bool,bool,bool);
uint8_t faber_act_result_v1(bool,bool,bool,bool,bool);
bool faber_preview_ack_v1(bool,bool,bool,bool);
uint8_t faber_desktop_audit_v1(bool,bool,bool,bool);

// Coarse optical craft evaluator (`core/policy/src/optical_rules.rs` via `core/ffi`).
typedef struct {
    double coverage, survival, android, pwa, light, dark;
} FaberOpticalEvalInput;
typedef struct {
    double min_ink_coverage_16px, min_stroke_survival_18px, max_safe_zone_overflow_ratio, min_contrast_ratio;
    uint8_t warnings;
} FaberOpticalEvalResult;
FaberOpticalEvalResult faber_optical_eval_v2(FaberOpticalEvalInput input);
uint8_t faber_probe_readiness_v1(bool,bool,bool,bool,bool);
uint8_t faber_open_project_v1(bool,bool);
uint8_t faber_capability_start_route_v1(uint8_t platform_id, bool has_runtime_sessions,
                                        bool is_managed_linux_desktop, bool has_linux_preview,
                                        bool has_remote_ssh, bool windows_qemu_provisioned_match);
uint8_t faber_capability_session_route_v1(uint8_t operation, bool then_inspect, uint8_t platform_id,
                                          bool has_runtime_sessions, bool has_live_guest,
                                          bool is_qemu_rfb, bool has_vm_pid, bool linux_console_only,
                                          bool is_managed_linux_desktop, bool has_linux_preview,
                                          bool live_is_remote);
// --- END FaberPolicy.h ---

// --- BEGIN FaberUpdatePolicy.h ---

bool faber_update_version_v1(const uint8_t *raw, size_t len, int64_t output[3]);
bool faber_update_less_v1(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f);
bool faber_update_newer_v1(bool parsed, bool equal, bool higher, bool left, bool right, bool build);
uint8_t faber_update_asset_rank_v1(bool macos, const uint8_t *raw, size_t len);
uint8_t faber_update_feed_v1(bool manifest, bool release, bool draft, bool prerelease);
uint8_t faber_update_start_v1(bool busy, bool discovery, bool manual, bool etag);
uint8_t faber_update_response_v1(bool current, int64_t status, bool available);
uint8_t faber_update_staged_v1(bool expect, bool valid, bool number, bool same, bool installed, bool newer);
bool faber_update_busy_v1(bool fixture, bool installing, bool active);
uint8_t faber_update_archive_v1(bool dmg, bool zip, bool magic);
double faber_update_interval_v1(double seconds);
// --- END FaberUpdatePolicy.h ---

// --- BEGIN FaberConformancePolicy.h ---

uint8_t faber_audit_blocks_v1(uint8_t measured, uint8_t rubric, uint8_t error, uint8_t muted);
uint8_t faber_audit_result_v1(uint8_t skipped, uint8_t blocking);
uint8_t faber_spec_freshness_v1(uint8_t available, uint8_t actool, uint8_t sdk_known, uint8_t below_floor);
uint8_t faber_desktop_verdict_v1(uint64_t findings, uint8_t toolkit);
uint8_t faber_desktop_exit_v1(uint8_t verdict, uint8_t strict);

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
// --- END FaberConformancePolicy.h ---
