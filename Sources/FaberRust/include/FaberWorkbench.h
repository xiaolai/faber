#pragma once
#include <stdint.h>
uint64_t faber_compare_columns_v1(void);
uint64_t faber_posture_count_v1(void);
uint8_t faber_compare_admit_v1(uint64_t count, uint8_t duplicate, uint8_t same_class, uint8_t cross_class);
uint8_t faber_posture_scope_v1(uint8_t platform, uint64_t declared);
uint8_t faber_posture_broadcast_v1(uint8_t scope, uint8_t selected, uint8_t current);
