#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="$PWD/build"
mkdir -p "$output"
xcodebuild archive -project NexusAI.xcodeproj -scheme NexusAI -skipMacroValidation \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$output/NexusAI.xcarchive" \
  CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=NO NEXUS_CHATGPT_PLAN_CONDITION=

app="$output/NexusAI.xcarchive/Products/Applications/NexusAI.app"
plist="$app/Info.plist"
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plist")" = io.github.gggqwosiw11cpu.nexusai
test "$(/usr/libexec/PlistBuddy -c 'Print MinimumOSVersion' "$plist")" = 16.0
test "$(lipo -archs "$app/NexusAI")" = arm64
staging="$(mktemp -d)"
trap 'rm -rf -- "$staging"' EXIT
mkdir "$staging/Payload"
ditto "$app" "$staging/Payload/NexusAI.app"
destination="$output/NexusAI.ipa"
ditto -c -k --keepParent "$staging/Payload" "$staging/NexusAI.ipa"
mv -f "$staging/NexusAI.ipa" "$destination"
unzip -tq "$destination"
unzip -p "$destination" Payload/NexusAI.app/Info.plist | plutil -lint -
(cd "$output" && shasum -a 256 NexusAI.ipa > NexusAI.ipa.sha256)
