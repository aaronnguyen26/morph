#!/usr/bin/env bash
set -euo pipefail

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )/.." && pwd )"
cd "$DIR"

# Auto-detect SDKROOT for Command Line Tools without Xcode (matches scripts/build_app.sh)
if [ -z "${SDKROOT:-}" ]; then
    if ! xcodebuild -version >/dev/null 2>&1; then
        CLT_26_5_SDK="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
        if [ -d "$CLT_26_5_SDK" ] && [ ! -f "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]; then
            export SDKROOT="$CLT_26_5_SDK"
            echo "ℹ️ Using SDKROOT=$SDKROOT (Xcode not installed; avoiding missing SwiftUIMacros in 27.2 CLT)"
        fi
    fi
fi

LINT_ONLY=0
if [ "${1:-}" = "--lint-only" ]; then
    LINT_ONLY=1
fi

echo "🔍 Running Morph structural lint gates..."
LINT_FAILURES=0

check_absent() {
    local pattern="$1"
    local file="$2"
    local reason="$3"

    if [ ! -f "$file" ]; then
        echo "❌ Missing expected file: $file"
        LINT_FAILURES=$((LINT_FAILURES + 1))
        return
    fi

    if grep -nF "$pattern" "$file" >/dev/null 2>&1; then
        echo "❌ Structural lint failed in $file: found forbidden pattern '$pattern' ($reason)"
        grep -nF "$pattern" "$file" || true
        LINT_FAILURES=$((LINT_FAILURES + 1))
    else
        echo "✅ $file: clean ($reason)"
    fi
}

check_absent "NSApp.activate(ignoringOtherApps: true)" "Sources/morph/NotchPanel.swift" "prevent focus stealing on panel presentation"
check_absent "NSScreen.screens[0]" "Sources/morph/MorphController.swift" "use safe NSScreen.screens.first fallback"
check_absent "AXIsProcessTrustedWithOptions" "Sources/morph/main.swift" "no eager Accessibility modal prompt on launch"
check_absent "\"✓\"" "Sources/morph/MenuBarManager.swift" "use native NSMenuItem.state instead of checkmark prefix"
check_absent "Color.purple" "Sources/morph/AgentPopupView.swift" "no purple accents in minimalist monochrome UI"
check_absent "Color.indigo" "Sources/morph/AgentPopupView.swift" "no indigo accents in minimalist monochrome UI"
check_absent "Circle().fill(Color.green" "Sources/morph/AgentPopupView.swift" "no green-dot model badge regression"
check_absent "isOllamaReachable ? Color.green" "Sources/morph/AgentPopupView.swift" "no green-dot Ollama reachability badge regression"
check_absent "\"You are Polar\"" "Sources/morph/AgentRunner.swift" "always name the AI Morph, never Polar"

# Presence gate: the Spotlight bar must stay freely draggable (not pinned to
# one spot). Dragging is intercepted at the NSWindow level (SwiftUI background
# views do not reliably receive drag events on a borderless hosting panel),
# with the command-bar chrome zones and a single anchor persist on drag end.
if grep -qF "SpotlightDragHandle()" "Sources/morph/AgentPopupView.swift" \
   && grep -qF "isMovableByWindowBackground" "Sources/morph/NotchPanel.swift" \
   && grep -qF "isDragZone" "Sources/morph/NotchPanel.swift" \
   && grep -qF "isDraggingSpotlight" "Sources/morph/MorphController.swift"; then
    echo "✅ Spotlight bar is freely draggable (window-level drag + drag handle)"
else
    echo "❌ Structural lint failed: Spotlight bar drag handle missing"
    LINT_FAILURES=$((LINT_FAILURES + 1))
fi

# Presence gates: the virtual-computer (NOCA) viewer and narrow Spotlight bar.
# The agent must work inside Morph's isolated mini-computer, watchable live
# via the eye toggle; the bar stays 560pt wide.
if grep -qF 'public static let agentPopupWidth: CGFloat = 560' "Sources/morph/MorphController.swift" \
   && grep -qF 'func setVirtualComputerVisible(_ visible: Bool)' "Sources/morph/MorphSandboxBrowser.swift" \
   && grep -qF 'func setLivePreviewEnabled(_ enabled: Bool)' "Sources/morph/MorphSandboxBrowser.swift" \
   && grep -qF 'sandboxBrowser.setLivePreviewEnabled' "Sources/morph/AgentPopupView.swift" \
   && grep -qF '"eye"' "Sources/morph/AgentPopupView.swift" \
   && grep -qF 'public var enabled: Bool = true' "Sources/morph/NOCA.swift" \
   && grep -qF '"Morph Virtual Computer"' "Sources/morph/MorphSandboxBrowser.swift" \
   && grep -qF 'func beginSignInHandoff()' "Sources/morph/MorphSandboxBrowser.swift" \
   && grep -qF 'func completeSignInHandoff()' "Sources/morph/MorphSandboxBrowser.swift" \
   && grep -qF '"ext_click", "ext_type", "ext_close_tab"' "Sources/morph/AgentToolRegistry.swift"; then
    echo "✅ Virtual-computer viewer (eye + live preview) present, Spotlight bar 560pt, NOCA sandbox-first on by default"
else
    echo "❌ Structural lint failed: virtual-computer viewer / Spotlight width / NOCA default missing"
    LINT_FAILURES=$((LINT_FAILURES + 1))
fi

if [ "$LINT_FAILURES" -ne 0 ]; then
    echo "❌ Structural lint failed with $LINT_FAILURES violation(s)."
    exit 1
fi

echo "✅ All structural lint gates passed."

if [ "$LINT_ONLY" -eq 1 ]; then
    exit 0
fi

EXTRA_BUILD_FLAGS=()
if [ -n "${MORPH_SWIFT_MODULE_CACHE_PATH:-}" ]; then
    EXTRA_BUILD_FLAGS+=(-Xswiftc -module-cache-path -Xswiftc "$MORPH_SWIFT_MODULE_CACHE_PATH" -Xbuild-tools-swiftc -module-cache-path -Xbuild-tools-swiftc "$MORPH_SWIFT_MODULE_CACHE_PATH")
fi

echo "🔨 Building Morph (swift build -j 1)..."
swift build -j 1 ${EXTRA_BUILD_FLAGS[@]+"${EXTRA_BUILD_FLAGS[@]}"}

TEST_SUITES=(
    "AgentAutomationTests"
    "MorphThemeTests"
    "SpotlightBarTests"
    "NOCATests"
    "VirtualComputerTests"
)

echo "🧪 Running targeted SwiftPM test suites sequentially..."
for suite in "${TEST_SUITES[@]}"; do
    echo "➡️  swift test --filter $suite"
    swift test -j 1 ${EXTRA_BUILD_FLAGS[@]+"${EXTRA_BUILD_FLAGS[@]}"} --filter "$suite"
done

echo "✅ Morph verification completed successfully."
