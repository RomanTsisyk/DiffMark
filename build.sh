#!/bin/zsh
# Build DiffMark.app, sign it ad hoc, install it to /Applications and make it the default viewer.
set -euo pipefail
cd "${0:A:h}"
APP=build/DiffMark.app
rm -rf build && mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
# Universal binary: Apple silicon + Intel.
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos13.0 \
    -framework AppKit -framework WebKit -framework UniformTypeIdentifiers \
    -o build/DiffMark-$arch Sources/main.swift
done
lipo -create build/DiffMark-arm64 build/DiffMark-x86_64 -output $APP/Contents/MacOS/DiffMark
rm build/DiffMark-arm64 build/DiffMark-x86_64
cp Info.plist $APP/Contents/Info.plist
cp -R Resources/web $APP/Contents/Resources/web
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns $APP/Contents/Resources/
codesign --force --deep -s - $APP
if [[ "${1:-}" == "--zip" ]]; then
  VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
  (cd build && ditto -c -k --keepParent DiffMark.app DiffMark-$VERSION.zip)
  echo "Built build/DiffMark-$VERSION.zip"; exit 0
fi
[[ "${1:-}" == "--no-install" ]] && { echo "Built $APP"; exit 0; }
if pgrep -x DiffMark >/dev/null; then osascript -e 'quit app "DiffMark"'; for i in {1..30}; do pgrep -x DiffMark >/dev/null || break; sleep 0.5; done; pgrep -x DiffMark >/dev/null && { echo "DiffMark is still open (unsaved changes?). Install stopped."; exit 1; }; fi
rm -rf /Applications/DiffMark.app
cp -R $APP /Applications/DiffMark.app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/DiffMark.app
/Applications/DiffMark.app/Contents/MacOS/DiffMark --set-defaults
echo "Installed /Applications/DiffMark.app"
