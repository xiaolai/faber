#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
uint8_t faber_parity_lane_v1(uint8_t op);
uint8_t faber_parity_lifecycle_v1(bool image,bool capture);
bool faber_parity_resize_v1(bool url,bool verify,bool same);
bool faber_parity_difference_v1(bool prior,bool changed);
uint8_t faber_parity_frame_source_v1(bool browser,bool known,bool revision,bool bytes,bool digest);
size_t faber_parity_dimension_v1(bool height,size_t requested);
uint8_t faber_parity_group_v1(bool digest,bool warned,bool url,bool aligned,size_t max_count,bool present);
bool faber_parity_control_v1(const uint8_t *tag,size_t len);
bool faber_parity_css_v1(const uint8_t *data,size_t len,const size_t *sizes,size_t count);
enum {
    FABER_PARITY_CLIPPED = 1, FABER_PARITY_RESTORED = 2,
    FABER_PARITY_ABSENT = 3, FABER_PARITY_COMPARE = 4
};
uint32_t faber_parity_hint_v1(bool history, bool prior_clipped, bool clipped,
                              bool missing, bool control, bool same_tag);
bool faber_parity_geometry_v1(double spread);
bool faber_parity_style_v1(double spread);
bool faber_parity_scroll_v1(double distance);
// Operations 0 up, 1 matrix, 2 down, 3 set, 4 inspect, 5 act.
// Stage 0 start, 1 opened, 2 inspected. Results 0 unknown, 1 busy,
// 2 needs inspection, 3 open, 4 inspect, 5 publish, 6 close,
// 7 edit, 8 dispatch, 9 close failed matrix session, 10 abort.
uint8_t faber_parity_web_v1(uint8_t op, bool known, bool busy, bool bound, uint8_t stage, bool failed);
// 0 skip, 1 reject, 2 desktop, 3 explicit viewport.
uint8_t faber_parity_cell_v1(bool selected, bool admitted, bool viewport);
// Actions 0 open, 1 navigate, 2 reload, 3 scroll, 4 capture, 5 close.
// Results 0 perform, 1 reuse, 2 retry open, 3 capture.
uint8_t faber_parity_column_v1(uint8_t action, bool exists, bool closing, bool other, bool problem, bool started, bool resize);
// 0 skip, 1 status, 2 capture.
uint8_t faber_parity_refresh_v1(bool archived, bool working, bool pending, bool attached, bool live, bool pinned);
bool faber_parity_frame_v1(bool ok, bool board, bool revision, bool bytes, bool digest);

// 0 create, 1 replay, 2 busy, 3 conflicting identity, 4 capacity.
uint8_t faber_parity_capacity_v1(uint64_t count, bool verify, bool duplicate, bool unavailable, bool equal);
// Request 0 read/open, 1 close, 2 status, 3 mark, 4 mutate.
// Result 0 busy, 1 independent, 2 closed, 3 archive, 4 closing, 5 missing, 6 dispatch.
uint8_t faber_parity_route_v1(uint8_t action, bool exists, bool closing, bool busy);
// 0 remove, 1 retry close, 2 reset comparison, 3 new revision, 4 unchanged.
uint8_t faber_parity_publish_v1(bool close, bool failed, bool settings, bool columns);
// Input 0 submit, 1 mode, 2 preferences, 3 scroll, 4 join, 5 mutate.
// Result 0 ignore, 1 local, 2 dispatch, 3 attach, 4 queue.
uint8_t faber_parity_intent_v1(uint8_t action, bool attached, bool saved, bool working, bool same, bool permitted);
bool faber_parity_fence_v1(bool current, bool same, bool good, bool ready);
typedef struct { uint64_t generation; bool working, polling, capturing, owned; } FaberParitySession;
FaberParitySession faber_parity_session_v1(FaberParitySession, uint8_t event, uint64_t generation);
typedef struct { uint8_t started; bool closing, busy; } FaberParityBoard;
FaberParityBoard faber_parity_board_v1(FaberParityBoard, uint8_t event, uint8_t mask);

// Facts in order, unused facts false. Boolean results unless specified.
// 0 reuse open ID (same request, has ID), 1 submit draft (available,
// text, working, archived), 2 acknowledge draft (accepted, same operation),
// 3 retry (failed, selected, archived, pending) -> ignore/current/detached,
// 4 closed (ok, conflict, matches, empty, archived),
// 5 focus (archived, was archived, note, attaching, column) -> keep/note/first/default,
// 6 usable receipt (identified, ok, columns), 7 replace address (unchanged, empty),
// 8 marker (browser, board, revision match), 9 close receipt (ok, identified, matches),
// 10 archive (archived, was archived) -> live/saved/newly saved,
// 11 accept list reply (current generation, current request, working).
uint8_t faber_parity_effect_v1(uint8_t event, bool a, bool b, bool c, bool d, bool e);
#include <stddef.h>
uint8_t faber_parity_field_v1(uint8_t op,uint8_t key);
uint8_t faber_parity_navigation_v1(bool navigate,bool address,bool column,bool changes);
bool faber_parity_address_v1(size_t bytes,bool clean,bool scheme,bool host,bool anonymous,bool valid);
typedef struct { int64_t min_width,max_width,min_height,max_height; } FaberParityViewport;
FaberParityViewport faber_parity_bounds_v1(void);
bool faber_parity_viewport_v1(bool has_width,bool has_height,int64_t width,int64_t height);
const char *faber_parity_theme_v1(size_t index);
bool faber_parity_locale_v1(const uint8_t *,size_t);
bool faber_parity_note_v1(size_t,bool blank,bool nul);
bool faber_parity_position_v1(double x,double y,double scroll);
bool faber_parity_available_v1(size_t columns,size_t browsers,size_t frames,bool issues,bool warnings);
uint8_t faber_parity_mark_v1(bool prior,bool same,bool current,bool frame,bool source,size_t notes);
uint8_t faber_parity_peer_v1(bool origin,bool unique,bool same,size_t matches);
bool faber_parity_budget_v1(size_t bytes,size_t maximum);
typedef struct { int64_t width,height,expected_width,expected_height,png_width,png_height; double scroll; bool version,address,budget,verify; } FaberParitySurface;
bool faber_parity_sample_v1(FaberParitySurface);
typedef struct { double x,y,w,h; } FaberParityBox;
size_t faber_parity_hit_v1(const FaberParityBox *,size_t count,double x,double y,int64_t width,int64_t height);
size_t faber_parity_limit_v1(uint8_t kind);
