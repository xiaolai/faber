#!/bin/sh
set -eu
sdk="${OHOS_NATIVE_SDK:-/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native}"
output="${1:-faber-oh-capture}"
"$sdk/llvm/bin/clang" --target=aarch64-linux-ohos --sysroot="$sdk/sysroot" -std=c11 -D_DEFAULT_SOURCE -O2 \
    -Wall -Werror "$(dirname "$0")/main.c" -o "$output" \
    -lnative_avscreen_capture -lnative_media_core -lnative_display_manager -lnative_buffer
