#!/usr/bin/env bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )/.." && pwd )"
cd "$DIR"

# If running with Apple Command Line Tools only (no Xcode) on macOS 27.2 SDK where SwiftUIMacros
# is absent, automatically fall back to the bundled MacOSX26.5.sdk so SwiftUI @State builds cleanly.
if [ -z "${SDKROOT:-}" ]; then
    if ! xcodebuild -version >/dev/null 2>&1; then
        CLT_26_5_SDK="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
        if [ -d "$CLT_26_5_SDK" ] && [ ! -f "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]; then
            export SDKROOT="$CLT_26_5_SDK"
            echo "ℹ️ Using SDKROOT=$SDKROOT (Xcode not installed; avoiding missing SwiftUIMacros in 27.2 CLT)"
        fi
    fi
fi

EXTRA_BUILD_FLAGS=()
if [ -n "${MORPH_SWIFT_MODULE_CACHE_PATH:-}" ]; then
    EXTRA_BUILD_FLAGS+=(-Xswiftc -module-cache-path -Xswiftc "$MORPH_SWIFT_MODULE_CACHE_PATH" -Xbuild-tools-swiftc -module-cache-path -Xbuild-tools-swiftc "$MORPH_SWIFT_MODULE_CACHE_PATH")
fi

if [ "$1" = "--skip-build" ]; then
    echo "⏭️ Skipping build as requested..."
    BUILD_MODE="release"
elif [ "$1" = "--debug" ]; then
    echo "🔨 Building Morph binary (debug)..."
    swift build -j 1 "${EXTRA_BUILD_FLAGS[@]}"
    BUILD_MODE="debug"
else
    echo "🔨 Building Morph binary..."
    BUILD_MODE="release"
    set +e
    swift build -c release -j 1 "${EXTRA_BUILD_FLAGS[@]}"
    STATUS=$?
    set -e
    if [ $STATUS -ne 0 ]; then
        echo "⚠️ Release build failed or ran out of memory, falling back to debug build..."
        swift build -j 1 "${EXTRA_BUILD_FLAGS[@]}"
        BUILD_MODE="debug"
    fi
fi

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/morph_build.XXXXXX")"
cleanup_staging() {
    rm -rf "$STAGING_DIR"
}
trap cleanup_staging EXIT

TMP_APP_DIR="$STAGING_DIR/Morph.app"
APP_DIR="$DIR/Morph.app"
CONTENTS_DIR="$TMP_APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "📦 Assembling Morph.app bundle in temporary staging directory..."
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"

# Copy binary
BINARY_PATH=""
if [ "$BUILD_MODE" = "release" ]; then
    for candidate in \
        "$DIR/.build/arm64-apple-macosx/release/morph" \
        "$DIR/.build/release/morph" \
        "$DIR/.build/out/Products/Release/morph"; do
        if [ -f "$candidate" ]; then
            BINARY_PATH="$candidate"
            break
        fi
    done
else
    for candidate in \
        "$DIR/.build/arm64-apple-macosx/debug/morph" \
        "$DIR/.build/debug/morph" \
        "$DIR/.build/out/Products/Debug/morph"; do
        if [ -f "$candidate" ]; then
            BINARY_PATH="$candidate"
            break
        fi
    done
fi

if [ -z "$BINARY_PATH" ]; then
    echo "❌ Could not locate built morph binary for mode '$BUILD_MODE'"
    exit 1
fi
cp "$BINARY_PATH" "$MACOS_DIR/morph"
chmod +x "$MACOS_DIR/morph"
if [ "$BUILD_MODE" = "release" ] && command -v strip >/dev/null 2>&1; then
    strip -x "$MACOS_DIR/morph" 2>/dev/null || true
fi

# Copy only runtime-required resources (excludes unused prototype assets in Resources/Mascot)
if [ -d "$DIR/Resources" ]; then
    if [ -f "$DIR/Resources/morph_bg.jpg" ]; then
        cp "$DIR/Resources/morph_bg.jpg" "$RESOURCES_DIR/"
    fi
    if [ -d "$DIR/Resources/Mascot" ]; then
        mkdir -p "$RESOURCES_DIR/Mascot"
        for asset in official_morph_mascot_full.png official_morph_mascot_body.png official_morph_mascot_halo.png; do
            if [ -f "$DIR/Resources/Mascot/$asset" ]; then
                cp "$DIR/Resources/Mascot/$asset" "$RESOURCES_DIR/Mascot/"
            fi
        done
    fi
fi

# Write Info.plist
cat << 'EOF' > "$CONTENTS_DIR/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>morph</string>
    <key>CFBundleIdentifier</key>
    <string>com.morph.notch</string>
    <key>CFBundleName</key>
    <string>Morph</string>
    <key>CFBundleDisplayName</key>
    <string>Morph</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key>
            <string>com.morph.notch</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>morph</string>
            </array>
        </dict>
    </array>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSCalendarsUsageDescription</key>
    <string>Morph accesses your calendar to display upcoming meetings and events directly in the Dynamic Notch.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Morph accesses your calendar to display upcoming meetings and events directly in the Dynamic Notch.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Morph interacts with web browsers to detect active forms and applications.</string>
    <key>NSAccessibilityUsageDescription</key>
    <string>Morph uses accessibility to track and detect forms across desktop applications.</string>
    <key>NSCameraUsageDescription</key>
    <string>Morph uses the camera for in-app Google Meet and Zoom video meetings.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Morph uses the microphone for in-app Google Meet and Zoom voice meetings.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Morph uses speech recognition to transcribe your voice prompts directly in the chat bar.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Morph captures screen content to read visible text and assist with on-screen workflows.</string>
</dict>
</plist>
EOF

echo "🔏 Signing Morph.app bundle..."
find "$TMP_APP_DIR" -name ".DS_Store" -delete 2>/dev/null || true
dot_clean "$TMP_APP_DIR" 2>/dev/null || true
xattr -cr "$TMP_APP_DIR" 2>/dev/null || true

ensure_local_signing_identity() {
    local login_kc="$HOME/Library/Keychains/login.keychain-db"
    if [ ! -f "$login_kc" ]; then
        return 1
    fi
    if ! command -v openssl >/dev/null 2>&1; then
        return 1
    fi

    local tmp_dir
    tmp_dir=$(mktemp -d /tmp/morph_signing.XXXXXX)
    cat > "$tmp_dir/ext.cnf" << 'CERT_EOF'
[req]
distinguished_name = req_dn
x509_extensions = codesign_ext
prompt = no

[req_dn]
CN = Morph Local Signing

[codesign_ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CERT_EOF

    if openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$tmp_dir/key.pem" \
        -out "$tmp_dir/cert.pem" \
        -days 3650 \
        -config "$tmp_dir/ext.cnf" >/dev/null 2>&1 \
        && openssl pkcs12 -export \
            -out "$tmp_dir/cert.p12" \
            -inkey "$tmp_dir/key.pem" \
            -in "$tmp_dir/cert.pem" \
            -passout pass:morph >/dev/null 2>&1 \
        && security import "$tmp_dir/cert.p12" -k "$login_kc" -P morph -T /usr/bin/codesign >/dev/null 2>&1 \
        && security add-trusted-cert -r trustRoot -p codeSign -k "$login_kc" "$tmp_dir/cert.pem" >/dev/null 2>&1; then
        rm -rf "$tmp_dir"
        return 0
    fi

    rm -rf "$tmp_dir"
    return 1
}

find_signing_identity() {
    security find-identity -v -p codesigning 2>/dev/null \
        | grep -E "Apple Development|Developer ID Application|Morph Local Signing" \
        | head -n 1 \
        | awk -F '"' '{print $2}'
}

SIGN_IDENTITY=$(find_signing_identity)
if [ -z "$SIGN_IDENTITY" ]; then
    echo "🔑 No valid signing identity found; creating 'Morph Local Signing' certificate in login keychain..."
    if ensure_local_signing_identity; then
        SIGN_IDENTITY=$(find_signing_identity)
    fi
fi

if [ -n "$SIGN_IDENTITY" ]; then
    echo "🔏 Signing with identity: $SIGN_IDENTITY"
    codesign --force --deep --sign "$SIGN_IDENTITY" "$TMP_APP_DIR"
else
    echo "⚠️ Warning: Could not find or create a signing identity; falling back to ad-hoc signature (-)."
    echo "ℹ️ Note: Ad-hoc signing updates CDHash on each build, causing macOS TCC to invalidate Screen Recording & Accessibility permissions."
    codesign --force --deep --sign - "$TMP_APP_DIR"
fi

echo "✅ Morph.app built successfully at: $TMP_APP_DIR"

# Install into /Applications
OLD_REQ=""
if [ -d "/Applications/Morph.app" ]; then
    OLD_REQ=$(codesign -dr - "/Applications/Morph.app" 2>/dev/null | sed -n 's/^designated => //p' || true)
fi
NEW_REQ=$(codesign -dr - "$TMP_APP_DIR" 2>/dev/null | sed -n 's/^designated => //p' || true)

echo "🚀 Installing Morph.app to /Applications/Morph.app..."
rm -rf "/Applications/Morph.app"
cp -R "$TMP_APP_DIR" "/Applications/Morph.app"
echo "✅ Morph.app successfully installed to /Applications/Morph.app"

if [ -n "$OLD_REQ" ] && [ -n "$NEW_REQ" ] && [ "$OLD_REQ" != "$NEW_REQ" ]; then
    echo "🔄 Code signing requirement changed; resetting stale TCC entries for com.morph.notch..."
    tccutil reset ScreenCapture com.morph.notch >/dev/null 2>&1 || true
    tccutil reset Accessibility com.morph.notch >/dev/null 2>&1 || true
    defaults delete com.morph.notch morph.permissions.didPromptScreenCapture >/dev/null 2>&1 || true
    defaults delete com.morph.notch morph.permissions.didPromptAccessibility >/dev/null 2>&1 || true
    defaults delete com.morph.notch morph.permissions.promptedScreenCaptureSignature >/dev/null 2>&1 || true
    defaults delete com.morph.notch morph.permissions.promptedAccessibilitySignature >/dev/null 2>&1 || true
fi

# Mirror to local directory
rm -rf "$APP_DIR"
cp -R "$TMP_APP_DIR" "$APP_DIR"

# If Morph was actively running, restart it with the updated binary
if pgrep -x "morph" > /dev/null 2>&1; then
    echo "🔄 Relaunching running Morph process with updated binary..."
    killall morph 2>/dev/null || true
    sleep 1
    open -a "/Applications/Morph.app"
fi
