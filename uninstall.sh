#!/bin/sh
# Uninstall only the standalone server, leaving editors and Moil intact.
set -eu

main() {
    prefix=${PREFIX:-"$HOME/.local"}
    case "$prefix" in /*) ;; *) echo 'PREFIX must be an absolute directory.' >&2; exit 1 ;; esac
    target="$prefix/bin/mois-lsp"
    if [ -L "$target" ] || { [ -e "$target" ] && [ ! -f "$target" ]; }; then
        printf 'Refusing to remove a symlink or non-file at %s\n' "$target" >&2
        exit 1
    fi
    if [ -f "$target" ]; then
        rm "$target"
        printf 'Removed %s\n' "$target"
    else
        printf 'Already absent: %s\n' "$target"
    fi
}

main "$@"
