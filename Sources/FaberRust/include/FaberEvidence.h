#pragma once
#include <stdbool.h>
#include <stdint.h>
uint32_t faber_design_write_v1(bool closed, bool expired, bool frozen, bool allow_frozen, bool writer, bool identity);
uint32_t faber_design_replay_v1(bool closed, bool expired, bool frozen, bool identity);
bool faber_pin_gate_v1(bool unique, bool visible, bool enabled, bool gradable, bool rules, bool route, bool frame);
uint32_t faber_pin_verdict_v1(bool eligible, bool failed, bool complete);
