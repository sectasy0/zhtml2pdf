#!/bin/sh
set -eu

version=3.0.1
checksum=08ce3d18efdd09b8b3488779b97509f83cc181e09a5a4cd8162ac08d77266600
prefix=${1:-/usr/local}
work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

curl --fail --location --silent --show-error \
    "https://github.com/lexbor/lexbor/archive/refs/tags/v${version}.tar.gz" \
    --output "$work_dir/lexbor.tar.gz"
if sha256sum --version >/dev/null 2>&1; then
    actual_checksum=$(sha256sum "$work_dir/lexbor.tar.gz")
elif command -v shasum >/dev/null 2>&1; then
    actual_checksum=$(shasum -a 256 "$work_dir/lexbor.tar.gz")
else
    echo "Neither sha256sum nor shasum is available" >&2
    exit 1
fi
actual_checksum=${actual_checksum%% *}
if [ "$actual_checksum" != "$checksum" ]; then
    echo "Lexbor source checksum mismatch: $actual_checksum" >&2
    exit 1
fi
tar -xzf "$work_dir/lexbor.tar.gz" -C "$work_dir"

cmake -S "$work_dir/lexbor-${version}" -B "$work_dir/build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$prefix" \
    -DCMAKE_INSTALL_LIBDIR=lib \
    -DCMAKE_INSTALL_INCLUDEDIR=include \
    -DCMAKE_INSTALL_FULL_LIBDIR="$prefix/lib" \
    -DCMAKE_INSTALL_FULL_INCLUDEDIR="$prefix/include" \
    -DLEXBOR_BUILD_SHARED=ON \
    -DLEXBOR_BUILD_STATIC=OFF
cmake --build "$work_dir/build" --parallel 2
cmake --install "$work_dir/build"
