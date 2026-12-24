#!/bin/bash
# ─────────────────────────────────────────────────────────────
#  Glide — build.sh
#  Compiles all Swift sources and produces Glide.app
#  Requires macOS 27.3 and the macOS 27.3 SDK or later
#
#  Usage:
#    ./build.sh
#        Build the app only.
#
#    ./build.sh restart
#        Build the app, then quit any running instance and launch
#        the freshly built app.
#
#    ./build.sh restart-only
#        Skip compilation and launch the already-built app.
#
#    ./build.sh --release
#        Build an optimized Universal (arm64 + x86_64) app.
#
#    ./build.sh --dmg
#        Build an optimized Universal app and create a DMG.
#
#    ./build.sh --help
#        Show this usage information.
# ─────────────────────────────────────────────────────────────

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Glide"
BUNDLE_ID="com.glide.app"
BUILD_DIR="$SCRIPT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
APP_EXECUTABLE="$MACOS/$APP_NAME"


# ─────────────────────────────────────────────────────────────
# Help
# ─────────────────────────────────────────────────────────────

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    cat <<EOF
Glide build script

Usage:
  ./build.sh
      Build the app only.

  ./build.sh restart
      Build the app, then restart the running app using the
      freshly built binary.

  ./build.sh restart-only
      Skip compilation and restart the already-built app.

  ./build.sh --release
      Build an optimized Universal (arm64 + x86_64) app.

  ./build.sh --dmg
      Build an optimized Universal app and create a DMG.

Notes:
  - "restart" ALWAYS builds before restarting.
  - "restart-only" is the ONLY command that skips the build.
EOF
    exit 0
fi


# ─────────────────────────────────────────────────────────────
# Restart existing app
# ─────────────────────────────────────────────────────────────

# Quits any running instance and relaunches the currently built app.
restart_app() {
    echo "==> Quitting any running $APP_NAME instance"

    osascript -e "tell application \"$APP_NAME\" to quit" \
        >/dev/null 2>&1 || true

    pkill -x "$APP_NAME" \
        >/dev/null 2>&1 || true

    for _ in {1..20}; do
        if ! pgrep -x "$APP_NAME" >/dev/null 2>&1; then
            break
        fi
        sleep 0.1
    done

    if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
        echo "==> Force quitting stubborn $APP_NAME process"
        pkill -9 -x "$APP_NAME" \
            >/dev/null 2>&1 || true
    fi

    if [[ ! -x "$APP_EXECUTABLE" ]]; then
        echo "ERROR: Built executable not found at:"
        echo "  $APP_EXECUTABLE"
        echo ""
        echo "Run ./build.sh first, then run:"
        echo "  ./build.sh restart-only"
        exit 1
    fi

    echo "==> Opening built $APP_NAME"
    open "$APP_BUNDLE"

    cat <<EOF

Done.

App bundle:
  $APP_BUNDLE

EOF
}


# ─────────────────────────────────────────────────────────────
# Restart-only
# ─────────────────────────────────────────────────────────────

# IMPORTANT:
# This intentionally skips compilation.
#
# Use:
#   ./build.sh restart
# for the normal "build + restart" workflow.
#
# Use:
#   ./build.sh restart-only
# ONLY when you want to launch the existing build again.
if [[ "${1:-}" == "restart-only" ]]; then
    restart_app
    exit 0
fi


# ─────────────────────────────────────────────────────────────
# Build
# ─────────────────────────────────────────────────────────────

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  Building $APP_NAME"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"


# ─────────────────────────────────────────────────────────────
# Check swiftc
# ─────────────────────────────────────────────────────────────

if ! command -v swiftc &>/dev/null; then
    echo "❌  swiftc not found. Install Xcode or Xcode Command Line Tools."
    echo "    Run: xcode-select --install"
    exit 1
fi

SWIFT_VERSION=$(swiftc --version 2>&1 | head -1)
echo "Swift: $SWIFT_VERSION"


# ─────────────────────────────────────────────────────────────
# Clean previous build
# ─────────────────────────────────────────────────────────────

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS" "$RESOURCES"


# ─────────────────────────────────────────────────────────────
# Copy Info.plist
# ─────────────────────────────────────────────────────────────

cp "$SCRIPT_DIR/Info.plist" "$CONTENTS/Info.plist"


# ─────────────────────────────────────────────────────────────
# Copy app icon
# ─────────────────────────────────────────────────────────────

if [[ -f "$SCRIPT_DIR/assets/AppIcon.icns" ]]; then
    cp "$SCRIPT_DIR/assets/AppIcon.icns" "$RESOURCES/AppIcon.icns"
    echo "Icon: AppIcon.icns copied"
