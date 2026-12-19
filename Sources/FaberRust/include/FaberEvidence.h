#pragma once
#include <stdbool.h>
#include <stdint.h>
uint32_t faber_design_write_v1(bool closed, bool expired, bool frozen, bool allow_frozen, bool writer, bool identity);
uint32_t faber_design_replay_v1(bool closed, bool expired, bool frozen, bool identity);
bool faber_pin_gate_v1(bool unique, bool visible, bool enabled, bool gradable, bool rules, bool route, bool frame);
uint32_t faber_pin_verdict_v1(bool eligible, bool failed, bool complete);
uint8_t faber_matrix_cell_v1(bool skip, bool missing, bool capture, bool before, bool after, bool blocked, bool fail, bool pass);
uint8_t faber_matrix_summary_v1(bool any, bool capture, bool observed, bool failed, bool complete);
