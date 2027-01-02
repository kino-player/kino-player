#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
KINO_ROOT=${KINO_ROOT:-$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)}
GARNET_ROOT=${GARNET_ROOT:-/Users/stephenbelanger/Code/crystal/garnet}

STDLIB=$(crystal env CRYSTAL_PATH)
STDLIB=${STDLIB#lib:}

SEARCH="$STDLIB"
for dir in "$KINO_ROOT"/kino*/src "$KINO_ROOT"/melody-bay/src; do
  [ -d "$dir" ] && SEARCH="$SEARCH:$dir"
done
for dir in "$GARNET_ROOT"/*/src; do
  [ -d "$dir" ] && SEARCH="$SEARCH:$dir"
done
[ -d "$GARNET_ROOT/engine/lib" ] && SEARCH="$SEARCH:$GARNET_ROOT/engine/lib"

LINK_FLAGS=""
if [ "$(uname -s)" = "Darwin" ]; then
  LINK_FLAGS="--link-flags=-fuse-ld=ld"
fi

if [ "${1:-}" = "--spec" ]; then
  shift
  CRYSTAL_PATH="$SEARCH" crystal spec -Dexecution_context $LINK_FLAGS "$SCRIPT_DIR/spec" "$@"
elif [ "${1:-}" = "--build-only" ]; then
  shift
  OUT="${1:-$SCRIPT_DIR/kino-player}"
  CRYSTAL_PATH="$SEARCH" crystal build --release -Dexecution_context $LINK_FLAGS -o "$OUT" "$SCRIPT_DIR/main.cr"
  echo "Built $OUT"
else
  CRYSTAL_PATH="$SEARCH" crystal run --release -Dexecution_context $LINK_FLAGS "$SCRIPT_DIR/main.cr" -- "$@"
fi
