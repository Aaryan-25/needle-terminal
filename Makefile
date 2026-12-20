# Needle: `make` builds ./needle next to lua/, extensions/ and docs/, so it runs from here.
# `make test` runs every test in tests/ with no window on screen. `make install` puts it in ~/.local
# (PREFIX=/usr/local with sudo for everyone).
# Needs: a C compiler, make, pkg-config, SDL3, and the OpenGL ES 3 headers (see README.md). Lua comes with it.
# The terminal extension (extensions/terminal/terminal.c) needs only the C library.
# Optional: HarfBuzz (see below).

# HOW THIS FILE WORKS: `?=` means "use this unless already set" (so `make CC=clang` or `PREFIX=/usr/local` wins).
# CFLAGS: warnings on; look for headers in src/, vendor/ and vendor/lua; pkg-config adds SDL3 and OpenGL ES.
# LDLIBS: the libraries to link: SDL3, OpenGL ES, maths (-lm), and -ldl (Lua's loading of C modules).
CC      ?= cc
PREFIX  ?= $(HOME)/.local
CFLAGS  ?= -O2 -g
CFLAGS  += -std=gnu11 -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers \
           -Isrc -Ivendor -Ivendor/lua -DLUA_USE_LINUX -DLUA_IDSIZE=512 $(shell pkg-config --cflags sdl3 glesv2)
LDLIBS  += $(shell pkg-config --libs sdl3 glesv2) -lm -ldl

# HarfBuzz (optional): joins letters the way their script needs (Hindi, Arabic …) for extensions, via font:shape.
# Used when it's installed; `make HARFBUZZ=no` leaves it out. Without it, everything else works the same.
# If pkg-config finds HarfBuzz, HARFBUZZ becomes "yes": then NEEDLE_HARFBUZZ is defined (letters.c checks it)
# and HarfBuzz's flags and library are added.
HARFBUZZ ?= $(shell pkg-config --exists harfbuzz && echo yes)
ifeq ($(HARFBUZZ),yes)
CFLAGS  += -DNEEDLE_HARFBUZZ $(shell pkg-config --cflags harfbuzz)
LDLIBS  += $(shell pkg-config --libs harfbuzz)
endif

# SRC = every .c file in src/ (a new file there is picked up by itself). LUA_OBJ = one .o per Lua .c file.
SRC     := $(wildcard src/*.c)
LUA_SRC := $(wildcard vendor/lua/*.c)
LUA_OBJ := $(LUA_SRC:.c=.o)

# `make` with no target builds `all`: the editor and the terminal program.
all: needle extensions/terminal/terminal

# Lua is compiled once into .o files (it never changes); Needle's own C every time
# LUA_IDSIZE=512: error messages keep a long file path whole (so "Enter opens it at the line" works anywhere)
vendor/lua/%.o: vendor/lua/%.c Makefile
	$(CC) -O2 -std=gnu99 -DLUA_USE_LINUX -DLUA_IDSIZE=512 -w -c $< -o $@

# needle is rebuilt when any src/*.c, needle.h or a Lua .o changes: all of src/ is compiled in one go.
needle: $(SRC) src/needle.h $(LUA_OBJ)
	$(CC) $(CFLAGS) -o $@ $(SRC) $(LUA_OBJ) $(LDLIBS)

# the terminal (extensions/terminal): a program of its own, in C, built here so `make` makes everything
extensions/terminal/terminal: extensions/terminal/terminal.c
	$(CC) -std=gnu11 -O2 -Wall -Wextra -o $@ $< -lutil -lm

# `make test`: runs every tests/*.lua headless, each with a fresh empty config folder (mktemp -d) so tests
# can't see your real settings. If any fails, it says so and make itself fails (exit 1).
test: needle
	@fail=0; for t in tests/*.lua; do NEEDLE_CONFIG=$$(mktemp -d) ./needle --test $$t || fail=1; done; \
	if [ $$fail = 0 ]; then echo "all tests passed"; else echo "SOME TESTS FAILED"; exit 1; fi

# `make reference`: runs tools/reference.lua (it writes docs/REFERENCE.md). `make check`: lists what loads.
reference: needle
	@NEEDLE_CONFIG=$$(mktemp -d) ./needle --test tools/reference.lua

check: needle
	./needle --check

# `make install`: copies the program to PREFIX/bin, and lua/, extensions/, docs/, fonts/, sdk/ (whichever
# exist) to PREFIX/share/needle, where main.c's find_data_dir looks. DESTDIR is for packagers.
install: needle extensions/terminal/terminal
	install -Dm755 needle $(DESTDIR)$(PREFIX)/bin/needle
	mkdir -p $(DESTDIR)$(PREFIX)/share/needle
	for d in lua extensions docs fonts sdk; do if [ -d $$d ]; then cp -r $$d $(DESTDIR)$(PREFIX)/share/needle/; fi; done

# `make clean`: removes everything that was built, so the next make starts from scratch.
clean:
	rm -f needle vendor/lua/*.o extensions/terminal/terminal

.PHONY: all test check install clean reference
