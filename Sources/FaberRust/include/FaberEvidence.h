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
