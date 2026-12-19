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
