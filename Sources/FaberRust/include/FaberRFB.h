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
// Borrowed RGBX pixels in row-major order. The stride is width * 4 bytes.
// Copy width * height * 4 bytes before returning if the frame must be retained.
typedef bool (*FaberRFBPixels)(void *context, uint32_t width, uint32_t height, const uint8_t *pixels);
// Consumes a verified socket. On Darwin callers must set F_SETNOSIGPIPE first.
bool faber_rfb_exchange_v1(int32_t fd, FaberRFBAction action, void *context, FaberRFBPixels pixels);

// Structured result for external TCP / SSH-tunneled VNC/RFB endpoints (RFB 3.3 / 3.7 / 3.8).
// status: 0=OK, 2=AuthRequired, 3=AuthFailed, 4=UnsupportedAppleDH, 5=UnsupportedVeNCrypt,
//         6=UnsupportedOther, 7=IOError, 8=ProtocolError, 9=InvalidInput.
typedef struct {
    int32_t status;
    uint8_t negotiated_auth;
    uint8_t rfb_minor;
    uint32_t width;
    uint32_t height;
    bool suggest_screen_sharing;
} FaberRFBResult;

FaberRFBResult faber_rfb_tcp_exchange_v1(
    const uint8_t *host, size_t host_len,
    uint16_t port,
    const uint8_t *password, size_t password_len,
    FaberRFBAction action,
    void *context,
    FaberRFBPixels pixels);

size_t faber_windows_qemu_v1(const uint8_t *src, size_t len, bool hvf, uint8_t *dst, size_t capacity);
bool faber_windows_qemu_owned_v1(const char *base, const char *command);
bool faber_windows_account_v1(const uint8_t *user, size_t len, bool owner, bool endpoint, bool direct);
