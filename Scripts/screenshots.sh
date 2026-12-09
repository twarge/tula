#!/bin/zsh
# Regenerates Tula's screenshots, light and dark, on the iPhone, the iPad and
# the Mac.
#
#   Scripts/screenshots.sh [-o <folder>] [--no-build] [--install] [iphone] [ipad] [macos]
#
# Each run builds the app and captures every shot below in both appearances.
# The app's screenshot mode (Tula/Support/ScreenshotMode.swift) runs it on the
# bundled demo company, Wind Power LLC in fiscal year 2025, opens the screen
# each shot needs, and pins the "Updated" stamps at 9:41, as the simulators'
# status bars are ($CLOCK below). Nothing comes from a server, the Keychain or iCloud. With
# --install the images go into docs/screenshots/ as AVIF, where README.md
# (Tula's web page) shows them. Scripts/screenshots/kit.sh has the rest: the
# options, where files go, and what the Mac shots need.
#
# The simulator shots come first and the Mac's last, since the Mac shots take
# the screen for a few seconds each.
#
# Kept by hand: Tula-iPhoneDuo.avif and Tula-iPhoneDuo-Folded.avif in
# docs/screenshots are the website's shots, copied as they were. One needs the
# iPhone Duo's hinge open and the other folded, and nothing can set the hinge
# without the Simulator app, which Xcode 27 no longer has (simctl cannot). When
# something can, add "iphoneduo" here with IPHONE_DUO="iPhone Duo" and the
# iPhone's shot, captured open and folded.
set -euo pipefail
cd "${0:A:h}/.."

APP=Tula
PLATFORMS=(iphone ipad macos)
source Scripts/screenshots/kit.sh
kit_start "$@"

APPEARANCES=(light dark)
BUNDLE_ID=com.twarge.Tula
DERIVED=build/ScreenshotsDerivedData
IPHONE="iPhone 17 Pro"                    # 1206x2622, the App Store's 6.3-inch size
IPAD="iPad Pro 13-inch (M5)"              # 2064x2752, the App Store's 13-inch size
MAC_WINDOW=1180x760                       # points
# 9:41 on a Tuesday in January 2026, after the demo company's fiscal year
# 2025: the "Updated" stamps, and the date an iPad's status bar shows.
CLOCK=2026-01-13T09:41:00

# The demo invoice the Mac shots show: cancelled, so it can be amended.
INVOICE="Sales Invoice:ACC-SINV-2025-00043"

# shot name : route (as -ScreenshotRoute takes it) : amend. An empty route is
# the app's own first screen, the Profit and Loss statement. The names are
# the ones README.md shows.
IPHONE_SHOTS=("PL::")
IPAD_SHOTS=("::")
# (Braces, or zsh reads ":a" in "$INVOICE:amend" as a modifier.)
MAC_SHOTS=("View:doc:${INVOICE}:" "Edit:doc:${INVOICE}:amend" "Report:report:Cash Flow:")

# The arguments that pick a shot: see Tula/Support/ScreenshotMode.swift.
shot_arguments() {  # route amend
    print -rl -- -ScreenshotMode YES -ScreenshotNow $CLOCK
    [[ -n $1 ]] && print -rl -- -ScreenshotRoute "$1"
    [[ -n $2 ]] && print -rl -- -ScreenshotAmend YES
    return 0
}

# "View:doc:Sales Invoice:ACC-…:" → name, route, amend. The route has colons
# of its own, so the name is the first field and amend the last.
split_shot() {
    local entry=$1
    shot_name=${entry%%:*}
    shot_amend=${entry##*:}
    shot_route=${${entry#*:}%:*}
}

# Build everything first, so the Mac is held only for the captures.
if (( KIT_BUILD )); then
    if kit_wants iphone || kit_wants ipad; then
        kit_step "Building for the iOS Simulator"
        xcodebuild -project Tula.xcodeproj -scheme Tula -configuration Debug \
            -destination 'generic/platform=iOS Simulator' -derivedDataPath $DERIVED -quiet build
    fi
    if kit_wants macos; then
        kit_step "Building for macOS"
        xcodebuild -project Tula.xcodeproj -scheme Tula -configuration Debug -destination platform=macOS \
            -derivedDataPath $DERIVED CODE_SIGNING_ALLOWED=NO -quiet build
    fi
fi

# sim_shots <platform> <device type> <shot>...: every shot on one simulator,
# in both appearances.
sim_shots() {
    local platform=$1 type=$2 look entry udid; shift 2
    kit_step "Preparing $APP Screenshots ($type)"
    udid=$(kit_sim "$type")
    # The kit pins the time; an iPad shows the date beside it, so pin that
    # too. simctl takes a date only with fractional seconds and a zone
    # (2026-01-13T09:41:00.000-05:00), so this is $CLOCK where the Mac is.
    xcrun simctl status_bar $udid override --time \
        "$(date -j -f %Y-%m-%dT%H:%M:%S $CLOCK +%Y-%m-%dT%H:%M:%S.000%z | sed -E 's/([0-9]{2})$/:\1/')"
    kit_sim_install $udid $DERIVED/Build/Products/Debug-iphonesimulator/Tula.app
    for look in $APPEARANCES; do
        kit_sim_appearance $udid $look
        for entry in "$@"; do
            split_shot "$entry"
            kit_step "$platform $look ${shot_name:-main}"
            kit_sim_shot $udid $BUNDLE_ID "$(kit_name $platform "$shot_name" $look)" "$type" -- \
                "${(@f)$(shot_arguments "$shot_route" "$shot_amend")}"
        done
    done
    xcrun simctl terminate $udid $BUNDLE_ID 2>/dev/null || true
    kit_sim_appearance $udid light
    xcrun simctl shutdown $udid 2>/dev/null || true
}

if kit_wants iphone; then sim_shots iPhone "$IPHONE" "${IPHONE_SHOTS[@]}"; fi
if kit_wants ipad; then sim_shots iPad "$IPAD" "${IPAD_SHOTS[@]}"; fi

if kit_wants macos; then
    app=$(kit_mac_copy $DERIVED/Build/Products/Debug/Tula.app $BUNDLE_ID.screenshots)
    for look in $APPEARANCES; do
        for entry in "${MAC_SHOTS[@]}"; do
            split_shot "$entry"
            kit_step "macOS $look ${shot_name:-main}"
            kit_mac_shot "$app" "$(kit_name macOS "$shot_name" $look)" -- \
                "${(@f)$(shot_arguments "$shot_route" "$shot_amend")}" \
                -ScreenshotWindow $MAC_WINDOW -ScreenshotAppearance $look \
                -AppleLanguages "(en)" -AppleLocale en_US -reportFiltersShown YES
        done
    done
fi

kit_finish
