#!/bin/sh
# Run with sh on macOS. No developer identity or installed Slurm Monitor is required.
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
host="$tmp/Slurm Monitor.app/Contents"
helper="$host/Helpers/SlurmMCP.app/Contents"
mkdir -p "$helper/MacOS"
plist() {
    plutil -create xml1 "$1/Info.plist"
    plutil -insert CFBundleIdentifier -string "$2" "$1/Info.plist"
    plutil -insert CFBundleExecutable -string "$3" "$1/Info.plist"
    plutil -insert CFBundlePackageType -string APPL "$1/Info.plist"
}
plist "$host" org.example.slurm-test Host
plist "$helper" org.example.slurm-test.mcp SlurmMCP
plutil -insert SlurmAppGroup -string 'example.outer.shared' "$host/Info.plist"
xcrun swiftc -swift-version 6 -D APP_STORE -target "$(uname -m)-apple-macosx14.0" -parse-as-library \
    Models.swift ClusterFiles.swift SlurmMCP.swift MCPMain.swift -o "$helper/MacOS/SlurmMCP"
ln -s "$helper/MacOS/SlurmMCP" "$tmp/client-tool"

# Invoke the real stdio entry point by a path outside either bundle. It must report
# the nested helper's configuration error on stderr, without serving an empty cache.
reject() {
    status=0
    "$tmp/client-tool" </dev/null >"$tmp/out" 2>"$tmp/err" || status=$?
    if [ "$status" -ne 78 ] || [ -s "$tmp/out" ] || ! grep -Fq "$1" "$tmp/err"; then
        printf 'Expected EX_CONFIG and "%s" on stderr; got exit %s:\n' "$1" "$status" >&2
        cat "$tmp/err" >&2
        exit 1
    fi
}
reject 'SlurmAppGroup setting is missing or unresolved'
plutil -insert SlurmAppGroup -string '$(TeamIdentifierPrefix)org.example.shared' "$helper/Info.plist"
reject 'SlurmAppGroup setting is missing or unresolved'
plutil -replace SlurmAppGroup -string 'example.helper.shared' "$helper/Info.plist"
reject 'not signed for the configured App Group'
printf 'Missing, unexpanded, and unentitled App Groups rejected.\n'
