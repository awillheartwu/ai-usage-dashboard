#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
    ""|--dmg) ;;
    *) echo "Usage: $0 [--dmg]" >&2; exit 2 ;;
esac
mkdir -p dist .build
args=(USE_GROUP=disabled CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)
if [[ -n "${USAGE_GROUP:-}" ]]; then
    : "${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to sign with App Groups}"
    args=(CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" USAGE_GROUP="$USAGE_GROUP" USE_GROUP=enabled)
fi
swift test
xcodebuild -project AIUsage.xcodeproj -scheme AIUsage -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/.build/Derived" \
    GCC_GENERATE_DEBUGGING_SYMBOLS=NO "${args[@]}" build >.build/release.log 2>&1 || { tail -50 .build/release.log; exit 1; }
app=".build/Derived/Build/Products/Release/AIUsage.app"
codesign --verify --strict --deep "$app"
stage="$(mktemp -d "$PWD/dist/.package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
ditto "$app" "$stage/AIUsage.app"
"$stage/AIUsage.app/Contents/MacOS/AIUsage" --smoke-test
if [[ "${1:-}" == --dmg ]]; then
    widget="$stage/AIUsage.app/Contents/PlugIns/UsageWidget.appex"
    for key in CFBundleShortVersionString CFBundleVersion; do
        value=$(plutil -extract "$key" raw "$app/Contents/Info.plist")
        [[ "$value" == "$(plutil -extract "$key" raw "$widget/Contents/Info.plist")" ]] || {
            echo "Widget version mismatch: $key" >&2; exit 1;
        }
    done
    version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
    name="AIUsage-$version-macOS-arm64.dmg"
    mkdir "$stage/image"
    mv "$stage/AIUsage.app" "$stage/image/"
    cp ../LICENSE ../THIRD_PARTY_NOTICES.txt "$stage/image/"
    ln -s /Applications "$stage/image/Applications"
    python3 ../scripts/check-privacy.py "$stage/image"
    hdiutil create -volname "AI Usage" -srcfolder "$stage/image" -format UDZO "$stage/$name"
    hdiutil verify "$stage/$name"
    mv "$stage/$name" "dist/$name"
    echo "$PWD/dist/$name"
else
    if [[ -e dist/AIUsage.app ]]; then
        rm -rf dist/AIUsage.app
    fi
    mv "$stage/AIUsage.app" dist/AIUsage.app
    echo "$PWD/dist/AIUsage.app"
fi
# Remove build-tree .app copies so macOS PlugInKit never registers/launches duplicate UsageWidget.appex.
rm -rf "$app" .build/previous
