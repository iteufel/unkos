#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

: "${APPLE_TEAM_ID:?Set the Apple Developer team ID}"
: "${UNKOS_PROFILE_NAME:?Set the App Store provisioning profile name}"
: "${UNKOS_BUILD_NUMBER:?Set a unique build number}"
if [[ ! "$UNKOS_BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
    echo 'The build number must have one to three numeric components.' >&2
    exit 1
fi

output="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/unkos-testflight"
mkdir -p "$output"
python3 - "$output/ExportOptions.plist" <<'PY'
import os
import plistlib
import sys

with open(sys.argv[1], 'wb') as output:
    plistlib.dump({
        'method': 'app-store-connect',
        'destination': 'export',
        'teamID': os.environ['APPLE_TEAM_ID'],
        'signingStyle': 'manual',
        'signingCertificate': 'Apple Distribution',
        'provisioningProfiles': {'dev.unkernel.ios': os.environ['UNKOS_PROFILE_NAME']},
        'manageAppVersionAndBuildNumber': False,
        'uploadSymbols': True,
    }, output)
PY

xcodebuild archive -project unkos.xcodeproj -scheme unkos \
    -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$output/unkos.xcarchive" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Apple Distribution' \
    DEVELOPMENT_TEAM="$APPLE_TEAM_ID" PROVISIONING_PROFILE_SPECIFIER="$UNKOS_PROFILE_NAME" \
    CURRENT_PROJECT_VERSION="$UNKOS_BUILD_NUMBER"

xcodebuild -exportArchive -archivePath "$output/unkos.xcarchive" \
    -exportPath "$output/export" -exportOptionsPlist "$output/ExportOptions.plist"

unzip -p "$output/export/unkos.ipa" 'Payload/unkos.app/Info.plist' > "$output/Info.plist"
test "$(plutil -extract CFBundleIdentifier raw "$output/Info.plist")" = 'dev.unkernel.ios'
test "$(plutil -extract CFBundleVersion raw "$output/Info.plist")" = "$UNKOS_BUILD_NUMBER"
