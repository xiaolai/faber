#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
typedef struct {
    uint32_t op, width, height, duration;
    double x, y, endX, endY;
    const uint8_t *text;
    size_t length;
} FaberRFBAction;
typedef bool (*FaberRFBPixels)(void *, uint32_t, uint32_t, const uint8_t *);
bool faber_rfb_exchange_v1(int32_t fd, FaberRFBAction action, void *context, FaberRFBPixels pixels);
size_t faber_windows_qemu_v1(const uint8_t *src, size_t len, bool hvf, uint8_t *dst, size_t capacity);
bool faber_windows_qemu_owned_v1(const char *base, const char *command);
bool faber_windows_account_v1(const uint8_t *user, size_t len, bool owner, bool endpoint, bool direct);
