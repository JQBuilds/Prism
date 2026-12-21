#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
case "$#" in
    0) configuration=debug ;;
    1) configuration=$1 ;;
    *) printf '%s\n' "Usage: $0 [debug|release]" >&2; exit 64 ;;
esac
case "$configuration" in
    debug|release) exec swift build -c "$configuration" ;;
    *) printf '%s\n' "Usage: $0 [debug|release]" >&2; exit 64 ;;
esac
