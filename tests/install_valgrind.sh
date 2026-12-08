#!/bin/sh
set -eu

prefix=${1:-/usr/local}
source_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
build_dir=$(mktemp -d -t zhtml2pdf-valgrind.XXXXXXXX)
trap 'rm -r "$build_dir"' EXIT
trap 'exit 1' HUP INT TERM

curl --fail --location --silent --show-error \
    https://sourceware.org/pub/valgrind/valgrind-3.28.0.tar.bz2 \
    --output "$build_dir/valgrind.tar.bz2"
echo "9f7a18d128f05d3a80fea53e6953f34aad7200a425ceaee46099a8a798a7dd9c  $build_dir/valgrind.tar.bz2" |
    sha256sum --check --strict
tar -xjf "$build_dir/valgrind.tar.bz2" -C "$build_dir"
cd "$build_dir/valgrind-3.28.0"
patch -p1 < "$source_dir/valgrind-pidfd.patch"
patch -p1 < "$source_dir/valgrind-tls-ownership.patch"
./configure --prefix="$prefix"
make -j2
make install
cc -O2 -pthread -I"$prefix/include" "$source_dir/valgrind-tls-ownership.c" \
    -o "$build_dir/tls-ownership"
for mode in live lost malformed; do
    if "$prefix/bin/valgrind" --default-suppressions=no --error-exitcode=99 \
        --leak-check=full --show-leak-kinds=definite,indirect,possible \
        "$build_dir/tls-ownership" "$mode" > "$build_dir/$mode.log" 2>&1; then
        status=0
    else
        status=$?
    fi
    expected=99
    if [ "$mode" = live ]; then expected=0; fi
    cat "$build_dir/$mode.log"
    if [ "$status" != "$expected" ] || ! grep -q 'TLS ownership:' "$build_dir/$mode.log"; then
        echo "TLS ownership regression failed: $mode (exit $status)" >&2
        exit 1
    fi
done
