#!/bin/zsh
# 만들기
#   ./build.sh          이 Mac에서 쓸 판: bin/ntb(명령줄) + dist/<앱 이름>.app
#   ./build.sh --dist   나눠 줄 판: release/<앱 이름>.app + release/*.zip
#                       (Apple 칩·인텔 Mac 모두, macOS 13부터, 개인 인증서 없이 서명, 공증 없음)
# 앱 이름은 config/app.json의 name 한 곳만 고치면 됩니다(지금은 가제).
set -euo pipefail
cd "${0:A:h}"

DIST=0
[[ "${1:-}" == "--dist" ]] && DIST=1

conf() { /usr/bin/plutil -extract "$1" raw -o - config/app.json; }
NAME="$(conf name)"
BUNDLE_ID="$(conf bundleId)"
VERSION="$(conf version)"
SLUG="numbers-textbook-maker"
SWIFT=(swiftc -swift-version 5 -O -framework PDFKit -framework AppKit)
APP_SRC=(Sources/Engine/*.swift Sources/App/*.swift)

mkdir -p bin dist build
if (( DIST )); then
  OUT="release"
  APP="$OUT/$NAME.app"
  mkdir -p "$OUT"
  echo "· 앱 (Apple 칩 + 인텔)"
  for a in arm64 x86_64; do
    "${SWIFT[@]}" -framework WebKit -target "$a-apple-macos13.0" -o "build/ntb-app-$a" "${APP_SRC[@]}"
  done
  lipo -create -output build/ntb-app-universal build/ntb-app-arm64 build/ntb-app-x86_64
  BIN=build/ntb-app-universal
else
  OUT="dist"
  APP="$OUT/$NAME.app"
  echo "· 명령줄 엔진"
  "${SWIFT[@]}" -o bin/ntb Sources/Engine/*.swift Sources/CLI/main.swift
  echo "· 앱"
  "${SWIFT[@]}" -framework WebKit -o build/ntb-app "${APP_SRC[@]}"
  BIN=build/ntb-app
fi

# 예전 이름으로 만든 앱이 남아 있으면 지웁니다(이 프로젝트 앱만).
for old in $OUT/*.app(N); do
  [[ "$old" != "$APP" ]] && /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$old/Contents/Info.plist" 2>/dev/null | grep -qx "$BUNDLE_ID" && rm -rf "$old"
done
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ntb-app"
cp -R web "$APP/Contents/Resources/web"
find "$APP/Contents/Resources/web" -name ".DS_Store" -delete

# 아이콘
if [[ ! -f build/AppIcon.icns || tools/make_icon.swift -nt build/AppIcon.icns ]]; then
  echo "· 아이콘"
  rm -rf build/AppIcon.iconset && mkdir -p build/AppIcon.iconset
  swift tools/make_icon.swift build/icon-1024.png >/dev/null
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon-1024.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon-1024.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleExecutable</key><string>ntb-app</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.education</string>
  <key>NSAppleEventsUsageDescription</key><string>쪽 그림을 Numbers 시트에 넣고, PPT·Word 파일을 Keynote·Pages로 PDF로 바꾸려면 이 앱들을 다룰 권한이 필요합니다.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>PDF</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>com.adobe.pdf</string></array>
  </dict><dict>
    <key>CFBundleTypeName</key><string>그림</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>public.image</string></array>
  </dict><dict>
    <key>CFBundleTypeName</key><string>슬라이드·문서</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>org.openxmlformats.presentationml.presentation</string><string>com.microsoft.powerpoint.ppt</string><string>com.apple.keynote.key</string><string>org.openxmlformats.wordprocessingml.document</string><string>com.microsoft.word.doc</string><string>com.apple.iwork.pages.sffpages</string><string>com.apple.pages.sffpages</string><string>public.rtf</string></array>
  </dict><dict>
    <key>CFBundleTypeName</key><string>폴더</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key><array><string>public.folder</string></array>
  </dict></array>
</dict></plist>
PLIST

if (( DIST )); then
  # 나눠 줄 판: 개인 인증서(이름·메일이 들어 있음)를 쓰지 않고 서명합니다. 공증은 하지 않습니다.
  codesign --force --deep --options runtime --entitlements config/app.entitlements --sign - "$APP"
  codesign --verify --deep --strict "$APP"
  ZIP="$OUT/$SLUG-$VERSION-mac.zip"
  STAGE="build/stage/$NAME $VERSION"
  rm -rf build/stage "$ZIP" && mkdir -p "$STAGE"
  ditto "$APP" "$STAGE/$NAME.app"
  cp "docs/읽어 주세요.txt" "$STAGE/읽어 주세요.txt"
  ditto -c -k --keepParent "$STAGE" "$ZIP"
  rm -rf build/stage
  (cd "$OUT" && shasum -a 256 "${ZIP:t}" > "${ZIP:t}.sha256")
  echo "완성: $ZIP  (v$VERSION)"
  cat "$ZIP.sha256"
  exit 0
fi

# 이 Mac에서 쓸 판: 개발자 인증서가 있으면 그것으로(다시 만들어도 Numbers 권한이 유지됨), 없으면 이 Mac 전용 서명.
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/{print $2; exit}')"
if [[ -n "$IDENTITY" ]]; then
  codesign --force --deep --options runtime --entitlements config/app.entitlements --sign "$IDENTITY" "$APP" 2>&1 | grep -v "replacing existing signature" || true
  echo "· 서명: 개발자 인증서"
else
  codesign --force --deep --sign - "$APP"
  echo "· 서명: 이 Mac 전용"
fi
codesign --verify --deep "$APP"
echo "완성: $APP  (v$VERSION)"
