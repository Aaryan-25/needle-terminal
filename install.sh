#!/bin/sh
# install.sh: install Needle in one go.
#   sh install.sh            Needle itself (what it needs to build, then build, test and install it)
#   sh install.sh --all      also the extras: bubblewrap (the wall), Python (lsp, netsurf, your Python
#                            extensions), cmake/git/curl/fontconfig (litehtml), pyright (lsp for Python)
#   PREFIX=/usr/local sh install.sh    for every user (default: ~/.local, just you)
# It asks for your password only to install packages (sudo). Arch, Debian/Ubuntu, Fedora, Alpine and Void.
# set -e: stop at the first command that fails (except where "|| ..." handles the failure).
set -e

# WHERE THE CODE GOES: SRC is NEEDLE_SRC if set, else ~/.local/src/needle-terminal.
# But if this script is itself inside a copy of Needle (it can see lua/start.lua and Makefile next to it)
# and NEEDLE_SRC wasn't set, that copy is used instead of downloading another.
REPO=https://github.com/Aaryan-25/needle-terminal
SRC="${NEEDLE_SRC:-$HOME/.local/src/needle-terminal}"
# run from inside a copy of Needle (git clone, then sh install.sh): use that copy
HERE=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
if [ -z "$NEEDLE_SRC" ] && [ -f "$HERE/lua/start.lua" ] && [ -f "$HERE/Makefile" ]; then SRC="$HERE"; fi
# PREFIX: where it is installed (default ~/.local). ALL=yes when run with --all (also install the extras).
PREFIX="${PREFIX:-$HOME/.local}"
ALL=no
[ "$1" = "--all" ] && ALL=yes

# say(): prints a heading in bold. SUDO: use sudo for packages, unless already running as root.
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
SUDO=sudo
[ "$(id -u)" = 0 ] && SUDO=

# ------------------------------------------------------------------ the packages, for your system
# WHICH SYSTEM: each Linux family leaves a tell-tale file (/etc/arch-release, /etc/debian_version ...),
# or for Void, the xbps-install command. The first match decides which package manager and names to use.
# Unknown system: say what's needed and carry on anyway (maybe it's all installed already).
if [ -f /etc/arch-release ]; then
  say "Arch: installing what Needle needs"
  $SUDO pacman -S --needed --noconfirm base-devel git pkgconf sdl3 mesa harfbuzz fontconfig ttf-dejavu
  if [ $ALL = yes ]; then
    say "Arch: the extras"
    $SUDO pacman -S --needed --noconfirm bubblewrap python cmake curl
    $SUDO pacman -S --needed --noconfirm pyright || echo "(pyright isn't in your repos: npm install -g pyright)"
    echo "(netsurf: the framebuffer NetSurf, netsurf-fb, isn't in Arch's repos; the netsurf extension waits for it."
    echo " litehtml, the other browser, works without it.)"
  fi
elif [ -f /etc/debian_version ]; then
  say "Debian/Ubuntu: installing what Needle needs"
  $SUDO apt-get update
  $SUDO apt-get install -y build-essential git pkg-config libsdl3-dev libgles-dev libharfbuzz-dev
  [ $ALL = yes ] && $SUDO apt-get install -y bubblewrap python3 cmake curl fontconfig fonts-dejavu netsurf-fb
elif [ -f /etc/fedora-release ]; then
  say "Fedora: installing what Needle needs"
  $SUDO dnf install -y gcc make git pkgconf SDL3-devel mesa-libGLES-devel harfbuzz-devel
  [ $ALL = yes ] && $SUDO dnf install -y bubblewrap python3 gcc-c++ cmake curl fontconfig dejavu-sans-fonts
elif [ -f /etc/alpine-release ]; then
  say "Alpine: installing what Needle needs"
  $SUDO apk add build-base git pkgconf sdl3-dev mesa-dev harfbuzz-dev
  [ $ALL = yes ] && $SUDO apk add bubblewrap python3 cmake curl fontconfig font-dejavu
elif command -v xbps-install >/dev/null 2>&1; then
  say "Void: installing what Needle needs"
  $SUDO xbps-install -Sy base-devel git pkg-config MesaLib-devel harfbuzz-devel SDL3-devel
  [ $ALL = yes ] && $SUDO xbps-install -y bubblewrap python3 cmake curl fontconfig dejavu-fonts-ttf
else
  say "I don't know this system's packages."
  echo "Install a C compiler, make, git, pkg-config, SDL3 (devel) and OpenGL ES 3 headers, then run this again."
  echo "(README.md has the list.) Going on, in case they're there already."
fi

# ------------------------------------------------------------------ the code: get it, or bring it up to date
# GET THE CODE: if SRC is already a git copy, update it (fast-forward only, never overwriting your changes;
# if that fails, build what's there). Otherwise make the folder above it and clone the repo.
if [ -d "$SRC/.git" ]; then
  say "Updating Needle in $SRC"
  git -C "$SRC" pull --ff-only || echo "(couldn't update it: building what's there)"
else
  say "Getting Needle into $SRC"
  mkdir -p "$(dirname "$SRC")"
  git clone "$REPO" "$SRC"
fi

# ------------------------------------------------------------------ build, check, install
# BUILD, TEST, INSTALL: make; then make test (failures are reported, but don't stop the install);
# then install: if PREFIX is writable (or can be made), as you; otherwise with sudo.
cd "$SRC"
say "Building"
make
say "Checking (every test, no window)"
make test || echo "(some tests failed: Needle still works; send the lines above to fix them)"
say "Installing into $PREFIX"
if [ -w "$PREFIX" ] || mkdir -p "$PREFIX" 2>/dev/null && [ -w "$PREFIX" ]; then
  make install PREFIX="$PREFIX"
else
  $SUDO make install PREFIX="$PREFIX"
fi

# Last: tell how to start it. If PREFIX/bin is already in PATH, just `needle`; else the full path and how to add it.
say "Done."
case ":$PATH:" in
  *":$PREFIX/bin:"*) echo "Start it with:  needle   (or needle notes.txt)" ;;
  *) echo "Start it with:  $PREFIX/bin/needle"
     echo "(to type just \`needle\`, add this to your shell's config:  export PATH=\"$PREFIX/bin:\$PATH\")" ;;
esac
echo "Inside: Ctrl+E shows every extension and the guide; Ctrl+, the settings; Ctrl+Shift+Escape turns all extensions off."
