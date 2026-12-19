#pragma once
#include <stdint.h>
// 255 invalid. Lease states 0 queued, 1 reserving, 2 running, 3 paused,
// 4 suspended, 5 unverified, 6 reprobe, 7 cancelled, 8 released.
// Probe 0 pending, 1 alive, 2 unknown, 3 exited. Return lease state or 9 to probe.
uint8_t faber_recover_v1(uint8_t state, uint8_t web, uint8_t zero, uint8_t probe, uint8_t cancelled);
// 0 terminal, 1 withdraw queued, 2 persist request
uint8_t faber_cancel_v1(uint8_t state);
// 0 retain, 1 release, 2 cancel, 3 release with host, 4 cancel with host
uint8_t faber_exit_v1(uint8_t verified,uint8_t cancelled,uint8_t release,uint8_t queued,uint8_t occupied);
// Stage 0 waiting, 1 shortage, 2 lost CAS, 3 contended, 4 promoted.
// 0 skip, 1 attempt, 2 fence, 3 discard, 4 admit, 5 admit and fence
uint8_t faber_queue_v1(uint8_t stage,uint8_t foreground,uint8_t blocked,uint8_t cancelled);
// Operation 0 snapshot, 1 restore, 2 suspend, 3 resume. Initial status
// 0 running, 1 suspended, 2 other. Outcome 0 success, 1 failure, 2 uncertain.
// Steps 0 start, 1 disk, 2 invalidate, 3 invoke, 4 suspend, 5 reserve RAM,
// 6 reserve lease, 7 begin resume, 8 confirm launch, 9 finish resume,
// 10 undo ledger, 11 undo lease, 12 undo RAM, 13 done, 14 failed,
// 15 unverified resume, 16 invalid state.
uint8_t faber_checkpoint_step_v1(uint8_t op,uint8_t status,uint8_t completed,uint8_t outcome);

// Active (1), charged (2), foreground (4). Unknown states retain charges.
uint8_t faber_occupancy_v1(uint8_t state);
