#pragma once
#include <stdint.h>

// 0 ink, 1 stroke, 2 overflow, 3 contrast. Unknown indices return NaN.
double faber_optical_limit_v1(uint8_t index);
// Bit i corresponds to argument i. Zero contrast denotes an unavailable background.
uint8_t faber_optical_warnings_v1(double coverage, double survival, double android,
                                  double pwa, double light, double dark);

#include <stddef.h>
#include <stdbool.h>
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
uint8_t faber_proof_path_v1(uint8_t operation,bool linux_guest);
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
uint64_t faber_log_advance_v1(uint64_t,uint64_t);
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
