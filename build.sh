#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h}"
OUT="${1:-$ROOT/.build}"
VENDOR="$ROOT/Vendor/m1ddc"
APP="$OUT/PortSwitch.app"
OBJ="$(mktemp -d "${TMPDIR:-/tmp}/portswitch-objects.XXXXXX")"
trap 'rm -rf -- "$OBJ"' EXIT
mkdir -p "$OBJ/arm64" "$OBJ/x86_64" "$APP/Contents/MacOS" "$APP/Contents/Resources"

CLANG_FLAGS=(-fmodules -Wall -Wextra -Werror -I"$VENDOR" -I"$VENDOR/headers")
for source in ioregistry i2c avservice; do
  xcrun clang -target arm64-apple-macos13.0 -c "$VENDOR/sources/$source.m" \
    -o "$OBJ/arm64/$source.o" "${CLANG_FLAGS[@]}"
done
xcrun clang -target arm64-apple-macos13.0 -c "$VENDOR/port_switch_ddc.m" \
  -o "$OBJ/arm64/transport.o" "${CLANG_FLAGS[@]}"
xcrun clang -target x86_64-apple-macos13.0 -c "$VENDOR/intel_ddc.m" \
  -o "$OBJ/x86_64/transport.o" "${CLANG_FLAGS[@]}"

SWIFT_FLAGS=(-swift-version 5 -import-objc-header "$ROOT/Sources/PortSwitch-Bridging-Header.h"
  -framework IOKit -framework CoreGraphics)
xcrun swiftc -target arm64-apple-macos13.0 "${SWIFT_FLAGS[@]}" \
  "$ROOT"/Sources/*.swift "$OBJ/arm64/"{ioregistry,i2c,avservice,transport}.o \
  -framework CoreDisplay -o "$OBJ/arm64/PortSwitch"
xcrun swiftc -target x86_64-apple-macos13.0 "${SWIFT_FLAGS[@]}" \
  "$ROOT"/Sources/*.swift "$OBJ/x86_64/transport.o" -o "$OBJ/x86_64/PortSwitch"
xcrun lipo -create "$OBJ/arm64/PortSwitch" "$OBJ/x86_64/PortSwitch" \
  -output "$APP/Contents/MacOS/PortSwitch"
ARCHES="$(xcrun lipo -archs "$APP/Contents/MacOS/PortSwitch")"
if [[ "$ARCHES" != "x86_64 arm64" && "$ARCHES" != "arm64 x86_64" ]]; then
  echo "Expected x86_64 and arm64 in PortSwitch, found $ARCHES" >&2
  exit 1
fi

cp "$VENDOR/LICENSE" "$APP/Contents/Resources/m1ddc-LICENSE"
cp "$ROOT/Resources/PortSwitch.icns" "$ROOT/Resources/PortSwitchStatus.pdf" "$APP/Contents/Resources/"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
echo "Built $APP (arm64 and x86_64)"
