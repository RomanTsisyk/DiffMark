#!/bin/zsh
# Build DiffMark.app with its Quick Look extension.
#   ./build.sh                build, install to /Applications, set as default viewer
#   ./build.sh --no-install   build only
#   ./build.sh --zip          build a release zip, signed ad hoc
#   ./build.sh --notarize     build a release zip, signed with a Developer ID and notarized by Apple.
#       DIFFMARK_SIGN_ID       "Developer ID Application: Name (TEAMID)"
#       DIFFMARK_NOTARY        keychain profile made with `xcrun notarytool store-credentials`
set -euo pipefail
cd "${0:A:h}"
MODE="${1:-}"
APP=build/DiffMark.app
EXT=$APP/Contents/PlugIns/DiffMarkPreview.appex
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Info.plist)

SIGN=(--force --sign -)
if [[ "$MODE" == "--notarize" ]]; then
  : "${DIFFMARK_SIGN_ID:?Set DIFFMARK_SIGN_ID to your Developer ID Application identity}"
  : "${DIFFMARK_NOTARY:?Set DIFFMARK_NOTARY to your notarytool keychain profile}"
  SIGN=(--force --options runtime --timestamp --sign "$DIFFMARK_SIGN_ID")
fi

rm -rf build && mkdir -p $APP/Contents/{MacOS,Resources} $EXT/Contents/{MacOS,Resources}

# Universal binaries: Apple silicon + Intel. The four compiles run at the same time.
pids=()
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos13.0 \
    -framework AppKit -framework WebKit -framework UniformTypeIdentifiers \
    -o build/DiffMark-$arch Sources/*.swift & pids+=($!)
  swiftc -O -swift-version 5 -target $arch-apple-macos13.0 -parse-as-library -application-extension \
    -module-name DiffMarkPreview -framework AppKit -framework QuickLookUI -framework WebKit \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o build/Preview-$arch QuickLook/*.swift & pids+=($!)
done
for p in $pids; do wait $p; done
lipo -create build/DiffMark-{arm64,x86_64} -output $APP/Contents/MacOS/DiffMark
lipo -create build/Preview-{arm64,x86_64} -output $EXT/Contents/MacOS/DiffMarkPreview
rm build/DiffMark-{arm64,x86_64} build/Preview-{arm64,x86_64}

cp Info.plist $APP/Contents/Info.plist
cp Resources/AppIcon.icns $APP/Contents/Resources/
cp -R Resources/web $APP/Contents/Resources/web
cp QuickLook/Info.plist $EXT/Contents/Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD" $EXT/Contents/Info.plist
cp -R Resources/web $EXT/Contents/Resources/web

# Sign from the inside out; the extension needs its sandbox entitlements.
codesign $SIGN --entitlements QuickLook/Preview.entitlements $EXT
codesign $SIGN $APP
codesign --verify --deep --strict $APP
echo "Built $APP"

ZIP=build/DiffMark-$VERSION.zip
case "$MODE" in
  --no-install) exit 0 ;;
  --zip)
    ditto -c -k --keepParent $APP $ZIP
    echo "Built $ZIP"; exit 0 ;;
  --notarize)
    ditto -c -k --keepParent $APP $ZIP
    xcrun notarytool submit $ZIP --keychain-profile "$DIFFMARK_NOTARY" --wait
    xcrun stapler staple $APP
    rm $ZIP && ditto -c -k --keepParent $APP $ZIP
    spctl --assess --type execute --verbose $APP
    echo "Built and notarized $ZIP"; exit 0 ;;
esac

if pgrep -x DiffMark >/dev/null; then
  osascript -e 'quit app "DiffMark"'
  for i in {1..30}; do pgrep -x DiffMark >/dev/null || break; sleep 0.5; done
  if pgrep -x DiffMark >/dev/null; then echo "DiffMark is still open (unsaved changes?). Install stopped."; exit 1; fi
fi
rm -rf /Applications/DiffMark.app
cp -R $APP /Applications/DiffMark.app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/DiffMark.app
pluginkit -a /Applications/DiffMark.app/Contents/PlugIns/DiffMarkPreview.appex
/Applications/DiffMark.app/Contents/MacOS/DiffMark --set-defaults
echo "Installed /Applications/DiffMark.app"
