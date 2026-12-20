# Needle

A notepad whose one real feature is **extensions**. Out of the box it opens, types, selects, copies, undoes and
saves, and that's all. Everything else is meant to be an extension, and an extension can change *anything*:
how a letter is typed, what a key does, how a line is drawn, where the panels go, what the whole screen looks
like through the glass. Extensions can be Lua (running inside Needle) or **any program in any language**
(talking to Needle through the bridge: it can stop or replace touch points, make its own, and draw panels).

It comes with extensions, made the same way as yours and turned off the same way:
- **dashboard**: the start screen (Ctrl+Alt+D) · **settings**: every setting, and what each extension is (Ctrl+,) · **manager**: extensions on/off, install (Ctrl+Shift+X) ·
  **keys**: change any key (Ctrl+Alt+K) · **menu**: how Needle and its extensions work (Ctrl+E)
- **files**: the folder tree on the left (Ctrl+B) · **panels**: the area on the right (Ctrl+Alt+O opens a file
  beside the page)
- **editor-basics**: line numbers, the current line, matching brackets, auto-indent, closing pairs, Tab on a
  selection, moving and copying lines · **word-editing** · **command-palette** (Ctrl+Shift+P) · **position**
- **bridge**: lets programs in any language be extensions (each inside a wall, with bubblewrap); in Python,
  `from needle import ext` (sdk/python/needle.py) does the talking. A Lua extension with `wall: yes` runs walled
  too, in its own process
- **crt**: the old Needle's CRT screen (Ctrl+Alt+C) · **colours**, **format**, **languages**, **media**, **live**
  (Ctrl+Alt+L), **tiny-screen**
