#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FaberShmRing FaberShmRing;
typedef struct FaberShmCas FaberShmCas;

typedef struct {
    uint8_t magic[4];
    uint16_t version;
    uint8_t slot_index;
    uint8_t state;
    uint64_t view_epoch;
    uint64_t seek_epoch;
    uint64_t fence_value;
    uint8_t artifact_sha256[32];
    uint64_t payload_offset;
    uint64_t payload_len;
    uint32_t width;
    uint32_t height;
    uint32_t pixel_format;
    uint32_t flags;
    uint64_t timestamp_ns;
} FaberShmSlotSnapshot;

typedef struct {
    uint8_t magic[4];
    uint16_t version;
    uint16_t flags;
    uint64_t view_epoch;
    uint64_t seek_epoch;
    uint64_t payload_len;
    uint8_t artifact_sha256[32];
} FaberShmFbc2Header;

enum {
    FABER_SHM_ERR_NULL = -1,
    FABER_SHM_ERR_IO = -2,
    FABER_SHM_ERR_BOUNDS = -3,
    FABER_SHM_ERR_INVALID = -4,
    FABER_SHM_ERR_PANIC = -5
};

enum {
    FABER_SHM_COMMIT_SWAP_SPARE = 0,
    FABER_SHM_COMMIT_ABORT_STALE_EPOCH = 1,
    FABER_SHM_COMMIT_FALLBACK_TIMEOUT = 2,
    FABER_SHM_COMMIT_INVALID_TOPOLOGY = 3,
    FABER_SHM_COMMIT_DENY_FUTURE_EPOCH = 4
};

enum {
    FABER_SHM_FRAME_REJECT_ZERO_SHA = 0,
    FABER_SHM_FRAME_REJECT_STALE_REVISION = 1,
    FABER_SHM_FRAME_REJECT_STALE_EPOCH = 2,
    FABER_SHM_FRAME_ACCEPT = 3
};

size_t faber_shm_b3t_leaf_bytes_v1(void);

FaberShmRing *faber_shm_ring_create_v1(void);
void faber_shm_ring_destroy_v1(FaberShmRing *ring);
uint64_t faber_shm_ring_advance_seek_v1(FaberShmRing *ring, uint64_t incoming_epoch);
int32_t faber_shm_ring_publish_frame_v1(
    FaberShmRing *ring,
    const uint8_t *sha256,
    uint64_t seek_epoch,
    uint64_t fence_value,
    uint64_t payload_offset,
    uint64_t payload_len,
    uint32_t width,
    uint32_t height,
    uint32_t pixel_format,
    uint32_t flags,
    uint64_t timestamp_ns,
    uint64_t fence_elapsed_us,
    uint64_t fence_timeout_us,
    uint64_t frame_epoch
);
int32_t faber_shm_ring_read_latest_v1(const FaberShmRing *ring, FaberShmSlotSnapshot *out_slot);

FaberShmCas *faber_shm_cas_open_v1(const char *root_path);
void faber_shm_cas_close_v1(FaberShmCas *cas);
int32_t faber_shm_cas_publish_frame_v1(
    const FaberShmCas *cas,
    const uint8_t *bytes,
    size_t len,
    bool write_b3t,
    uint8_t *out_sha256,
    uint8_t *out_dedup
);
int32_t faber_shm_cas_publish_frame_ext_v1(
    const FaberShmCas *cas,
    const uint8_t *bytes,
    size_t len,
    bool write_b3t,
    bool durable,
    uint8_t *out_sha256,
    uint8_t *out_dedup
);
uint64_t faber_shm_cas_default_max_bytes_v1(void);
int32_t faber_shm_cas_pin_v1(const FaberShmCas *cas, const uint8_t *sha256);
int32_t faber_shm_cas_unpin_v1(const FaberShmCas *cas, const uint8_t *sha256);
int32_t faber_shm_cas_prune_v1(
    const FaberShmCas *cas,
    uint64_t max_bytes,
    uint64_t *out_reclaimed_bytes
);
int32_t faber_shm_cas_prune_protected_v1(
    const FaberShmCas *cas,
    uint64_t max_bytes,
    const uint8_t *protected_shas,
    size_t protected_count,
    uint64_t *out_reclaimed_bytes
);
int32_t faber_shm_cas_read_range_v1(
    const FaberShmCas *cas,
    const uint8_t *sha256,
    uint64_t offset,
    uint64_t len,
    uint8_t *out_buf
);
int32_t faber_shm_cas_verify_leaf_v1(
    const FaberShmCas *cas,
    const uint8_t *sha256,
    uint64_t leaf_index,
    const uint8_t *leaf_bytes,
    size_t leaf_len
);

int32_t faber_shm_fbc2_encode_v1(
    const uint8_t *sha256,
    uint64_t view_epoch,
    uint64_t seek_epoch,
    uint64_t payload_len,
    uint16_t flags,
    uint8_t *out_bytes
);
int32_t faber_shm_fbc2_decode_v1(
    const uint8_t *bytes,
    size_t len,
    FaberShmFbc2Header *out_header
);
int32_t faber_shm_fbc2_validate_v1(
    const FaberShmFbc2Header *header,
    const uint8_t *expected_sha256,
    uint64_t live_view_epoch
);

#ifdef __cplusplus
}
#endif
