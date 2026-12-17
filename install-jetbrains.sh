#!/bin/sh
# Standalone installer for macOS Apple Silicon. Requires authenticated GitHub CLI.
set -eu
fail() { echo "$*" >&2; exit 1; }
[ "$(uname -sm)" = "Darwin arm64" ] || fail "Requires macOS ARM64"
base="$HOME/Library/Application Support/JetBrains"
profile=${JETBRAINS_PROFILE:-}
if [ -z "$profile" ]; then
    for dir in "$base"/*20[0-9][0-9].[0-9]*; do
        [ -d "$dir" ] || continue
        [ -z "$profile" ] || fail "Multiple IDEs found. Set JETBRAINS_PROFILE to one of: $(ls -1d "$base"/*20[0-9][0-9].[0-9]* | sed 's|.*/||')"
        profile=${dir##*/}
    done
fi
case "$profile" in ''|*/*|.|..) fail "Set JETBRAINS_PROFILE to the IDE profile name" ;; esac
[ -d "$base/$profile" ] || fail "Open your IDE once and close it before installing"
echo "$profile" | grep -Eq '(^|[^0-9])(2025\.[2-9]|202[6-9]\.[0-9]|20[3-9][0-9]\.[0-9])$' ||
    fail "Requires a JetBrains IDE 2025.2+ with LSP and TextMate support"
plugins="$base/$profile/plugins"
target="$plugins/snovalang-jetbrains"
plugin=snovalang-jetbrains.zip
bin="$HOME/.local/bin"
server="$bin/mois-lsp"
[ ! -L "$server" ] && { [ ! -e "$server" ] || [ -f "$server" ]; } || fail "Check $server"
mkdir -p "$bin"
stage=$(mktemp -d "$bin/.moi-update.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM
cd "$stage"
archive=mois-lsp-darwin-aarch64.tar.gz
repo=moislang/snova-lsp
gh run download 49975616192 -R "$repo" -n editor-plugins -D editors
gh release download v1.1.0 -R "$repo" -p "$archive"
shasum -a 256 -c <<EOF
2cbf1506d63bb224bbb28c05aa1b25d45ed786151c0484225f52d37ddc05f1f8  editors/$plugin
f45d05e946d9d73904fae976c549b71b3a75552d2595d3fdc628fc63e75cc81c  $archive
EOF
tar -xzf "$archive" mois-lsp VERSION
[ "$(cat VERSION)" = 1.1.0 ]
./mois-lsp --self-test </dev/null
unzip -q "editors/$plugin"
jar=snovalang-jetbrains/lib/snovalang-jetbrains-1.0.1.jar
unzip -p "$jar" META-INF/plugin.xml | grep -Fq '<id>io.github.snovalang</id>' ||
    fail "Unexpected JetBrains plugin"
mkdir -p "$plugins"
backup=$(mktemp -d "$base/$profile/moi-backup.XXXXXXXX")
echo "Backup: $backup"
rollback() {
    if [ ! -d "$stage/snovalang-jetbrains" ]; then mv "$target" "$stage/failed"; fi
    if [ -e "$backup/previous" ] || [ -L "$backup/previous" ]; then
        mv "$backup/previous" "$target"
    fi
    rm -rf "$stage"
}
trap rollback EXIT
if [ -e "$target" ] || [ -L "$target" ]; then mv "$target" "$backup/previous"; fi
mv snovalang-jetbrains "$target"
mv -f "$stage/mois-lsp" "$server"
trap 'rm -rf "$stage"' EXIT
echo "Installed Snovalang 1.0.1 in $profile. Restart the IDE. Moi LSP 1.1.0 installed at $server"
