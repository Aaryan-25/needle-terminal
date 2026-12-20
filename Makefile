# Needle: `make` builds ./needle next to lua/, extensions/ and docs/, so it runs from here.
# `make test` runs every test in tests/ with no window on screen. `make install` puts it in ~/.local
# (PREFIX=/usr/local with sudo for everyone).
# Needs: a C compiler, make, pkg-config, SDL3, and the OpenGL ES 3 headers (see README.md). Lua comes with it.
# The terminal extension (extensions/terminal/terminal.c) needs only the C library.
# Optional: HarfBuzz (see below).

CC      ?= cc
PREFIX  ?= $(HOME)/.local
CFLAGS  ?= -O2 -g
CFLAGS  += -std=gnu11 -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers \
           -Isrc -Ivendor -Ivendor/lua -DLUA_USE_LINUX -DLUA_IDSIZE=512 $(shell pkg-config --cflags sdl3 glesv2)
LDLIBS  += $(shell pkg-config --libs sdl3 glesv2) -lm -ldl

# HarfBuzz (optional): joins letters the way their script needs (Hindi, Arabic …) for extensions, via font:shape.
# Used when it's installed; `make HARFBUZZ=no` leaves it out. Without it, everything else works the same.
HARFBUZZ ?= $(shell pkg-config --exists harfbuzz && echo yes)
ifeq ($(HARFBUZZ),yes)
CFLAGS  += -DNEEDLE_HARFBUZZ $(shell pkg-config --cflags harfbuzz)
LDLIBS  += $(shell pkg-config --libs harfbuzz)
endif

SRC     := $(wildcard src/*.c)
LUA_SRC := $(wildcard vendor/lua/*.c)
LUA_OBJ := $(LUA_SRC:.c=.o)

all: needle extensions/terminal/terminal

# Lua is compiled once into .o files (it never changes); Needle's own C every time
# LUA_IDSIZE=512: error messages keep a long file path whole (so "Enter opens it at the line" works anywhere)
vendor/lua/%.o: vendor/lua/%.c Makefile
	$(CC) -O2 -std=gnu99 -DLUA_USE_LINUX -DLUA_IDSIZE=512 -w -c $< -o $@

needle: $(SRC) src/needle.h $(LUA_OBJ)
	$(CC) $(CFLAGS) -o $@ $(SRC) $(LUA_OBJ) $(LDLIBS)

# the terminal (extensions/terminal): a program of its own, in C, built here so `make` makes everything
extensions/terminal/terminal: extensions/terminal/terminal.c
	$(CC) -std=gnu11 -O2 -Wall -Wextra -o $@ $< -lutil -lm

test: needle
	@fail=0; for t in tests/*.lua; do NEEDLE_CONFIG=$$(mktemp -d) ./needle --test $$t || fail=1; done; \
	if [ $$fail = 0 ]; then echo "all tests passed"; else echo "SOME TESTS FAILED"; exit 1; fi

reference: needle
	@NEEDLE_CONFIG=$$(mktemp -d) ./needle --test tools/reference.lua

check: needle
	./needle --check

install: needle extensions/terminal/terminal
	install -Dm755 needle $(DESTDIR)$(PREFIX)/bin/needle
	mkdir -p $(DESTDIR)$(PREFIX)/share/needle
	for d in lua extensions docs fonts sdk; do if [ -d $$d ]; then cp -r $$d $(DESTDIR)$(PREFIX)/share/needle/; fi; done

clean:
	rm -f needle vendor/lua/*.o extensions/terminal/terminal

.PHONY: all test check install clean reference
