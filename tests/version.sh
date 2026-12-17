#!/bin/sh
set -eu
validate=$(pwd)/scripts/version
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
for version in 0.1.0 1.2.3 2.0.0-rc.1 2.0.0-beta.2 2.0.0-alpha.1; do
    echo "$version" > VERSION
    test "$("$validate" "v$version")" = "$version"
    if "$validate" v9.9.9 2>/dev/null; then exit 1; fi
done
for version in '' v1.0.0 1.2 1.2.03 1.0.0-rc.01 '1.2.3/extra' '1.2.3
4.5.6'; do
    printf '%s\n' "$version" > VERSION
    if "$validate" 2>/dev/null; then exit 1; fi
done
echo 'PASS version checks'
