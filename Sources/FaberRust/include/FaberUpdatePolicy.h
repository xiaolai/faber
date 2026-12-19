#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

bool faber_update_version_v1(const uint8_t *raw, size_t len, int64_t output[3]);
bool faber_update_less_v1(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f);
bool faber_update_newer_v1(bool parsed, bool equal, bool higher, bool left, bool right, bool build);
uint8_t faber_update_asset_rank_v1(bool macos, const uint8_t *raw, size_t len);
uint8_t faber_update_feed_v1(bool manifest, bool release, bool draft, bool prerelease);
uint8_t faber_update_start_v1(bool busy, bool discovery, bool manual, bool etag);
uint8_t faber_update_response_v1(bool current, int64_t status, bool available);
uint8_t faber_update_staged_v1(bool expect, bool valid, bool number, bool same, bool installed, bool newer);
bool faber_update_busy_v1(bool fixture, bool installing, bool active);
uint8_t faber_update_archive_v1(bool dmg, bool zip, bool magic);
double faber_update_interval_v1(double seconds);
