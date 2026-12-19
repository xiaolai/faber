#pragma once
#include <stdint.h>

// Pressure 0 normal, 1 warning, 2 critical. Disk 0 skip, 1 unknown, 2 measured.
// Result 0 admit, 1 critical, 2 heavy limit, 3 RAM, 4 unknown disk, 5 insufficient disk.
uint8_t faber_admission_v1(uint8_t pressure, uint8_t heavy, uint64_t active, uint64_t slots,
                           uint64_t reserved, uint64_t request, uint64_t limit,
                           uint8_t disk, uint64_t available, uint64_t required);
uint8_t faber_evictable_v1(uint8_t pressure, uint8_t background, uint8_t suspended, uint8_t web);
// Signed host priorities are encoded in ascending order with their sign bit flipped.
uint8_t faber_evict_before_v1(uint8_t pressure, uint64_t priority, uint64_t last_use,
                              uint64_t other_priority, uint64_t other_last_use);

uint8_t faber_observation_input_allowed_v1(uint8_t session, uint8_t frame, uint8_t input);
uint8_t faber_host_allowed_v1(uint8_t opt_in);
uint8_t faber_transport_dispatch_v1(uint8_t pending);

// Phase 0 operation succeeded, 1 backend failed, 2 confirmation failed,
// 3 stop receipt. Flag is temporary for launches, stopped for stop receipts.
// Kind is error tag (0..8 preflight, 9+ uncertain), or receipt.ok for stop.
// Returns 0 retain, 1 record running, 2 release, 3 require recovery probe.
uint8_t faber_vm_reservation_v1(uint8_t phase, uint8_t durable, uint8_t flag, uint8_t kind);
#include <stdbool.h>
#include <stddef.h>
typedef struct {uint64_t ram,disk;} FaberGuestCost;
typedef struct {
    bool existing,suspended,heavy,measured,conflict;
    FaberGuestCost host,guest,used,limits;
    uint64_t ceiling,growth,slots;
} FaberBudgetRequest;
typedef struct {
    FaberGuestCost incremental;
    uint64_t usable, required;
    bool heavy;
    uint8_t decision;
    bool conflict,busy_ram,busy_disk;
} FaberBudgetPlan;
FaberGuestCost faber_workload_cost_v1(uint8_t);
FaberGuestCost faber_guest_cost_v1(uint8_t,bool,bool,uint64_t);
bool faber_capacity_fits_v1(uint64_t limit,uint64_t a,uint64_t b,uint64_t c,uint64_t d);
uint8_t faber_capacity_v1(bool ram,bool disk,bool local,uint8_t platform,bool full,bool guest,bool storage);
uint64_t faber_retained_v1(bool holds,uint64_t prior,uint64_t requested);
uint8_t faber_placement_v1(uint8_t platform,bool browser,bool device);
uint8_t faber_memory_source_v1(bool instance,bool record,bool legacy);
uint64_t faber_guest_memory_v1(uint8_t platform,uint64_t bytes,bool defaults);
bool faber_guest_heavy_v1(uint8_t,uint64_t);
uint64_t faber_guest_ceiling_v1(uint64_t);
size_t faber_guest_slots_v1(uint64_t,int64_t);
FaberBudgetPlan faber_budget_plan_v1(FaberBudgetRequest);
uint8_t faber_budget_result_v1(FaberBudgetPlan,bool,uint64_t,uint8_t);
