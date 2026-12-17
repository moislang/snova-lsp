#!/bin/sh
# Standalone installer for macOS Apple Silicon. Requires authenticated GitHub CLI.
set -eu
fail() { echo "$*" >&2; exit 1; }
[ "$(uname -sm)" = "Darwin arm64" ] || fail "Requires macOS ARM64"
cli=${VSCODE_CLI:-code}
if ! command -v "$cli" >/dev/null 2>&1 && [ "$cli" = code ]; then
    cli="/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"
fi
command -v "$cli" >/dev/null 2>&1 || fail "Set VSCODE_CLI to the VS Code CLI executable"
plugin=snovalang.vsix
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
bca8a054964c03148e84671f8a8a97cb1a53b867cf67f51bfcec2393d5f1f8a4  editors/$plugin
f45d05e946d9d73904fae976c549b71b3a75552d2595d3fdc628fc63e75cc81c  $archive
EOF
tar -xzf "$archive" mois-lsp VERSION
[ "$(cat VERSION)" = 1.1.0 ]
./mois-lsp --self-test </dev/null
"$cli" "$@" --install-extension "$stage/editors/$plugin" --force
"$cli" "$@" --list-extensions --show-versions | grep -Fix 'aggitech.snovalang@1.0.1' ||
    fail "VS Code did not report the expected extension version"
mv -f "$stage/mois-lsp" "$server"
echo "Restart VS Code. Moi LSP 1.1.0 installed at $server"