fi


# ─────────────────────────────────────────────────────────────
# Collect Swift sources
# ─────────────────────────────────────────────────────────────

SOURCES=()

while IFS= read -r -d $'\0'; do
    SOURCES+=("$REPLY")
done < <(
    find "$SCRIPT_DIR/Sources" -name "*.swift" -print0
)


# Verify all sources exist
for src in "${SOURCES[@]}"; do
    if [[ ! -f "$src" ]]; then
        echo "❌  Missing source: $src"
        exit 1
    fi
done


# ─────────────────────────────────────────────────────────────
# Determine SDK
# ─────────────────────────────────────────────────────────────

echo "Compiling…"

# Honor DEVELOPER_DIR so the compiler, plug-ins and SDK come from one Xcode.
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"

# ─────────────────────────────────────────────────────────────
# Determine build mode
# ─────────────────────────────────────────────────────────────

IS_RELEASE=0

for arg in "$@"; do
    if [[ "$arg" == "--release" || "$arg" == "--dmg" ]]; then
        IS_RELEASE=1
    fi
done

if [[ "$IS_RELEASE" == 1 ]]; then
    ARCHS=(arm64 x86_64)
    SWIFT_OPT="-O -whole-module-optimization"

    echo "Mode: Release (Universal, Optimized)"
else
    ARCHS=($(uname -m))
    SWIFT_OPT="-Onone -whole-module-optimization"

    echo "Mode: Debug (Native arch only, Fast build)"
fi


# ─────────────────────────────────────────────────────────────
# Compile
# ─────────────────────────────────────────────────────────────

BINARIES=()

for arch in "${ARCHS[@]}"; do
    echo ""
    echo "==> Compiling $arch"

    out="$BUILD_DIR/$APP_NAME-$arch"

    # Multitouch bridge
    c_out="$BUILD_DIR/GlideMultitouchBridge-$arch.o"

    xcrun clang \
        -O3 \
        -target "$arch-apple-macosx27.3" \
        -isysroot "$SDK_PATH" \
        -c \
        "$SCRIPT_DIR/Sources/Gestures/Components/GlideMultitouchBridge.c" \
        -o "$c_out"

    # WindowServer bridge
    c2_out="$BUILD_DIR/GlideWindowServerBridge-$arch.o"

    xcrun clang \
        -O3 \
        -target "$arch-apple-macosx27.3" \
        -isysroot "$SDK_PATH" \
        -c \
        "$SCRIPT_DIR/Sources/Actions/Components/GlideWindowServerBridge.c" \
        -o "$c2_out"

    if xcrun swiftc \
        $SWIFT_OPT \
        -target "$arch-apple-macosx27.3" \
        -sdk "$SDK_PATH" \
        -import-objc-header "$SCRIPT_DIR/Sources/App/Internal/Glide-Bridging-Header.h" \
        -framework Cocoa \
        -framework SwiftUI \
        -framework IOKit \
        -framework CoreGraphics \
        -framework UniformTypeIdentifiers \
        -framework AVFoundation \
        -o "$out" \
        "${SOURCES[@]}" \
        "$c_out" \
        "$c2_out" \
        2>&1
    then
        BINARIES+=("$out")
    else
        echo "❌  $arch build failed"
        exit 1
    fi
done


# ─────────────────────────────────────────────────────────────
# Create final app executable
# ─────────────────────────────────────────────────────────────

