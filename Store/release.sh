#!/bin/bash
# Build without contacting Apple unless the caller explicitly requests signing or upload.
set -euo pipefail
cd "$(dirname "$0")/.."
kind=${1:-}
case "$kind" in
    check|archive|upload) ;;
    *) echo 'Usage: bash Store/release.sh check|archive|upload' >&2; exit 2 ;;
esac
if ! xcodebuild -version >/dev/null 2>&1; then
    echo 'Full Xcode is required for a Store archive. Select Xcode with DEVELOPER_DIR or xcode-select.' >&2; exit 1
fi
out="$PWD/.build/store"
archive="$out/SlurmMonitor.xcarchive"
args=(-project SlurmMonitor.xcodeproj -scheme SlurmMonitor -configuration Release -destination 'generic/platform=macOS' -derivedDataPath "$out/DerivedData")
signing=()
if [[ $kind == check ]]; then
    archive="$out/Unsigned/SlurmMonitor.xcarchive"
else
    : "${TEAM_ID:?Set TEAM_ID to your Apple Developer Program team ID}"
    [[ $TEAM_ID =~ ^[A-Z0-9]{10}$ ]] || { echo 'TEAM_ID must be the ten-character Apple Developer team ID.' >&2; exit 2; }
    signing=(-allowProvisioningUpdates)
    if [[ -n ${ASC_KEY_PATH:-}${ASC_KEY_ID:-}${ASC_ISSUER_ID:-} ]]; then
        : "${ASC_KEY_PATH:?Supply all three ASC key settings}" "${ASC_KEY_ID:?Supply all three ASC key settings}" "${ASC_ISSUER_ID:?Supply all three ASC key settings}"
        [[ -r $ASC_KEY_PATH ]] || { echo 'ASC_KEY_PATH is not readable.' >&2; exit 2; }
        signing+=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
    fi
fi
if [[ $kind != upload ]]; then
    settings=(ONLY_ACTIVE_ARCH=NO 'ARCHS=arm64 x86_64')
    if [[ $kind == check ]]; then settings+=(CODE_SIGNING_ALLOWED=NO); else settings+=("DEVELOPMENT_TEAM=$TEAM_ID"); fi
    if [[ -n ${BUILD_NUMBER:-} ]]; then
        [[ $BUILD_NUMBER =~ ^[1-9][0-9]*$ ]] || { echo 'BUILD_NUMBER must be a positive integer.' >&2; exit 2; }
        settings+=("CURRENT_PROJECT_VERSION=$BUILD_NUMBER")
    fi
    xcodebuild "${args[@]}" -archivePath "$archive" ${signing[@]+"${signing[@]}"} "${settings[@]}" archive
fi
app="$archive/Products/Applications/Slurm Monitor.app"
widget="$app/Contents/PlugIns/SlurmWidget.appex"
mcp="$app/Contents/Helpers/SlurmMCP.app"
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"; }
universal() {
    local archs
    archs=$(xcrun lipo -archs "$1") || return 1
    [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || {
        echo "Expected arm64 and x86_64 in $1; found: $archs" >&2; return 1
    }
}
for bundle in "$app" "$widget" "$mcp"; do
    /usr/bin/plutil -lint "$bundle/Contents/Info.plist" "$bundle/Contents/Resources/PrivacyInfo.xcprivacy"
    exe="$bundle/Contents/MacOS/$(plist "$bundle" CFBundleExecutable)"; test -x "$exe"
    universal "$exe"
    [[ $(plist "$bundle" CFBundleVersion) == "$(plist "$app" CFBundleVersion)" ]]
done
askpass="$app/Contents/Helpers/SlurmAskpass"
test -x "$askpass"; universal "$askpass"
[[ $(plist "$app" CFBundleIdentifier) == 'org.slurmmonitor.desktop' ]]
[[ $(plist "$widget" CFBundleIdentifier) == 'org.slurmmonitor.desktop.widget' ]]
[[ $(plist "$mcp" CFBundleIdentifier) == 'org.slurmmonitor.desktop.mcp' ]]
[[ $(plist "$app" LSApplicationCategoryType) == 'public.app-category.utilities' ]]
icon=$(plist "$app" CFBundleIconName 2>/dev/null || plist "$app" CFBundleIconFile)
[[ ${icon%.icns} == AppIcon ]]
[[ -f "$app/Contents/Resources/Assets.car" || -f "$app/Contents/Resources/AppIcon.icns" ]]
cmp LICENSE "$app/Contents/Resources/LICENSE"
test -f "$app/Contents/Resources/cluster-read.sh"
if [[ $kind == check ]]; then echo 'Unsigned universal Store archive verified; nothing uploaded.'; exit 0; fi
/usr/bin/codesign --verify --deep --strict "$app"
for bundle in "$app" "$widget" "$mcp"; do
    ent=$(/usr/bin/codesign -d --entitlements - --xml "$bundle" 2>/dev/null)
    group=$(plist "$bundle" SlurmAppGroup)
    [[ $group == "$TEAM_ID.org.slurmmonitor.desktop.shared" ]]
    python3 -c 'import plistlib,sys
e = plistlib.loads(sys.stdin.buffer.read())
if (e.get("com.apple.security.app-sandbox") is not True
    or e.get("com.apple.security.application-groups") != [sys.argv[1]]
    or any("temporary-exception" in key for key in e)):
    sys.exit("Unexpected Store entitlements in " + sys.argv[2])' "$group" "$bundle" <<< "$ent"
done
/usr/bin/codesign -d --entitlements - --xml "$askpass" 2>/dev/null | python3 -c 'import plistlib,sys
e = plistlib.loads(sys.stdin.buffer.read())
if not all(e.get("com.apple.security." + k) is True for k in ("app-sandbox","inherit")):
    sys.exit("SSH prompt helper does not inherit the app sandbox")'
if [[ $kind == upload ]]; then
    xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/Upload" -exportOptionsPlist Store/Build/ExportOptions.plist "${signing[@]}"
else
    printf 'Signed archive verified: %s\n' "$archive"
fi
