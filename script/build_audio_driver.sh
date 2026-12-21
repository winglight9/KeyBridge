#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Build and package only. This script never installs or restarts the audio server.
set -euo pipefail
KEYBRIDGE_AUDIO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KEYBRIDGE_AUDIO_OUT="${KEYBRIDGE_AUDIO_OUT:-$KEYBRIDGE_AUDIO_ROOT/outputs/audio-driver}"
KEYBRIDGE_AUDIO_STAGE="$KEYBRIDGE_AUDIO_OUT/package-root"
KEYBRIDGE_AUDIO_BUNDLE="$KEYBRIDGE_AUDIO_STAGE/Library/Audio/Plug-Ins/HAL/KeyBridgeMicrophone.driver"
KEYBRIDGE_AUDIO_SDK="$(xcrun --sdk macosx --show-sdk-path)"
KEYBRIDGE_AUDIO_ARCHS="${KEYBRIDGE_AUDIO_ARCHS:-arm64 x86_64}"
KEYBRIDGE_AUDIO_ARCH_FLAGS=()
for arch in $KEYBRIDGE_AUDIO_ARCHS; do
  KEYBRIDGE_AUDIO_ARCH_FLAGS+=(-arch "$arch")
done
# Clean only this script's private payload staging area.
rm -rf "$KEYBRIDGE_AUDIO_STAGE"
mkdir -p "$KEYBRIDGE_AUDIO_BUNDLE/Contents/MacOS" "$KEYBRIDGE_AUDIO_BUNDLE/Contents/Resources"
cp "$KEYBRIDGE_AUDIO_ROOT/AudioDriver/Resources/Info.plist" "$KEYBRIDGE_AUDIO_BUNDLE/Contents/Info.plist"
cp -R "$KEYBRIDGE_AUDIO_ROOT/AudioDriver/Resources/en.lproj" "$KEYBRIDGE_AUDIO_ROOT/AudioDriver/Resources/zh-Hans.lproj" "$KEYBRIDGE_AUDIO_BUNDLE/Contents/Resources/"
xcrun --sdk macosx clang -std=c11 "${KEYBRIDGE_AUDIO_ARCH_FLAGS[@]}" -mmacosx-version-min=14.0 -isysroot "$KEYBRIDGE_AUDIO_SDK" \
  -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -fvisibility=hidden -bundle \
  "$KEYBRIDGE_AUDIO_ROOT/AudioDriver/KeyBridgeMicrophone.c" \
  -framework CoreAudio -framework CoreFoundation -framework Security -framework SystemConfiguration \
  -o "$KEYBRIDGE_AUDIO_BUNDLE/Contents/MacOS/KeyBridgeMicrophone"
xcrun --sdk macosx clang -std=c11 "${KEYBRIDGE_AUDIO_ARCH_FLAGS[@]}" -mmacosx-version-min=14.0 -isysroot "$KEYBRIDGE_AUDIO_SDK" \
  -O2 -Wall -Wextra -Werror -c "$KEYBRIDGE_AUDIO_ROOT/AudioDriver/KBAudioWriter.c" -o "$KEYBRIDGE_AUDIO_OUT/KBAudioWriter.o"
xcrun libtool -static -o "$KEYBRIDGE_AUDIO_OUT/libKeyBridgeAudioWriter.a" "$KEYBRIDGE_AUDIO_OUT/KBAudioWriter.o"
# A HAL plug-in is not the capture app: do not attach the app's audio-input entitlement.
# Ad-hoc signing is for local experimental builds; release identity can be supplied explicitly.
KEYBRIDGE_AUDIO_SIGN_IDENTITY="${KEYBRIDGE_AUDIO_SIGN_IDENTITY:-${KEYBRIDGE_SIGN_IDENTITY:--}}"
codesign --force --sign "$KEYBRIDGE_AUDIO_SIGN_IDENTITY" --timestamp=none "$KEYBRIDGE_AUDIO_BUNDLE"
chmod -R go-w "$KEYBRIDGE_AUDIO_STAGE"
/usr/bin/pkgbuild --root "$KEYBRIDGE_AUDIO_STAGE" --install-location / --ownership recommended \
  --scripts "$KEYBRIDGE_AUDIO_ROOT/script/audio-driver-installer" --identifier org.keybridge.audio.microphone.pkg --version 1.7.2 "$KEYBRIDGE_AUDIO_OUT/KeyBridge-Microphone.pkg" >&2
printf '%s\n' "$KEYBRIDGE_AUDIO_OUT/KeyBridge-Microphone.pkg"