if [[ ${#BINARIES[@]} -eq 0 ]]; then
    echo "❌  No app binary was produced"
    exit 1

elif [[ ${#BINARIES[@]} -eq 1 ]]; then
    cp "${BINARIES[0]}" "$MACOS/$APP_NAME"

else
    lipo \
        -create \
        "${BINARIES[@]}" \
        -output "$MACOS/$APP_NAME"
fi

echo "✅  Compile succeeded"


# ─────────────────────────────────────────────────────────────
# Code sign
# ─────────────────────────────────────────────────────────────

echo "Signing…"

DEV_ID_CERT=$(
    security find-identity -v -p codesigning 2>/dev/null \
        | sed -n \
        's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' \
        | head -1
)

if [[ -z "$DEV_ID_CERT" ]]; then
    DEV_ID_CERT=$(
        security find-identity -v -p codesigning 2>/dev/null \
            | sed -n \
            's/.*"\(Apple Development: [^"]*\)".*/\1/p' \
            | head -1
    )
fi

IDENTITY="${DEV_ID_CERT:--}"


if [[ "$IDENTITY" == "-" ]]; then

    echo "⚠️  No Developer ID or Apple Development cert — ad-hoc signing."
    echo "    This build is not notarized."

    codesign \
        --force \
        --sign - \
        --entitlements "$SCRIPT_DIR/Glide.entitlements" \
        "$APP_BUNDLE"

else

    echo "Identity: $IDENTITY"

    codesign \
        --force \
        --sign "$IDENTITY" \
        --options runtime \
        --timestamp \
        --entitlements "$SCRIPT_DIR/Glide.entitlements" \
        "$APP_BUNDLE"

fi


# ─────────────────────────────────────────────────────────────
# Verify signature
# ─────────────────────────────────────────────────────────────

codesign --verify --strict "$APP_BUNDLE"

if ! codesign \
    -d \
    --entitlements - \
    --xml \
    "$APP_BUNDLE" 2>/dev/null \
    | grep -q "com.apple.security.automation.apple-events"
then
    echo "❌  Entitlements missing after signing" >&2
    exit 1
fi

echo "✅  Signed"


# ─────────────────────────────────────────────────────────────
# Optional DMG
# ─────────────────────────────────────────────────────────────

if [[ "${1:-}" == "--dmg" ]]; then

    echo "Creating DMG…"

    DMG_STAGE="$BUILD_DIR/dmg-stage"
    DMG_PATH="$BUILD_DIR/$APP_NAME.dmg"

    rm -rf "$DMG_STAGE" "$DMG_PATH"

    mkdir -p "$DMG_STAGE"

    cp -R "$APP_BUNDLE" "$DMG_STAGE/"

    ln -s /Applications "$DMG_STAGE/Applications"

    cat > "$DMG_STAGE/READ ME - How to Install.txt" <<'EOF'
Glide · macOS 27.3+
====================

Quit Glide, then drag Glide.app to Applications. This build uses an ad-hoc
signature and has not been notarized by Apple. Check the SHA-256 file
published alongside the DMG before installing.

Open Glide → Preferences → General to review System & App Protection Override.
Selected apps allow targeted menu commands. Global gestures require system-wide
control, which can access your data. Only grant it to a build you trust.
Screen recording is optional for window thumbnails. Open the hand icon in
the menu bar to adjust gestures, edge controls and haptics.

请先退出旧版 Glide，再将 Glide.app 拖到「应用程序」。此版本使用临时签名，
未经 Apple 公证。安装前请核对与 DMG 一同发布的 SHA-256 校验文件。

在 Glide「偏好设置 → 通用」查看「系统与 App 保护覆盖」。按 App 授权可操作
指定 App 的菜单。全局手势需要整机控制权，可访问所有数据，请仅授权可信版本。只有使用窗口
缩略图时才需要屏幕录制权限。点击菜单栏手掌图标即可调整手势和触感。
EOF

    hdiutil create \
        -volname "$APP_NAME" \
        -srcfolder "$DMG_STAGE" \
        -ov \
        -format UDZO \
        "$DMG_PATH"

    rm -rf "$DMG_STAGE"


    # Notarize + staple when a Developer ID cert and stored
    # notarytool credentials exist.
    #
    # Setup:
    #
    #   xcrun notarytool store-credentials glide-notary \
    #     --apple-id <email> \
    #     --team-id <TEAMID> \
    #     --password <app-specific-pw>

    if [[ -n "$DEV_ID_CERT" ]] && \
       xcrun notarytool history \
           --keychain-profile glide-notary \
           >/dev/null 2>&1
    then

        echo "Notarizing…"

        xcrun notarytool submit \
            "$DMG_PATH" \
            --keychain-profile glide-notary \
            --wait

        xcrun stapler staple "$DMG_PATH"

        xcrun stapler validate "$DMG_PATH"

        echo "✅  Notarized and stapled"

    else

        echo "ℹ️  Skipping notarization (needs a Developer ID cert +"
        echo "    'xcrun notarytool store-credentials glide-notary' setup)."

    fi

    echo "✅  DMG: $DMG_PATH"
fi


# ─────────────────────────────────────────────────────────────
# Print result
# ─────────────────────────────────────────────────────────────

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  App bundle: $APP_BUNDLE"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

echo "Next steps:"
echo "  1. Run:  open \"$APP_BUNDLE\""
echo "  2. Open Glide → Preferences → General to review control access and input status."

echo ""
echo "Optional — move to Applications:"
echo "  cp -r \"$APP_BUNDLE\" /Applications/"
echo ""


# ─────────────────────────────────────────────────────────────
# Optional restart
# ─────────────────────────────────────────────────────────────

# "restart" means BUILD + RESTART.
#
# This is intentionally at the very end so the freshly compiled,
# signed app is what gets launched.
if [[ "${1:-}" == "restart" ]]; then
    echo "==> Build complete — restarting $APP_NAME"
    restart_app
fi