- **terminal**: your shell in a panel at the bottom (Ctrl+\`) or over the whole window (Ctrl+Shift+\`); the wheel
  scrolls back, drag and Ctrl+Shift+C copies, Ctrl+Shift+V pastes. A program in C (`make` builds it). It runs your
  shell with no wall, so it's off until you allow it once: Ctrl+Shift+X, pick terminal, Space
- **lsp**: language servers: errors marked, F1 what's under the cursor, Ctrl+Space completion, F12 definition
- **litehtml** and **netsurf**: two browsers in a panel; **browse** (Ctrl+Alt+U) asks which, when both are on

`needle --safe` starts with none of them: the bare notepad.

**The guides** (also inside Needle: Ctrl+E → MAKE ONE): [using Needle](docs/USING.md) · [how it works inside](docs/HOW-IT-WORKS.md) · [the outside pieces](docs/PIECES.md) · [making extensions](docs/EXTENSIONS.md) · [the reference](docs/REFERENCE.md).

## Build and run (Linux)
You need a C compiler, `make`, `pkg-config`, **SDL3** and the **OpenGL ES 3** headers. Lua 5.4 comes with it
(in `vendor/lua`).

| Distro | Command |
|---|---|
| Void | `sudo xbps-install base-devel pkg-config MesaLib-devel`, plus SDL3's devel package (`xbps-query -Rs SDL3` shows its name) |
| Arch | `sudo pacman -S base-devel sdl3 mesa` |
| Fedora 41+ | `sudo dnf install gcc make pkgconf SDL3-devel mesa-libGLES-devel` |
| Debian 13 / Ubuntu 25.04+ | `sudo apt install build-essential pkg-config libsdl3-dev libgles-dev` |

Older systems: build SDL3 from github.com/libsdl-org/SDL (cmake) first.
Optional: **HarfBuzz** (`harfbuzz-devel` / `libharfbuzz-dev` / `harfbuzz`) lets extensions join letters the way
Hindi, Arabic and others need. `make` uses it when it's installed; `make HARFBUZZ=no` leaves it out.

```
git clone https://github.com/Aaryan-25/needle-terminal && cd needle-terminal
make
./needle                 an empty page            ./needle notes.txt     open a file
./needle --safe          no extensions at all     ./needle --check       what loaded, what failed (a terminal report)
make test                every check, no window   make install           into ~/.local (PREFIX=/usr/local for everyone)
NEEDLE_DRAW=plain ./needle   never use the GPU      NEEDLE_SIZE=480x320 ./needle   a small window
```

**Raspberry Pi and small screens.** It builds the same way on a Pi (build SDL3 there first). A Pi 4 or 5 gets the
GPU and the glass; a Pi 3 or older draws plain (everything works except glass shaders). Any screen Linux treats
as a screen works (HDMI, DSI, most SPI screens): set `NEEDLE_SIZE` and a smaller `look.font_size`. A display
that isn't a screen to Linux (a small I2C OLED) needs an extension that sends `nc.pixels` to it.

## Keys
The bare notepad: Ctrl+N new · Ctrl+O open (Tab completes) · Ctrl+S save · Ctrl+Shift+S save as · Ctrl+Q quit ·
Ctrl+Z / Ctrl+Y undo / redo · Ctrl+A/C/X/V · arrows, Home, End, Page Up/Down (Shift selects) · Ctrl+Home/End ·
the mouse: click, drag to select, the wheel scrolls.
From the extensions that come with it: **Ctrl+E** the extension menu · **Ctrl+Shift+P** any command by its name ·
Ctrl+←/→ by word · Ctrl+Backspace/Delete a word · double click a word, triple click a line ·
**Ctrl+Alt+O** open a file beside · F6 page ↔ panel · Ctrl+Alt+M minimise panels · Ctrl+Alt+W close a panel ·
Ctrl+Alt+PageUp/PageDown between panels · Ctrl+Alt+←/→ narrower/wider ·
**Ctrl+B** the folder tree · **Ctrl+Shift+E** into it (there: arrows, Enter, Ctrl+Enter beside, n new file,
m new folder, F2 rename, Delete, h hidden files, Escape back) · Alt+↑/↓ move a line · Ctrl+Shift+D copy a line ·
Ctrl+Shift+K delete a line · Shift+Tab un-indent · **Ctrl+F** find, F3 next, **Ctrl+H** replace all · **Ctrl+Shift+Escape** every extension off for now (the way out, if one misbehaves) · **Ctrl+Alt+D** the start screen · **Ctrl+,** settings · **Ctrl+Shift+X** extensions
on/off · **Ctrl+Alt+K** keys (every key can be changed there).

## Making an extension
Ctrl+E → **5 MAKE ONE** → Enter → a name. Needle makes it in `~/.config/needle/extensions/NAME/`, turns it on and
opens its code. Change it, Ctrl+S: it reloads by itself. Break it: Ctrl+E shows why, and Enter takes you to the
line. The whole guide is [docs/EXTENSIONS.md](docs/EXTENSIONS.md), and it's inside Needle too (MAKE ONE).

```lua
-- ~/.config/needle/extensions/hello/init.lua      (with an extension.txt saying `name: hello`)
needle.command("hello:date", "Types today's date.", function()
  needle.main.doc:insert(os.date("%d %B %Y"))
end)
needle.key("ctrl+alt+t", "hello:date")      -- (Ctrl+Alt+T: no other extension has it)
needle.after("doc.save", function(ok, doc) if ok then needle.say("saved " .. #doc.lines .. " lines") end end)
```

## Where things are
```
src/                 the C core: only what Lua can't do itself
├── main.c           start-up, the command line, and the loop: events → Lua → draw when something changed
├── needle.h         what the C files share
├── canvas.c         the picture in memory: rectangles, pictures, clipping (no GPU)
├── letters.c        fonts: TTF → letters on the canvas, a fallback font for missing letters, shaping (HarfBuzz)
├── glass.c          the canvas → the screen: through a GPU shader ("the glass") or plain SDL drawing
├── programs.c       starting programs and talking to them through pipes, never waiting
├── watch.c          telling Lua when files change on disk (inotify)
└── door.c           the door to Lua: every C function Lua can call, in the table `nc`
lua/                 Needle itself, in Lua: everything an extension can change
├── start.lua        builds the `needle` table, loads extensions, and needle_event (all events arrive here)
├── touch.lua        touch points: before / after / replace / on, run safely, owned by an extension
├── journal.lua      what happens: loads, failures (with file and line), programs talking
├── settings.lua     every setting, saved in ~/.config/needle/settings.txt
├── commands.lua     commands and keys
├── look.lua         the font and colours (black paper, white letters)
├── views.lua        views, docks, the layout, overlays, who gets the keys and the mouse
├── services.lua     timers, file watching, glass layers, animating: taken back when an extension is off
├── sandbox.lua      power: limited, the fenced world for Lua extensions
├── doc.lua          a document: lines, cursor, selection, undo, open and save
├── docview.lua      the page: drawing a document, and the notepad's keys
├── line.lua         the bottom line: say, ask, the status
├── basics.lua       new, open, save, quit, run any command
├── extensions.lua   finding, ordering, loading, turning on/off, reloading; every record the menu shows
├── explain.lua      "did you mean …?" for extensions' mistakes, and the right shape of a call
├── reference.lua    every piece an extension can use (docs/REFERENCE.md is made from it: make reference)
└── testing.lua      what `needle --test` gives a test
sdk/                 helpers for extensions in their own process: python/needle.py, lua/needle_sdk.lua, lua/host.lua
extensions/          what comes with Needle, each an ordinary extension:
├── menu/            the extension menu (init.lua, tabs.lua, make.lua, templates/)
├── bridge/          programs in any language as extensions (the line protocol, asks, program panels)
├── dashboard/       the start screen
├── settings/        every setting, and INFO about each extension
├── manager/         extensions on/off, install from Git, remove
├── keys/            the shortcut-keys manager (your keys in keys.txt)
├── editor-basics/   line numbers, brackets, auto-indent, closing pairs, lines
├── files/           the folder tree on the left
├── panels/          the panel area on the right: tabs, resizing, minimising, a file beside the page
├── word-editing/    moving and deleting by words, double and triple click
├── command-palette/ Ctrl+Shift+P
├── position/        line and column on the bottom line
├── terminal/        your shell in a panel (terminal.c: a program in C, `make` builds it)
├── crt/             the old Needle's CRT screen, as two layers of the glass (presets/)
├── colours/         colouring code: keywords, quotes, comments, numbers
├── format/          tidying code with its language's formatter
├── languages/       other scripts: fonts for each, letters joined with HarfBuzz
├── media/           pictures shown, PDF and DOCX opened through a converter
├── live/            the live view on the right: your page's program, run
├── lsp/             language servers (a Python program): errors, hover, completion, definition
├── litehtml/        a small browser in a panel (C++)
├── netsurf/         the NetSurf browser in a panel (Python)
├── browse/          Ctrl+Alt+U: which browser opens a page
├── map/             Mask's map on the right
└── tiny-screen/     a compact layout for small screens
docs/USING.md        using Needle: every key, the terminal, settings, when something goes wrong
docs/HOW-IT-WORKS.md how it works inside, in plain words
docs/PIECES.md       every piece someone else made, and what uses it
docs/EXTENSIONS.md   the guide
docs/REFERENCE.md    every function, touch point, call and line (made from Needle itself)
PLANNED.md           the extensions planned next (your ideas), in order
tests/               `make test`: the notepad, the extension system, the bridge, the glass, shaping, every bug
                     the audit found (tests/programs/: the program extensions the tests use)
vendor/              Lua 5.4.7 (MIT), stb_truetype and stb_image (public domain / MIT)
```
Three rules keep it easy to follow: **C never decides what anything does** (it only names events and passes them
to Lua); **everything Needle does goes through a touch point**; **only `extensions.lua` loads code**, and
everything an extension makes through Needle is owned by it, so turning it off removes it (see the guide for
what Needle can't see).

| To change … | Look in |
|---|---|
| what a key does | an extension: `needle.key(...)` (Needle's own: `docview.lua`, `basics.lua`) |
| how a line is drawn, the cursor, the margin | touch points `page.draw_line`, `page.draw_cursor`, `page.margin` (`docview.lua`) |
| panels, where views go | `needle.dock`, touch point `layout` (`views.lua`) |
| the whole screen's look (a CRT) | `needle.glass`, a layer of the glass (`glass.c`) |
| how extensions load, fail, turn off | `lua/extensions.lua` |
| what a program extension can say | `extensions/bridge/init.lua` |
| a new C function for Lua | `src/door.c` |

## Your files
`~/.config/needle/`: `settings.txt` (every setting, `name = value`), `keys.txt` (keys you changed),
`extensions/` (your extensions), `extensions-off.txt` (the ones turned off), `data/` (what extensions keep, like
the dashboard's recent files), `removed/` (extensions you removed). `NEEDLE_CONFIG=/some/folder` uses another place.
