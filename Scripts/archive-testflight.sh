#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

: "${APPLE_TEAM_ID:?Set the Apple Developer team ID}"
: "${UNIOS_PROFILE_NAME:?Set the App Store provisioning profile name}"
: "${UNIOS_BUILD_NUMBER:?Set a unique build number}"
if [[ ! "$UNIOS_BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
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
        'provisioningProfiles': {'dev.unkernel.ios': os.environ['UNIOS_PROFILE_NAME']},
        'manageAppVersionAndBuildNumber': False,
        'uploadSymbols': True,
    }, output)
PY

xcodebuild archive -project UnIOS.xcodeproj -scheme UnIOS \
    -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$output/UnIOS.xcarchive" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Apple Distribution' \
    DEVELOPMENT_TEAM="$APPLE_TEAM_ID" PROVISIONING_PROFILE_SPECIFIER="$UNIOS_PROFILE_NAME" \
    CURRENT_PROJECT_VERSION="$UNIOS_BUILD_NUMBER"

xcodebuild -exportArchive -archivePath "$output/UnIOS.xcarchive" \
    -exportPath "$output/export" -exportOptionsPlist "$output/ExportOptions.plist"

unzip -p "$output/export/UnIOS.ipa" 'Payload/UnIOS.app/Info.plist' > "$output/Info.plist"
test "$(plutil -extract CFBundleIdentifier raw "$output/Info.plist")" = 'dev.unkernel.ios'
test "$(plutil -extract CFBundleVersion raw "$output/Info.plist")" = "$UNIOS_BUILD_NUMBER"
