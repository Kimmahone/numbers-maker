#!/bin/zsh
# 끌어다 놓는 앱을 만듭니다. 결과: dist/넘버스 교과서 메이커.app
# 앱을 다시 만들면 macOS가 "Numbers 제어 허용"을 한 번 더 물을 수 있으니, 엔진이나 대화창을 고쳤을 때만 다시 만듭니다.
set -euo pipefail
cd "${0:A:h}"
./build.sh
APP="dist/넘버스 교과서 메이커.app"
rm -rf "$APP"
mkdir -p dist
osacompile -o "$APP" Sources/droplet.applescript
cp bin/ntb "$APP/Contents/Resources/ntb"
/usr/libexec/PlistBuddy -c "Add :NSAppleEventsUsageDescription string 'PDF 쪽 그림을 Numbers 시트에 넣으려면 Numbers 제어 권한이 필요합니다.'" "$APP/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Set :NSAppleEventsUsageDescription 'PDF 쪽 그림을 Numbers 시트에 넣으려면 Numbers 제어 권한이 필요합니다.'" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier kr.mahone.numbers-textbook-maker" "$APP/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string kr.mahone.numbers-textbook-maker" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP"
echo "$APP 완성"
