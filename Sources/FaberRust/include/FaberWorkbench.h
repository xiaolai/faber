#pragma once
#include <stdint.h>
uint64_t faber_compare_columns_v1(void);
uint64_t faber_posture_count_v1(void);
uint8_t faber_compare_admit_v1(uint64_t count, uint8_t duplicate, uint8_t same_class, uint8_t cross_class);
uint8_t faber_posture_scope_v1(uint8_t platform, uint64_t declared);
uint8_t faber_posture_broadcast_v1(uint8_t scope, uint8_t selected, uint8_t current);

#include <stdbool.h>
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
