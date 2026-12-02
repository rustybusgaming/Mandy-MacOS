#!/bin/bash
# Builds and runs depth_uav_planes_test.cpp (no GPU, no game, any host with clang++) with UBSan in trap mode (no
# sanitizer runtime needed); exit 0 when every check passes.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
out="${TMPDIR:-/tmp}/depth_uav_planes_test.$$"
trap 'rm -f "$out"' EXIT
clang++ -std=c++20 -O1 -g -fsanitize=undefined -fsanitize-trap=undefined -Wall -Wextra -Werror -I"$here/../src" \
    "$here/depth_uav_planes_test.cpp" -o "$out"
"$out"
