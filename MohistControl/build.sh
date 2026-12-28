#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/Yggdrasil.app"
BUILD_DIR="$(mktemp -d /private/tmp/yggdrasil-build.XXXXXX)"
export COPYFILE_DISABLE=1
trap 'rm -rf "$BUILD_DIR"' EXIT
CONTENTS="$BUILD_DIR/Yggdrasil.app/Contents"
HELPERS="$CONTENTS/Helpers"
STATUS="$HELPERS/YggdrasilServerStatus.app/Contents"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$STATUS/MacOS" "$STATUS/Resources"

FRPC="${YGGDRASIL_FRPC:-}"
if [[ -n "$FRPC" && "$FRPC" != /* ]]; then FRPC="$PWD/$FRPC"; fi
cd "$ROOT/Sources"
options=(-module-cache-path "$BUILD_DIR/modules" -O -swift-version 5 -parse-as-library
         -target arm64-apple-macosx14.0 -file-prefix-map "$ROOT=." -debug-prefix-map "$ROOT=.")
shared=(ServerHostProtocol.swift ServerRuntime.swift ServerRestart.swift)

echo "==> compiling detached server host"
swiftc "${options[@]}" "${shared[@]}" ServerHostMain.swift FrpManager.swift PanelHTTP.swift -o "$HELPERS/YggdrasilServerHost"

echo "==> compiling status bar helper"
swiftc "${options[@]}" "${shared[@]}" Design.swift Moderation.swift ServerStatusItem.swift MinecraftStatus.swift -o "$STATUS/MacOS/YggdrasilServerStatus"
cp "$ROOT/StatusItem-Info.plist" "$STATUS/Info.plist"
cp "$ROOT/Resources/"{Silver-0.png,AppIcon.icns} "$STATUS/Resources/"

echo "==> compiling SwiftUI app"
swiftc "${options[@]}" "${shared[@]}" \
  App.swift ValuePicker.swift PanelHTTP.swift ServerController.swift VersionManager.swift InstalledCore.swift SourceManager.swift \
  ModManager.swift WorldManager.swift PlayerManager.swift PlayerTime.swift PlayerSkin.swift Moderation.swift ConsoleText.swift SettingsStore.swift Design.swift Relic.swift SilverRenderer.swift Exhibit.swift ContentView.swift \
  ModsView.swift SourcesView.swift PlayersView.swift WorldSettingsView.swift FrpManager.swift \
  FrpSettingsView.swift ServerIconManager.swift -o "$CONTENTS/MacOS/Yggdrasil"
cp "$ROOT/Info.plist" "$CONTENTS/Info.plist"
cp "$ROOT/Resources/"{AppIcon-1024.png,AppIcon.icns,Silver-*.png,Silver.metal} "$CONTENTS/Resources/"
cp "$ROOT/../LICENSE" "$CONTENTS/Resources/LICENSE.txt"
if [ -n "$FRPC" ]; then
  if [ ! -x "$FRPC" ]; then echo "YGGDRASIL_FRPC is not executable" >&2; exit 1; fi
  cp "$FRPC" "$HELPERS/frpc"
fi
printf 'APPL????' > "$CONTENTS/PkgInfo"
codesign --force --sign - "$HELPERS/YggdrasilServerHost"
if [ -x "$HELPERS/frpc" ]; then
  codesign --force --sign - "$HELPERS/frpc"
fi
codesign --force --sign - "$HELPERS/YggdrasilServerStatus.app"
codesign --force --sign - "$BUILD_DIR/Yggdrasil.app"
codesign --verify --deep --strict "$BUILD_DIR/Yggdrasil.app"
if [ -e "$APP" ]; then
  mv "$APP" "$BUILD_DIR/previous.app"
fi
mv "$BUILD_DIR/Yggdrasil.app" "$APP"
echo "==> built $APP"
