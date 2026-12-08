#!/bin/sh
# Builds the browser the first time (and after browser.cpp changes), then runs it.
# What it fetches to build (pinned, so the same code every time):
#   litehtml  https://github.com/litehtml/litehtml   (HTML and CSS layout; BSD licence)
#   stb       https://github.com/nothings/stb        (stb_image.h, to read pictures; public domain)
# It needs: git, cmake, a C++ compiler (g++ or clang++), curl, fc-match (fontconfig).
LITEHTML_COMMIT=8cf3cbb41b6e2fb39330547ddaa28c9e86cff795
STB_COMMIT=6b5799bae8a1fe3792691ef4b72ae26434c3e799
here=$(cd "$(dirname "$0")" && pwd)
# built already, next to it, and up to date: run that (its folder may be read-only inside its wall)
if [ -x "$here/build/browser" ] && [ ! "$here/browser.cpp" -nt "$here/build/browser" ]; then exec "$here/build/browser"; fi
# else it's built in its data folder (writable inside the wall)
b="${NEEDLE_DATA:-$here}/build"
set -e
need() { command -v "$1" >/dev/null 2>&1 || { echo "litehtml needs \`$1\` (install it, then turn the extension off and on)" >&2; exit 1; }; }
need git; need cmake; need curl; need fc-match
CXX=${CXX:-$(command -v c++ || command -v g++ || command -v clang++ || true)}
[ -n "$CXX" ] || { echo "litehtml needs a C++ compiler (g++ or clang++)" >&2; exit 1; }

fetch() {   # fetch <folder> <url> <commit>
  if [ ! -d "$b/$1/.git" ] || [ "$(git -C "$b/$1" rev-parse HEAD 2>/dev/null)" != "$3" ]; then
    echo "building: fetching $2 (commit $3)" >&2
    rm -rf "$b/$1"; mkdir -p "$b/$1"
    git -C "$b/$1" init -q
    git -C "$b/$1" fetch -q --depth 1 "$2" "$3"
    git -C "$b/$1" checkout -q FETCH_HEAD
  fi
}
mkdir -p "$b"
if [ ! -f "$b/lib.done" ] || [ "$(cat "$b/lib.done")" != "$LITEHTML_COMMIT" ]; then
  fetch litehtml https://github.com/litehtml/litehtml "$LITEHTML_COMMIT"
  echo "building: litehtml (this takes a few minutes, once)" >&2
  cmake -S "$b/litehtml" -B "$b/lh" -DCMAKE_BUILD_TYPE=Release -DLITEHTML_BUILD_TESTING=OFF -DLITEHTML_ENABLE_LINT=OFF >&2
  cmake --build "$b/lh" -j "$(nproc 2>/dev/null || echo 2)" >&2
  echo "$LITEHTML_COMMIT" > "$b/lib.done"
fi
fetch stb https://github.com/nothings/stb "$STB_COMMIT"
if [ ! -x "$b/browser" ] || [ "$here/browser.cpp" -nt "$b/browser" ]; then
  echo "building: browser.cpp" >&2
  lib=$(find "$b/lh" -name 'liblitehtml.a' | head -n 1)
  gumbo=$(find "$b/lh" -name 'libgumbo.a' | head -n 1)
  $CXX -std=c++17 -O2 -o "$b/browser.new" "$here/browser.cpp" \
    -I"$b/litehtml/include" -I"$b/litehtml/include/litehtml" -I"$b/litehtml/containers/test" -I"$b/stb" \
    $lib $gumbo >&2
  mv "$b/browser.new" "$b/browser"
fi
exec "$b/browser"
