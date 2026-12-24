#!/bin/sh
# Standalone installer. Keep the entire download manifest in this file so
# an incomplete script piped to sh cannot start the installation.
set -eu

fail() {
    printf 'mois-lsp: %s\n' "$*" >&2
    exit 1
}

sha256() {
    if command -v sha256sum >/dev/null; then sha256sum "$1"
    elif command -v shasum >/dev/null; then shasum -a 256 "$1"
    else fail "Install sha256sum or shasum"; fi
}

container_launcher() {
    case "$platform" in
        linux-x86_64) arch=linux/amd64 ;;
        linux-aarch64) arch=linux/arm64 ;;
        *) fail "Choose linux-x86_64 or linux-aarch64 for Docker" ;;
    esac
    mkdir "$work/context"
    cp "$binary" "$work/context/server"
    cat > "$work/context/Dockerfile" <<'EOF'
FROM scratch
COPY --chmod=755 server /mois-lsp
ENTRYPOINT ["/mois-lsp"]
EOF
    image=$(docker build --network none --platform "$arch" -q "$work/context" </dev/null)
    printf '%s\n' "$image" | grep -Eq '^sha256:[a-f0-9]{64}$' || fail "Invalid Docker image ID"
    docker tag "$image" "mois-lsp:${image#sha256:}"
    printf '#!/bin/sh\nexec docker run --rm -i --network none --platform %s %s "$@"\n' "$arch" "$image" > "$work/launcher"
    binary="$work/launcher"
}

fetch() {
    url=$1
    name=$2
    digest=$3
    printf 'Downloading %s...\n' "$name" >&2
    curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 \
        -o "$work/$name.tar.gz" "$url"
    actual=$(sha256 "$work/$name.tar.gz")
    [ "${actual%% *}" = "$digest" ] || fail "SHA-256 mismatch for $name"
    mkdir "$work/$name"
    tar -xzf "$work/$name.tar.gz" --strip-components 1 -C "$work/$name"
}

cleanup() {
    if [ -n "$stage" ]; then rm -rf "$stage"; fi
    rm -rf "$work"
}

legacy_build() {
    # Preserve the last source installation until the first stable release.
    for tool in xcrun as ld; do
        command -v "$tool" >/dev/null || fail "Missing required tool: $tool"
    done
    server=ff5f3200754cf6b92e734f5bae2181f88e28283e
    compiler=cb7691fc9ceabe28c358f3233273bf8bf39720ad
    version=0.1.0-preview.6
    fetch "https://codeload.github.com/moislang/snova-lsp/tar.gz/$server" lsp \
        a0d686cdd3f7fd919daf1f633f86bdf78367698f1f2b4067b6507a4b122b04af
    fetch "https://codeload.github.com/moislang/moil/tar.gz/$compiler" source \
        075df75a5eaebd22c34a557b76132e242b92f9d3f753114735974c6daedb6b15
    fetch "https://github.com/moislang/moil/releases/download/v$version/moil-$version-darwin-aarch64.tar.gz" cli \
        3710cd408af25a92dcaf2ea5669ce44f5b56eaff6512cd29ec1abc7711131772

    MOIL="$work/cli/moil" MOIL_SOURCE="$work/source" sh "$work/lsp/scripts/build-server" </dev/null
}

main() {
    platform=unknown
    case "$(uname -s)-$(uname -m)" in
        Darwin-arm64|Darwin-aarch64) platform=darwin-aarch64 ;;
        Linux-x86_64|Linux-amd64) platform=linux-x86_64 ;;
        Linux-arm64|Linux-aarch64) platform=linux-aarch64 ;;
    esac
    container=${MOIS_LSP_DOCKER:-}
    if [ -n "$container" ]; then
        case "$container" in linux-x86_64|linux-aarch64) platform=$container ;; *) fail "Invalid Docker target" ;; esac
    fi
    bin=${PREFIX:-"$HOME/.local"}/bin
    case "$bin" in /*) ;; *) fail "PREFIX must be an absolute directory." ;; esac
    target="$bin/mois-lsp"
    if [ -L "$target" ] || { [ -e "$target" ] && [ ! -f "$target" ]; }; then
        fail "Refusing to replace a symlink or non-file at $target"
    fi
    stage=''
    work=$(mktemp -d "${TMPDIR:-/tmp}/mois-lsp.XXXXXXXX")
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM

    binary=${MOIS_LSP_BINARY:-}
    if [ -n "$binary" ]; then
        [ -z "${MOIS_LSP_VERSION:-}" ] || fail "Choose a binary or a version"
        [ -f "$binary" ] || fail "Cannot read local server: $binary"
        cp -- "$binary" "$work/local-server"
        binary="$work/local-server"
    else
        [ "$platform" != unknown ] || fail "Use MOIS_LSP_BINARY or MOIS_LSP_DOCKER=linux-x86_64 on this host"
        download
    fi
    if [ -n "$container" ]; then container_launcher; fi
    mkdir -p "$bin"
    stage=$(mktemp -d "$bin/.mois-lsp.XXXXXXXX")
    install -m 755 "$binary" "$stage/mois-lsp"
    "$stage/mois-lsp" --self-test </dev/null
    mv -f "$stage/mois-lsp" "$target"
    printf 'Installed %s\n' "$target"
    case ":$PATH:" in
        *":$bin:"*) ;;
        *) printf 'Add %s to PATH or set the server path in your editor.\n' "$bin" ;;
    esac
}

download() {
    release=${MOIS_LSP_VERSION:-}
    base=https://github.com/moislang/snova-lsp/releases
    if [ -n "$release" ]; then
        release=${release#v}
        case "$release" in ''|*[!0-9a-z.-]*) fail "Invalid LSP version" ;; esac
        printf '%s\n' "$release" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?$' || fail "Invalid LSP version"
        base="$base/download/v$release"
    else
        base="$base/latest/download"
    fi
    code=$(curl --proto '=https' --proto-redir '=https' -sSL --retry 3 \
        -w '%{http_code}' -o "$work/SHA256SUMS" "$base/SHA256SUMS")
    if [ "$code" = 404 ] && [ -z "$release" ]; then
        # A stable release missing its manifest must never trigger a downgrade.
        latest=$(curl --proto '=https' --proto-redir '=https' -sSL --retry 3 \
            -w '%{http_code}' -o /dev/null https://api.github.com/repos/moislang/snova-lsp/releases/latest)
        [ "$latest" = 404 ] || fail "Cannot verify the latest release manifest"
        [ "$platform" = darwin-aarch64 ] || fail "No stable release for $platform. Use MOIS_LSP_BINARY."
        legacy_build
        binary="$work/lsp/build/mois-lsp"
    else
        [ "$code" = 200 ] || fail "Cannot fetch release checksums (HTTP $code)"
        archive=mois-lsp-$platform.tar.gz
        digest=$(awk -v file="$archive" '$2 == file { if (NF != 2) exit 1; count++; print $1 } END { if (count != 1) exit 1 }' "$work/SHA256SUMS") ||
            fail "Expected one entry for $archive. Use MOIS_LSP_BINARY for local builds."
        curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 \
            -o "$work/$archive" "$base/$archive"
        actual=$(sha256 "$work/$archive")
        [ "${actual%% *}" = "$digest" ] ||
            fail "SHA-256 mismatch for $archive"
        tar -xzf "$work/$archive" -C "$work" mois-lsp VERSION
        if [ -n "$release" ]; then
            [ "$(cat "$work/VERSION")" = "$release" ] || fail "Wrong LSP version"
        fi
        binary="$work/mois-lsp"
    fi
}

main "$@"
