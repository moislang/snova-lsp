#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
export PREFIX="$work/custom prefix" PATH="$work/tools:$PATH" MOIS_LSP_VERSION=1.2.3
unset MOIS_LSP_BINARY MOIS_LSP_DOCKER
mkdir tools
cat >tools/uname <<'EOF'
#!/bin/sh
case "$1" in -s) echo "$os" ;; -m) echo "$cpu" ;; esac
EOF
cat >tools/curl <<'EOF'
#!/bin/sh
while [ "$1" != -o ]; do shift; done
case "${3##*/}" in
    SHA256SUMS) cp SHA256SUMS "$2"; printf 200 ;;
    "$archive") cp "$archive" "$2" ;;
    *) exit 1 ;;
esac
EOF
chmod +x tools/*
printf '1.2.3\n' > VERSION
printf '#!/bin/sh\ntest "$1" = --self-test\n' > mois-lsp
chmod +x mois-lsp
export os cpu archive
target="$PREFIX/bin/mois-lsp"
for item in 'Linux x86_64 linux-x86_64' 'Linux arm64 linux-aarch64' 'Darwin arm64 darwin-aarch64'; do
    set -- $item
    os=$1 cpu=$2 archive=mois-lsp-$3.tar.gz
    tar -czf "$archive" mois-lsp VERSION
    printf 'dummy  unrelated.tar.gz\n' > SHA256SUMS
    if command -v sha256sum >/dev/null; then sha256sum "$archive"; else shasum -a 256 "$archive"; fi >> SHA256SUMS
    sh < "$root/install.sh"
    cmp mois-lsp "$target"
    tail -1 SHA256SUMS > duplicate
    cat duplicate >> SHA256SUMS
    if sh < "$root/install.sh"; then exit 1; fi
    cmp mois-lsp "$target"
done
os=Other cpu=riscv64
if sh < "$root/install.sh"; then exit 1; fi
unset MOIS_LSP_VERSION
MOIS_LSP_BINARY=mois-lsp sh < "$root/install.sh"
printf '#!/bin/sh\nexit 1\n' > bad
if MOIS_LSP_BINARY=bad sh < "$root/install.sh"; then exit 1; fi
cmp mois-lsp "$target"
sh < "$root/uninstall.sh"
test ! -e "$target"
echo 'PASS portable installation'
