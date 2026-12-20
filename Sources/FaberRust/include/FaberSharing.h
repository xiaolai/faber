#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
uint8_t faber_desktop_v1(uint8_t event, bool bound, bool ready, bool safe);
size_t faber_sharing_url_v1(const uint8_t *host, size_t len, int32_t port, uint8_t *dst, size_t capacity);
typedef struct FaberSharingLease FaberSharingLease;
FaberSharingLease *faber_sharing_begin_v1(int32_t fd);
uint16_t faber_sharing_port_v1(const FaberSharingLease *lease);
void faber_sharing_end_v1(FaberSharingLease *lease);
bool faber_sharing_binding_v1(bool session, bool epoch, size_t owners, bool running, bool same_guest, bool direct);
bool faber_sharing_authenticated_v1(const FaberSharingLease *lease);
