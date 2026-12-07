#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-only
set -eu
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
MODE=${1:-plain}
case "$MODE" in
    plain) SAN="" ;;
    asan) SAN="-fsanitize=address,undefined -fno-sanitize-recover=undefined" ;;
    *) echo "usage: $0 [plain|asan]" >&2; exit 2 ;;
esac
OUT="build/reorder_queue_$MODE"
mkdir -p "$OUT"
xcrun clang -std=c11 -g -O1 -fno-omit-frame-pointer $SAN \
    -Ibuild/chiaki-dist/include \
    Tests/reorder_queue_test.c build/chiaki-dist/src/reorderqueue.c \
    -o "$OUT/reorder_queue_test"
export ASAN_OPTIONS=${ASAN_OPTIONS:-detect_leaks=0:halt_on_error=1}
export UBSAN_OPTIONS=${UBSAN_OPTIONS:-print_stacktrace=1:halt_on_error=1}
"$OUT/reorder_queue_test"
# Exercise the archive the app links as well as the instrumented source above.
xcrun clang -std=c11 -g -O1 -fno-omit-frame-pointer $SAN \
    -Ibuild/chiaki-dist/include \
    Tests/reorder_queue_test.c build/chiaki-dist/lib/libchiaki.a \
    -o "$OUT/reorder_queue_linked_test"
"$OUT/reorder_queue_linked_test"
