#!/bin/sh
# Regenerate the English App Store screenshots on macOS using the Swift 6 toolchain.
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc -parse-as-library -swift-version 6 -target "$(uname -m)-apple-macosx14.0" -DAPP_STORE \
    Models.swift ClusterFiles.swift Parser.swift Cards.swift ResourceTrends.swift PanelOverview.swift \
    LogsPanel.swift Dashboard.swift MonitorStore.swift Remote.swift StoreSSH.swift \
    Store/StoreReviewDemo.swift Store/Tools/CaptureScreenshots.swift -o "$tmp/capture"
"$tmp/capture" fastlane/screenshots/en-US -AppleLanguages '(en)' -AppleLocale en_US
