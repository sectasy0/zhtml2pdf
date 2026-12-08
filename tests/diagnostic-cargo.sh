#!/bin/sh
set -eu
if [ "$1" = "--version" ] || [ "$1" = "-V" ]; then
    exec cargo-1.85 "$@"
fi
manifest="$(pwd)/Cargo.toml"
cd /tmp/zhtml2pdf-cargo
exec cargo-1.85 "$@" --manifest-path="$manifest" \
    --config profile.release.package.regex-syntax.opt-level=0
