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
#include <stdbool.h>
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
uint8_t faber_icon_reopen_v1(bool started, bool exists, bool valid);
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
uint8_t faber_icon_metadata_v1(bool name, bool path);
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
FaberInkZones faber_icon_zones_v1(const uint8_t*,size_t,uint8_t);
double faber_icon_metric_v1(uint8_t,const uint8_t*,size_t,const uint8_t*,size_t);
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
uint8_t faber_icon_gradient_errors_v1(bool,bool,double);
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
double faber_icon_coverage16_v1(double,double);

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
bool faber_icon_loader_label_v1(bool);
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

// Optical craft thresholds & warning mask rules (`core/icon/src/optical_rules.rs`).
// 0 ink, 1 stroke, 2 overflow, 3 contrast. Unknown indices return NaN.
double faber_optical_limit_v1(uint8_t index);
// Bit i corresponds to argument i. Zero contrast denotes an unavailable background.
uint8_t faber_optical_warnings_v1(double coverage, double survival, double android,
                                  double pwa, double light, double dark);
