#!/bin/sh
# Exercise the streamed installer from an empty working directory.
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
testdir=$(mktemp -d "${TMPDIR:-/tmp}/mois-install-test.XXXXXXXX")
trap 'rm -rf "$testdir"' EXIT
export PREFIX="$testdir/custom prefix" TMPDIR="$testdir/tmp"
mkdir "$TMPDIR"
cd "$testdir"
server="$PREFIX/bin/mois-lsp"
mkdir -p "$PREFIX/bin" mocks
printf 'existing server\n' > "$server"
printf 'unrelated CLI\n' > "$PREFIX/bin/moil"

# A corrupt download must fail before extraction or replacement.
cat >mocks/curl <<'MOCK'
#!/bin/sh
while [ "$1" != -o ]; do shift; done
printf 'invalid archive' > "$2"
MOCK
chmod +x mocks/curl
if PATH="$testdir/mocks:$PATH" sh <"$root/install.sh" 2>failure.log; then exit 1; fi
grep -q 'SHA-256 mismatch' failure.log
grep -q 'existing server' "$server"
test -z "$(ls -A "$TMPDIR")"

sh <"$root/install.sh"
"$server" --self-test
sh "$root/tests/drive.sh" "$server"
sh <"$root/uninstall.sh"
sh <"$root/uninstall.sh"
test ! -e "$server"
grep -q 'unrelated CLI' "$PREFIX/bin/moil"
echo 'PASS standalone install and uninstall'
