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

// Resource transactions, guest recovery, checkpoint and canary decisions.
bool faber_resource_resume_claim_v1(bool suspended,bool unchanged,bool generation);
bool faber_resource_lease_fields_v1(bool host,bool guest,bool job,bool lease);
bool faber_resource_foreground_claim_v1(bool exclusive,bool foreground);
bool faber_resource_synchronize_v1(bool held,bool generation);
bool faber_resource_stop_claim_v1(bool same,bool generation,bool held,bool outgoing);
bool faber_resource_stop_owner_v1(bool identity,bool unique);
bool faber_resource_settle_claim_v1(bool host,bool guest,bool identity,bool process);
bool faber_resource_promote_claim_v1(bool queued,bool allowed,bool generation);
bool faber_resource_instance_fields_v1(bool platform,bool configured,bool ram,bool disk);
bool faber_resource_release_fenced_v1(bool released,bool held);
bool faber_resource_repair_match_v1(bool job,bool platform,bool unused);
bool faber_resource_repair_unique_v1(bool target,bool reservation);
bool faber_resource_guest_orphan_v1(bool missing,bool unbound);
bool faber_resource_stop_receipt_v1(bool success,bool stop,bool identity);
bool faber_resource_checkpoint_tag_v1(bool prefix,bool distinct);
bool faber_resource_checkpoint_name_v1(bool valid,bool local);
bool faber_resource_tart_state_v1(bool known,bool consistent);
bool faber_resource_tart_ready_v1(bool matches,bool alive);
bool faber_resource_tart_discard_v1(bool known,bool idle);
bool faber_resource_lima_state_v1(bool guest,bool known);
bool faber_resource_lima_snapshot_v1(bool unique,bool named);
bool faber_resource_canary_ios_v1(bool valid,bool runtime,bool device);
bool faber_resource_canary_pair_v1(bool distinct,bool phone,bool fold,bool runtime);
bool faber_resource_canary_frame_v1(bool source,bool scale,bool raster,bool tree);
bool faber_resource_canary_idle_v1(bool disconnected,bool exited);
bool faber_resource_canary_browser_v1(bool readable,bool absolute,bool executable);
bool faber_resource_canary_boot_v1(bool connected,bool ready);
bool faber_resource_canary_bound_v1(bool mobile,bool matching);
bool faber_resource_canary_child_v1(bool stopped,bool failed);
bool faber_resource_canary_match_v1(bool platform,bool instance,bool isolated);
bool faber_resource_canary_memory_v1(bool browser,bool memory);
bool faber_resource_preflight_queue_v1(bool temporary,bool enqueue);
bool faber_resource_queue_owner_v1(bool requested,bool active);
uint8_t faber_startup_recover_v1(bool pending,bool unchanged,bool exited);
uint8_t faber_startup_projection_v1(bool active,bool replacement,bool warm);
bool faber_startup_prune_v1(bool cached,bool same,bool closed);
bool faber_resource_restore_owner_v1(bool exclusive,bool running);
bool faber_resource_settle_target_v1(bool present,bool unchanged);
bool faber_resource_release_idle_v1(bool verified,bool job_only,bool owns_host);
bool faber_resource_linux_preview_v1(bool managed,bool remote);
bool faber_resource_stop_peer_v1(bool detached,bool native);
bool faber_resource_launch_match_v1(bool platform,bool driver);
uint8_t faber_resource_sync_instance_v1(bool retain,bool release);
uint8_t faber_resource_os_probe_v1(bool exists,bool permission,bool gone);
uint8_t faber_resource_vm_probe_v1(bool gone,bool alive,bool stopped,bool registered);
uint8_t faber_resource_checkpoint_backend_v1(bool mac,bool linux);
uint8_t faber_resource_lima_action_v1(bool resume,bool stopped,bool qemu,bool running);

// Canonical VM stop, pre-launch refusal, and start-failure rollback reducer.
typedef struct {
    uint8_t status;
    bool release_host;
    bool release_legacy_governor;
    bool verified_dead;
    bool detached;
} FaberStopPlan;

typedef struct {
    uint8_t action;
    bool confirmed_not_running;
    bool release_host_if_idle;
    bool prelaunch_refusal;
} FaberStartFailurePlan;

// outcome: 0 = stopped, 1 = detached, 2 = remote_detached, 3 = external_detached, 4 = physical_detached.
FaberStopPlan faber_resource_stop_plan_v1(uint8_t outcome, bool platform_is_web,
                                          bool has_covering_peer, uint64_t match_count,
                                          bool record_is_local);
bool faber_resource_prelaunch_refusal_v1(uint8_t error_domain, int32_t error_code);
FaberStartFailurePlan faber_resource_start_failure_v1(uint8_t rollback_kind,
                                                      uint8_t error_domain,
                                                      int32_t error_code);
// Returns 0 reject state, 1 running, 2 start stopped, 3 missing vmType, 4 requires qemu.
uint8_t faber_resource_lima_reuse_v1(bool is_running, bool is_stopped, bool is_paused,
                                     bool has_vm_type, bool is_qemu,
                                     bool requires_desktop_qemu);
// Returns true when a detach receipt is allowed to release the lease and host charge.
bool faber_resource_detach_refund_v1(bool is_detach, bool is_physical, bool is_remote);
uint8_t faber_resource_checkpoint_verb_v1(bool snapshot,bool suspend,bool resume,bool restore);
uint8_t faber_resource_canary_source_v1(bool mobile,bool browser,bool linux,bool observed);
uint8_t faber_resource_canary_status_v1(bool success,bool incompatible);
uint8_t faber_resource_tart_resume_v1(bool known,bool running,bool suspended);
uint8_t faber_resource_canary_driver_v1(bool mobile,bool candidate,bool installed);
typedef struct {uint8_t process; bool runtime,alive,stopped,registered,running,eligible,fallback;} FaberLeaseProbe;
// 1 alive, 2 unknown (retain), 3 exited.
uint8_t faber_resource_probe_v1(FaberLeaseProbe);
