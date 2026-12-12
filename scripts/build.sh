#!/usr/bin/env bash
# Build MP Manager for iOS 15 (arm64, Dopamine rootless).
# Requires macOS + Xcode command line tools (swiftc, clang, vtool), ldid, python3.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$PROJECT_ROOT/build"
APP_DIR="$BUILD_DIR/MPManager.app"
ENTITLEMENTS="$PROJECT_ROOT/Packaging/MPManager.entitlements"

# iOS 15.0 is the minimum that runs on iPhone 7 / iOS 15.8.7 (Dopamine rootless).
IOS_MIN="${IOS_MIN:-15.0}"
SDK_VERSION="${SDK_VERSION:-15.6}"
# Prefer a ProcursusTeam ldid (writes DER entitlements); overridable from CI.
LDID_BIN="${LDID_BIN:-ldid}"

echo "[*] Project root: $PROJECT_ROOT"
echo "[*] App bundle: $APP_DIR"
echo "[*] Deployment target: iOS $IOS_MIN (SDK $SDK_VERSION, arm64)"

mkdir -p "$APP_DIR"
rm -f "$APP_DIR/MPManager" "$APP_DIR/mpRootHelper"

SWIFT_SOURCES=()
while IFS= read -r file; do
    SWIFT_SOURCES+=("$file")
done < <(find "$PROJECT_ROOT" -name "*.swift" -not -path "*/build/*" -not -path "*/Tests/*" -not -path "*/.git/*" | sort)

echo "[*] Found ${#SWIFT_SOURCES[@]} Swift source files."

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
echo "[*] Using iPhoneOS SDK: $SDK_PATH"

echo "[*] Compiling Swift sources for arm64 iOS $IOS_MIN..."
swiftc \
    -target "arm64-apple-ios${IOS_MIN}" \
    -sdk "$SDK_PATH" \
    -module-name MPManager \
    -O \
    -whole-module-optimization \
    -parse-as-library \
    -emit-executable \
    -o "$APP_DIR/MPManager" \
    "${SWIFT_SOURCES[@]}"

echo "[*] Compiling mpRootHelper binary..."
CLANG_BIN="$(xcrun --sdk iphoneos -f clang)"
"$CLANG_BIN" \
    -target "arm64-apple-ios${IOS_MIN}" \
    -isysroot "$SDK_PATH" \
    --sysroot "$SDK_PATH" \
    -miphoneos-version-min="$IOS_MIN" \
    -O2 \
    "$PROJECT_ROOT/Core/Privilege/mpRootHelper.c" \
    -o "$APP_DIR/mpRootHelper"

echo "[*] Pinning Mach-O platform version to iOS $IOS_MIN..."
for bin in MPManager mpRootHelper; do
    xcrun vtool -set-build-version ios "$IOS_MIN" "$SDK_VERSION" -replace \
        -output "$APP_DIR/$bin" "$APP_DIR/$bin"
done

echo "[*] Copying bundle resources..."
cp "$PROJECT_ROOT/App/Info.plist" "$APP_DIR/Info.plist"
if [ -f "$PROJECT_ROOT/Packaging/icon.png" ]; then
    cp "$PROJECT_ROOT/Packaging/icon.png" "$APP_DIR/icon.png"
    cp "$PROJECT_ROOT/Packaging/icon.png" "$APP_DIR/AppIcon60x60@2x.png"
    cp "$PROJECT_ROOT/Packaging/icon.png" "$APP_DIR/AppIcon76x76@2x~ipad.png"
fi

echo "[*] Signing executables (ldid; iOS 15 AMFI needs DER entitlements, slot 7)..."
for bin in MPManager mpRootHelper; do
    target="$APP_DIR/$bin"
    "$LDID_BIN" -S"$ENTITLEMENTS" "$target"
    if ! python3 "$SCRIPT_DIR/verify_sig.py" "$target" >/dev/null 2>&1; then
        echo "[!] ldid signature lacks DER entitlements, retrying with codesign..."
        codesign --force --sign - --entitlements "$ENTITLEMENTS" --timestamp=none "$target"
    fi
    python3 "$SCRIPT_DIR/verify_sig.py" "$target"
done

echo "[+] MPManager.app compiled and signed successfully."
file "$APP_DIR/MPManager" "$APP_DIR/mpRootHelper"