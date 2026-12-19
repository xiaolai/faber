#pragma once
#include <stdbool.h>
#include <stdint.h>
uint32_t faber_design_write_v1(bool closed, bool expired, bool frozen, bool allow_frozen, bool writer, bool identity);
uint32_t faber_design_replay_v1(bool closed, bool expired, bool frozen, bool identity);
bool faber_pin_gate_v1(bool unique, bool visible, bool enabled, bool gradable, bool rules, bool route, bool frame);
uint32_t faber_pin_verdict_v1(bool eligible, bool failed, bool complete);
uint8_t faber_matrix_cell_v1(bool skip, bool missing, bool capture, bool before, bool after, bool blocked, bool fail, bool pass);
uint8_t faber_matrix_summary_v1(bool any, bool capture, bool observed, bool failed, bool complete);
#include <stddef.h>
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
bool faber_provision_linux_isolation_v1(bool placeholder,bool marker,bool mounts,bool agent);
bool faber_provision_origin_v1(bool secure,bool exact,bool suffix);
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
bool faber_provision_vm_required_v1(bool shared,bool gnome,bool kde,bool native);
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
bool faber_observe_ax_continue_v1(bool budget,bool old,bool equal);
bool faber_observe_guest_launch_v1(bool local,bool handle);
bool faber_observe_guest_rollback_v1(bool registered,bool stopped);
uint8_t faber_observe_rgba_frame_v1(bool valid,bool dimensions,bool fresh,bool complete);
uint8_t faber_observe_compressed_frame_v1(bool header,bool oversize,bool complete);
bool faber_observe_wda_url_v1(bool http,bool local,bool clean,bool port);
bool faber_observe_wda_ready_v1(bool ready,bool version);
bool faber_observe_fold_valid_v1(bool viewport,bool ordered,bool size,bool scale);
bool faber_observe_tree_available_v1(bool populated,bool visible,bool children);
bool faber_observe_identity_required_v1(bool mac,bool observe,bool remote,bool enforce);
uint8_t faber_observe_identity_pid_v1(bool multiple,bool valid,bool exact,bool reused);
bool faber_observe_foreground_v1(bool front,bool owner,bool known);
bool faber_observe_scene_sheet_v1(bool required,bool active,bool owner);
uint8_t faber_observe_scene_selection_v1(bool unknown,bool covered,bool exact);
uint8_t faber_observe_scene_verdict_v1(bool missing,bool failure);
bool faber_observe_scene_frame_v1(bool stable,bool unstable);
uint8_t faber_observe_scene_marker_v1(bool route,bool fixture,bool value);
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
uint8_t faber_observe_ax_path_v1(bool reachable,bool matching,bool parent);
uint8_t faber_observe_ax_step_v1(bool root,bool parent,bool included);
uint8_t faber_observe_ax_toggle_v1(bool known,bool toggle);
uint8_t faber_observe_selection_item_v1(bool found,bool duplicate,bool checked,bool off_state);
uint8_t faber_observe_capture_cell_v1(bool allowed,bool themes,bool capacity);
bool faber_observe_capture_status_v1(bool valid,bool visual,bool failed);
uint8_t faber_observe_capture_target_v1(bool all,bool matched);
uint8_t faber_observe_capture_session_v1(bool save,bool created,bool url);
typedef struct {size_t route,theme;} FaberCaptureCell;
intptr_t faber_observe_plan_v1(const uint8_t*,size_t,size_t,FaberCaptureCell*,size_t);
typedef struct {size_t parent; bool matching;} FaberAXLink;
bool faber_observe_path_v1(const FaberAXLink*,size_t,size_t);
