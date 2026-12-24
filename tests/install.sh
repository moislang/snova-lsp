#!/bin/sh
# Exercise the streamed installer against the exact release artifact before upload.
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
testdir=$(mktemp -d "${TMPDIR:-/tmp}/mois-install-test.XXXXXXXX")
trap 'rm -rf "$testdir"' EXIT
export PREFIX="$testdir/custom prefix" TMPDIR="$testdir/tmp" DIST="$root/dist"
mkdir "$TMPDIR"
cd "$testdir"
server="$PREFIX/bin/mois-lsp"
mkdir -p "$PREFIX/bin" mocks
printf 'existing server\n' > "$server"
printf 'unrelated CLI\n' > "$PREFIX/bin/moil"
export PATH="$testdir/mocks:$PATH"
cat >mocks/curl <<'MOCK'
#!/bin/sh
set -eu
while [ "$1" != -o ]; do shift; done
[ "$3" = "https://github.com/moislang/snova-lsp/releases/$EXPECTED/${3##*/}" ] || exit 1
case "${3##*/}" in
    SHA256SUMS) cp "$DIST/SHA256SUMS" "$2"; printf 200 ;;
    mois-lsp-*.tar.gz)
        if [ "${CORRUPT:-}" = 1 ]; then printf 'invalid archive' > "$2"
        else cp "$DIST/${3##*/}" "$2"; fi ;;
    *) exit 1 ;;
esac
MOCK
chmod +x mocks/curl
unset MOIS_LSP_VERSION MOIS_LSP_BINARY MOIS_LSP_DOCKER
export EXPECTED=latest/download
if CORRUPT=1 sh <"$root/install.sh" 2>failure.log; then exit 1; fi
grep -q 'SHA-256 mismatch' failure.log
grep -q 'existing server' "$server"
test -z "$(ls -A "$TMPDIR")"
if EXPECTED=download/v9.9.9 MOIS_LSP_VERSION=v9.9.9 sh <"$root/install.sh" 2>failure.log; then exit 1; fi
grep -q 'Wrong LSP version' failure.log
grep -q 'existing server' "$server"
sh <"$root/install.sh"
cmp "$root/build/mois-lsp" "$server"
export MOIS_LSP_VERSION="v$(cat "$root/VERSION")"
export EXPECTED="download/$MOIS_LSP_VERSION"
sh <"$root/install.sh"
"$server" --self-test
sh "$root/tests/drive.sh" "$server"
sh <"$root/uninstall.sh"
sh <"$root/uninstall.sh"
test ! -e "$server"
grep -q 'unrelated CLI' "$PREFIX/bin/moil"
echo 'PASS standalone install and uninstall'
