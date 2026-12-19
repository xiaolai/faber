#pragma once
#include <stdint.h>

typedef struct {
    uint8_t accepted, stage, next_action;
} FaberRouteStep;

FaberRouteStep faber_route_step_v1(uint8_t surface, uint8_t stage, uint8_t action);
