#!/usr/bin/env bash
# 普段使いの IME・履歴・学習データに触らずに sandbox（デバッグソケット）を起動し、渡したコマンドを実行して片付ける。
#   ./scripts/with_sandbox.sh python3 scripts/test_marked_text_sandbox.py
#   ./scripts/with_sandbox.sh python3 scripts/debug_ime.py kanzi
#
# Debug ビルドのコピーを、別の Bundle ID（UserDefaults の保存先が分かれる）・一時フォルダのデータ置き場・
# 一時フォルダのソケットで動かす。IME としては登録しない。実行ファイル名も変えるのは、deploy の
# `pkill -x keynaco` と互いに巻き込まれないため。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# -eq 0 ]; then echo "usage: $0 <command> [args...]" >&2; exit 2; fi

NAME=keynaco-sandbox
BUNDLE_ID=com.yusuke.keynaco-sandbox
BUILD_DIR="$ROOT/build/sandbox"
mkdir -p "$BUILD_DIR"
# 並べて実行したとき、同じ場所への同時ビルドは失敗するため順番に通す。
if ! (cd "$ROOT" && lockf -k "$BUILD_DIR/build.lock" xcodebuild build -quiet -scheme keynaco -configuration Debug -destination "platform=macOS" \
  -derivedDataPath "$BUILD_DIR" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO) > "$BUILD_DIR/build.log" 2>&1; then
  grep -E 'error:' "$BUILD_DIR/build.log" >&2 || tail -20 "$BUILD_DIR/build.log" >&2
  echo "ビルド失敗。全文: $BUILD_DIR/build.log" >&2
  exit 1
fi

# Unix ソケットのパスは 104 バイトまでなので、長い $TMPDIR ではなく /tmp に置く。
WORK="$(mktemp -d /tmp/keynaco-sandbox.XXXXXX)"
PID=""
cleanup() {
  if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true; fi
  rm -rf "$WORK"
  defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM

APP="$WORK/$NAME.app"
PLIST="$APP/Contents/Info.plist"
cp -Rc "$BUILD_DIR/Build/Products/Debug/keynaco.app" "$APP"
mv "$APP/Contents/MacOS/keynaco" "$APP/Contents/MacOS/$NAME"
for key in InputMethodConnectionName InputMethodServerControllerClass ComponentInputModeDict \
  TISIntendedLanguage tsInputMethodCharacterRepertoireKey; do
  /usr/libexec/PlistBuddy -c "Delete :$key" "$PLIST"
done
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$PLIST"
plutil -replace CFBundleExecutable -string "$NAME" "$PLIST"
plutil -replace KeynacoSandboxOnly -bool true "$PLIST"
plutil -replace KeynacoBuildCommit -string "$(git -C "$ROOT" rev-parse --short HEAD)" "$PLIST"
plutil -replace KeynacoBuildTime -string "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$PLIST"
# entitlements を付けずに署名し直す。App Sandbox が有効だと、下の環境変数で置き場を変えられない。
codesign --force --deep --sign - "$APP" 2>/dev/null

mkdir -p "$WORK/home/Library/Application Support" "$WORK/tmp"
export TMPDIR="$WORK/tmp/"
# 置き場の切り替えが漏れたときに本人のデータへ届かないよう、読み書きを OS に拒否させる。
REAL_DATA="$HOME/Library/Application Support/keynaco"
CFFIXED_USER_HOME="$WORK/home" sandbox-exec -D "REAL_DATA=$REAL_DATA" \
  -p '(version 1)(allow default)(deny file* (subpath (param "REAL_DATA")))' "$APP/Contents/MacOS/$NAME" > "$WORK/app.log" 2>&1 &
PID=$!
for _ in $(seq 100); do
  [ -S "$TMPDIR/keynaco-debug.sock" ] && break
  if ! kill -0 "$PID" 2>/dev/null; then break; fi
  sleep 0.1
done
if [ ! -S "$TMPDIR/keynaco-debug.sock" ]; then
  echo "sandbox が起動しない" >&2; cat "$WORK/app.log" >&2; exit 1
fi

"$@"
