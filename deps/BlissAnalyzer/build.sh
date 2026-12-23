#!/usr/bin/env bash
set -euo pipefail

# Builds libbliss_jni.so for all four Android ABIs into
# ../../app/src/main/jniLibs/<abi>/ using cargo-ndk.
#
# Prerequisites:
#   - cargo, cargo-ndk and the rustup targets:
#       rustup target add aarch64-linux-android armv7-linux-androideabi i686-linux-android x86_64-linux-android
#   - An Android NDK, reachable via ANDROID_HOME (or ANDROID_SDK_ROOT), or
#     explicitly via ANDROID_NDK_HOME.
#
# Usage: ./build.sh

cd "$(dirname "$0")"

# Resolve the Android SDK from the environment, local.properties, or the default location.
if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
    sdk_dir="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
    if [[ -z "$sdk_dir" && -f ../../local.properties ]]; then
        sdk_dir=$(sed -n 's/^sdk\.dir=//p' ../../local.properties | tail -n 1)
    fi
    if [[ -z "$sdk_dir" && -d "$HOME/Android/Sdk" ]]; then
        sdk_dir="$HOME/Android/Sdk"
    fi
    if [[ -n "$sdk_dir" && -d "$sdk_dir/ndk" ]]; then
        export ANDROID_NDK_HOME=$(
            find "$sdk_dir/ndk" -maxdepth 1 -mindepth 1 -type d 2>/dev/null |
                sort -V |
                tail -n 1 || true
        )
    fi
fi

if [[ -z "${ANDROID_NDK_HOME:-}" || ! -d "${ANDROID_NDK_HOME}" ]]; then
    echo "error: Android NDK not found." >&2
    echo "Install an NDK or set ANDROID_NDK_HOME to its root directory (e.g. $HOME/Android/Sdk/ndk/r27c)." >&2
    exit 1
fi
echo "Using Android NDK: ${ANDROID_NDK_HOME}"

export RUSTFLAGS="${RUSTFLAGS:-} -C target-cpu=generic -C link-arg=-Wl,-z,max-page-size=16384"

cargo ndk \
    -t arm64-v8a \
    -t armeabi-v7a \
    -t x86 \
    -t x86_64 \
    -o ../../app/src/main/jniLibs \
    build --release