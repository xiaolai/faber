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
