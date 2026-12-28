#!/bin/bash
# Builds build/release/MDPQuickLook-<version>.zip for a GitHub release.
#
# Notarized build (recommended): needs a "Developer ID Application" certificate in your keychain
# (paid Apple Developer Program) and a notarytool profile, created once with:
#     xcrun notarytool store-credentials mdpquicklook --apple-id YOU@EXAMPLE.COM --team-id TEAMID
# Override the profile name with NOTARY_PROFILE=...
#
# Without a Developer ID certificate, it builds an ad-hoc signed zip. It works, but users have to
# clear the quarantine flag themselves (see README).
set -euo pipefail
cd "$(dirname "$0")/.."

APP=MDPQuickLook
VERSION=$(awk -F'"' '/MARKETING_VERSION/ {print $2; exit}' project.yml)
DERIVED="$HOME/Library/Developer/Xcode/DerivedData/$APP-release"
BUILT="$DERIVED/Build/Products/Release/$APP.app"
OUT=build/release
ZIP="$OUT/$APP-$VERSION.zip"
NOTARY_PROFILE=${NOTARY_PROFILE:-mdpquicklook}
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')
SIGN=(CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)   # no get-task-allow in release builds
if [[ -n "$IDENTITY" ]]; then
    TEAM=$(sed -E 's/.*\(([A-Z0-9]+)\)$/\1/' <<<"$IDENTITY")
    echo "Signing with: $IDENTITY"
    SIGN+=(CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$IDENTITY" "DEVELOPMENT_TEAM=$TEAM" "OTHER_CODE_SIGN_FLAGS=--timestamp")
else
    echo "warning: no 'Developer ID Application' certificate found; building ad-hoc signed, NOT notarized." >&2
fi

rm -rf "$OUT" "$DERIVED"
mkdir -p "$OUT"
xcodebuild -quiet -project $APP.xcodeproj -scheme $APP -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath "$DERIVED" "${SIGN[@]}" build
# Don't leave this copy registered on the build machine.
pluginkit -r "$BUILT"/Contents/PlugIns/*.appex 2>/dev/null || true
"$LSREGISTER" -u "$BUILT" 2>/dev/null || true

codesign --verify --deep --strict "$BUILT"
ditto -c -k --keepParent "$BUILT" "$ZIP"

if [[ -n "$IDENTITY" ]]; then
    echo "Notarizing (this can take a few minutes)…"
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$BUILT"
    rm "$ZIP"
    ditto -c -k --keepParent "$BUILT" "$ZIP"
    spctl --assess --type execute --verbose "$BUILT"
fi

echo
echo "Built $ZIP"
shasum -a 256 "$ZIP"
echo
echo "Publish with:"
echo "  gh release create v$VERSION \"$ZIP\" --title \"v$VERSION\" --generate-notes"
