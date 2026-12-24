#!/bin/sh
# Exercise host selection and publication without requiring cross toolchains.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
work=$(cd "$work" && pwd)
export MOIL_SOURCE="$work/compiler" MOIL="$work/bin/moil"
export PATH="$work/bin:$PATH"
mkdir -p "$work/bin" "$work/server/scripts" "$MOIL_SOURCE/bootstrap/runtime" \
    "$MOIL_SOURCE/bootstrap/src/pipeline" "$MOIL_SOURCE/bootstrap/library"
cp scripts/platform scripts/build-server scripts/version scripts/library-index.awk "$work/server/scripts/"
cp -R src runtime VERSION "$work/server/"
cd "$work/server"
echo 'let text = Host.readFile(path)' > "$MOIL_SOURCE/bootstrap/runtime/Host.moi"
echo bootstrap/runtime/Host.moi > "$MOIL_SOURCE/bootstrap/runtime-modules.list"
echo 'func emptyCompilerScope() {}' > "$MOIL_SOURCE/bootstrap/src/pipeline/CompilationPipeline.moi"
echo 'package example' > "$MOIL_SOURCE/bootstrap/library/Sample.moi"
touch "$MOIL_SOURCE/bootstrap/compiler-modules.list" "$MOIL_SOURCE/NOTICE" "$MOIL_SOURCE/bootstrap/NOTICE"
cat > "$work/bin/uname" <<'EOF'
#!/bin/sh
case "$1" in -s) echo "$system";; -m) echo "$machine";; *) exit 1;; esac
EOF
cat > "$MOIL" <<'EOF'
#!/bin/sh
set -eu
test "$MOIS_NATIVE_SELF_BUILD" = 1
case "$2" in
    */linux-aarch64.s) test "$4" = aarch64-unknown-linux-gnu ;;
    */linux-x86_64.s) test "$4" = x86_64-unknown-linux-gnu ;;
    *) test "$*" = "server.moi server.s native${target:+ $target}" ;;
esac
grep -q 'LspInput.isStream' bootstrap/runtime/Host.moi
touch "$2"
EOF
cat > "$work/bin/as" <<'EOF'
#!/bin/sh
set -eu
test -f server.s
case "$system" in
    Linux) test "$*" = 'server.s -o server.o' ;;
    Darwin) test "$*" = '-arch arm64 server.s -o server.o' ;;
esac
touch server.o
EOF
cat > "$work/bin/ld" <<'EOF'
#!/bin/sh
set -eu
test -f server.o
case "$system" in
    Linux) test "$*" = '-static -e _start server.o -o mois-lsp' ;;
    Darwin) test "$*" = '-arch arm64 -platform_version macos 15 15 -syslibroot 15 -lSystem -e _main server.o -o mois-lsp' ;;
esac
printf '%s\n' '#!/bin/sh' 'test "$1" = --self-test && test "$fail" = no' > mois-lsp
chmod +x mois-lsp
EOF
printf '%s\n' '#!/bin/sh' 'echo 15' > "$work/bin/xcrun"
chmod +x "$work/bin/"*
export system machine target fail
fail=no
verify() {
    system=$1 machine=$2 target=$4
    test "$(sh scripts/platform)" = "$3"
    sh scripts/build-server
    test -x build/mois-lsp
}
export MOIS_LSP_EMIT_LINUX=1
verify Darwin arm64 darwin-aarch64 ''
test -f build/linux-aarch64.s && test -f build/linux-x86_64.s
unset MOIS_LSP_EMIT_LINUX
verify Linux aarch64 linux-aarch64 aarch64-unknown-linux-gnu
verify Linux x86_64 linux-x86_64 x86_64-unknown-linux-gnu
echo previous > build/mois-lsp
fail=yes
if sh scripts/build-server; then exit 1; fi
test "$(cat build/mois-lsp)" = previous
system=Linux machine=riscv64 fail=no
if sh scripts/build-server 2>error; then exit 1; fi
grep -q 'Linux-riscv64' error
test "$(cat build/mois-lsp)" = previous
echo 'PASS build host selection and failed rebuild preservation'
