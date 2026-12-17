// Optional, video-only DevEco guest bridge. The system consent dialog is never
// automated. A refused or revoked capture closes the stream immediately.
#include <arpa/inet.h>
#include <errno.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avscreen_capture.h>
#include <native_buffer/native_buffer.h>
#include <native_buffer/buffer_common.h>
#include <window_manager/oh_display_manager.h>

enum { REQUESTED, CAPTURING, STOPPED };
static atomic_int state = REQUESTED;
static atomic_flag writing = ATOMIC_FLAG_INIT;
static uint32_t sequence;
static int32_t width, height;

static void on_state(OH_AVScreenCapture *capture, OH_AVScreenCaptureStateCode code, void *ctx) {
    if (code == OH_SCREEN_CAPTURE_STATE_STARTED) {
        int expected = REQUESTED;
        atomic_compare_exchange_strong(&state, &expected, CAPTURING);
    } else {
        atomic_store(&state, STOPPED);
    }
}

static void on_error(OH_AVScreenCapture *capture, int32_t code, void *ctx) {
    atomic_store(&state, STOPPED);
}

static void send_bytes(const uint8_t *bytes, size_t size) {
    while (size && atomic_load(&state) == CAPTURING) {
        ssize_t n = write(STDOUT_FILENO, bytes, size);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            atomic_store(&state, STOPPED);
            return;
        }
        bytes += n;
        size -= (size_t)n;
    }
}

static void on_frame(OH_AVScreenCapture *capture, OH_AVBuffer *buffer, OH_AVScreenCaptureBufferType type,
                     int64_t timestamp, void *ctx) {
    if (type != OH_SCREEN_CAPTURE_BUFFERTYPE_VIDEO || atomic_load(&state) != CAPTURING ||
        atomic_flag_test_and_set(&writing)) return;
    OH_NativeBuffer *native = OH_AVBuffer_GetNativeBuffer(buffer);
    if (native) {
        OH_NativeBuffer_Config config = {0};
        OH_NativeBuffer_GetConfig(native, &config);
        void *base = NULL;
        if (config.format == NATIVEBUFFER_PIXEL_FMT_RGBA_8888 && config.width == width &&
            config.height == height && config.stride >= width * 4 &&
            OH_NativeBuffer_Map(native, &base) == 0 && base) {
            // FSC1, width, height, monotonically increasing sequence, then packed RGBA.
            const uint32_t header[] = { htonl(0x46534331), htonl(width), htonl(height), htonl(++sequence) };
            send_bytes((const uint8_t *)header, sizeof(header));
            for (int y = 0; y < height && atomic_load(&state) == CAPTURING; y++)
                send_bytes((const uint8_t *)base + (size_t)y * config.stride, (size_t)width * 4);
            OH_NativeBuffer_Unmap(native);
        } else {
            atomic_store(&state, STOPPED);
        }
        OH_NativeBuffer_Unreference(native);
    }
    atomic_flag_clear(&writing);
}

int main(void) {
    signal(SIGPIPE, SIG_IGN);
    if (OH_NativeDisplayManager_GetDefaultDisplayWidth(&width) ||
        OH_NativeDisplayManager_GetDefaultDisplayHeight(&height) ||
        width < 1 || height < 1 || width > 8192 || height > 8192 || width * height > 8388608) return 3;
    OH_AVScreenCapture *capture = OH_AVScreenCapture_Create();
    if (!capture) return 3;
    OH_AVScreenCaptureConfig config = {0};
    config.captureMode = OH_CAPTURE_HOME_SCREEN;
    config.dataType = OH_ORIGINAL_STREAM;
    config.videoInfo.videoCapInfo.videoFrameWidth = width;
    config.videoInfo.videoCapInfo.videoFrameHeight = height;
    config.videoInfo.videoCapInfo.videoSource = OH_VIDEO_SOURCE_SURFACE_RGBA;
    if (OH_AVScreenCapture_SetStateCallback(capture, on_state, NULL) ||
        OH_AVScreenCapture_SetErrorCallback(capture, on_error, NULL) ||
        OH_AVScreenCapture_SetDataCallback(capture, on_frame, NULL) ||
        OH_AVScreenCapture_Init(capture, config) ||
        OH_AVScreenCapture_SetMicrophoneEnabled(capture, false) ||
        OH_AVScreenCapture_StartScreenCapture(capture)) {
        OH_AVScreenCapture_Release(capture);
        return 3;
    }
    int waiting = 0;
    while (atomic_load(&state) != STOPPED) {
        usleep(100000);
        int32_t w = 0, h = 0;
        if ((atomic_load(&state) == REQUESTED && ++waiting > 300) ||
            OH_NativeDisplayManager_GetDefaultDisplayWidth(&w) ||
            OH_NativeDisplayManager_GetDefaultDisplayHeight(&h) || w != width || h != height) break;
    }
    atomic_store(&state, STOPPED);
    OH_AVScreenCapture_StopScreenCapture(capture);
    OH_AVScreenCapture_Release(capture);
    return 0;
}
