#pragma once
#include <stdint.h>

uint8_t faber_audit_blocks_v1(uint8_t measured, uint8_t rubric, uint8_t error, uint8_t muted);
uint8_t faber_audit_result_v1(uint8_t skipped, uint8_t blocking);
uint8_t faber_spec_freshness_v1(uint8_t available, uint8_t actool, uint8_t sdk_known, uint8_t below_floor);
uint8_t faber_desktop_verdict_v1(uint64_t findings, uint8_t toolkit);
uint8_t faber_desktop_exit_v1(uint8_t verdict, uint8_t strict);
