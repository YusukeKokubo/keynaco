#!/usr/bin/env bash
# keynaco をビルドして /Library/Input Methods にインストールする。リポジトリ root から実行。
#   ./scripts/deploy.sh          # Release（普段使い）
#   ./scripts/deploy.sh debug    # Debug（普段の IME を入れ替えて実アプリで調べるときだけ。sandbox は with_sandbox.sh）
#
# 実際のコピー・再署名・再起動は scheme の post-action が行い、KEYNACO_INSTALL=YES のビルドでだけ動く。
# シェルから直接 /Library/Input Methods の .app へ cp すると Operation not permitted で中途半端に壊れるため、
# コピーは xcodebuild の中に置いとる。
set -euo pipefail
cd "$(dirname "$0")/.."

case "$(echo "${1:-release}" | tr '[:upper:]' '[:lower:]')" in
  release) CONFIG=Release ;;
  debug) CONFIG=Debug ;;
  *) echo "usage: $0 [release|debug]" >&2; exit 2 ;;
esac

DEST_DIR="/Library/Input Methods"
# ACL が無いと post-action の rm -rf が中身だけ消して外枠が残り、keynaco.app/keynaco.app の二重構造で起動不能になる。
if ! ls -le -d "$DEST_DIR" | grep -q "$(whoami) allow"; then
  echo "ACL がない。別ターミナルで一度だけ実行してから再実行する:" >&2
  echo "  sudo chmod +a \"\$(whoami) allow list,add_file,search,add_subdirectory,delete_child,delete,read,write,execute\" \"$DEST_DIR\"" >&2
  exit 1
fi

started_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
xcodebuild build -quiet -scheme keynaco -configuration "$CONFIG" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO \
  KEYNACO_INSTALL=YES

plist="$DEST_DIR/keynaco.app/Contents/Info.plist"
built_at=$(/usr/libexec/PlistBuddy -c 'Print :KeynacoBuildTime' "$plist")
if [[ "$built_at" < "$started_at" ]]; then
  echo "インストールされとらん（入っとるのは $built_at のビルド）。post-action の KEYNACO_INSTALL ガードを確認する" >&2
  exit 1
fi
installed=$(/usr/libexec/PlistBuddy -c 'Print :KeynacoBuildCommit' "$plist")
# 起動は macOS に任せる（次の入力で IMK が起こす）。ここで `open` すると IMK 経由でない起動になり、
# 各アプリが IME に接続できずアプリ再起動が要るようになった（2026-12-03）。
echo "installed $CONFIG ($installed)。次の入力で macOS が起動する"
