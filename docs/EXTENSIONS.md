# Making Needle extensions

Needle is a notepad whose only real feature is extensions. Everything it does goes through **touch points**, and
an extension can hook any of them: run before, run after, or do it instead. This guide is also inside Needle:
**Ctrl+E → MAKE ONE**. Each `##` part below is one item there. Every function, touch point, call and line is in
**docs/REFERENCE.md** (made from Needle itself, so it's always right; also in Ctrl+E → MAKE ONE, as "reference: …").

## What an extension is

A folder with two things in it:

```
my-thing/
├── extension.txt     what it is: its name, what it does, what it needs, how to run it
└── init.lua          its code (or any program: main.py, main.sh, a binary …)
```

Put the folder in `~/.config/needle/extensions/`. Needle finds it at start, or when you open Ctrl+E (which also
turns it on, unless you turned it off before).
There are two kinds:

- **lua**: Needle runs `init.lua` inside itself. It can do *anything* Needle's own code does: change any touch
  point, draw anything, read and write any file, start programs. The fastest kind, and the one with no walls:
  a Lua extension is code you trust, like any program you run.
- **program**: Needle starts any program and talks to it with lines of text, through the **bridge** (an
  extension that gives this kind; any extension can give a kind of its own with `needle.extensions.give_kind`). Write it in
  Python, shell, C, Rust, anything; in Python, `from needle import ext` does the talking for you
  (`sdk/python/needle.py`). It runs inside a wall (bubblewrap): it sees only its own folders unless its
  extension.txt asks for more. Slower to talk to, and separate. It can do
  most of what a Lua extension can: hear any touch point (with what changed, field by field), stop or replace one
  (Needle asks it and waits a moment; a program too slow to answer isn't asked again for 10 s), make touch points
  of its own, add commands, keys and settings, work on any open document, mark words and margins on the page,
  colour a line's words and shape the cursor (sent once, drawn every frame without asking), and draw its own
  panels and full-window overlays. What it can't do is run code inside Needle on every frame: everything goes
  through the bridge's messages.

The extensions that come with Needle live in Needle's own `extensions/` folder, made the same way, and can be
turned off like any other (`needle --safe` starts with none of them: the bare notepad). One of yours with the
same name replaces it. They are:

- **menu**: the extension menu (Ctrl+E)
- **dashboard**: the start screen (`needle.dashboard.add{ title =, key =, run = }` adds an entry)
- **settings**: every setting in one place, and an INFO tab for each extension (Ctrl+,)
- **manager**: extensions on and off, install from a Git link, remove one of yours (Ctrl+Shift+X)
- **keys**: change any key (Ctrl+Alt+K); kept in keys.txt, all back to normal when it's off
- **files**: the folder tree on the left (`needle.files`; touch point `files.row` for what a row says)
- **panels**: the area on the right; other extensions show their views there with
  `needle.panels.add{ title = "Files", view = my_view }` (tabs, resizing and minimising come free)
- **editor-basics**: line numbers, current line, brackets, auto-indent, closing pairs, indenting, moving lines
- **bridge**: gives the kind `program` (without it, program extensions wait)
- **word-editing**: Ctrl+←/→, Ctrl+Backspace/Delete, double and triple click, Home to the first word
- **command-palette**: Ctrl+Shift+P runs any command by its name
- **position**: line and column on the bottom line (a `power: limited` extension: a small example of one)
- **crt**: the old Needle's CRT, two layers of the glass (`needle.glass(shader, order, part)`), presets in presets/
- **terminal**: your shell in a panel at the bottom (Ctrl+\`) or over the whole window; a program in C, run with
  no wall (it asks you once in the manager)
- **lsp**: language servers, a Python program: marks, margin signs, hover, completion, definition
- **litehtml**, **netsurf**: browsers (programs drawing a panel); **browse**: Ctrl+Alt+U, asks which
- **map**: Mask's map on the right (Ctrl+Alt+I): what a file is, its Guix program and source (Ctrl+Alt+G), quick save (Ctrl+Alt+S)
- **colours**, **format**, **languages**, **media**, **live**, **tiny-screen**

## Your first extension in five minutes

1. Ctrl+E, press 5 (MAKE ONE), choose **a new Lua extension**, press Enter, type `hello`, Enter.
2. Needle makes `~/.config/needle/extensions/hello/`, turns it on, and opens its `init.lua`.
3. Press **Ctrl+Alt+H**: the bottom line says hello.
4. Change the greeting in `init.lua` and press **Ctrl+S**. It reloads at once. Press Ctrl+Alt+H again.
5. Break it on purpose: type `oops(` somewhere and save. The bottom line says it failed; Ctrl+E shows the
   message, the file and the line. Enter on it puts you on that line. Fix it, save, and it's back.

That's the whole loop: change, save, see. You never restart Needle.

## Your first program extension in five minutes

1. Ctrl+E, 5 (MAKE ONE), **a new program extension (Python)**, Enter, type `counter`, Enter.
2. Needle makes `~/.config/needle/extensions/counter/` with `extension.txt` and `main.py`, and opens `main.py`:

```
from needle import ext

@ext.command("count", "Counts the words on the page.", key="ctrl+alt+y")
def count():
    ext.say(f"{len(ext.text().split())} words")

@ext.before("doc.save")                       # stop a save: answer False and the reason in its place
def no_todo(doc, path=""):
    if "TODO!" in ext.text():
        return ext.STOP, False, "there's a TODO! on the page"

ext.run()                                     # last: hear Needle until it says bye
```

3. Press **Ctrl+Alt+Y**: the bottom line counts the words. Type `TODO!` and save: the save is refused, with why.
4. Change `main.py` and save it: the program restarts. A mistake in it shows in Ctrl+E with the traceback.

Everything `needle.py` has is listed at its top: commands, keys, hooks (`@ext.on`, `@ext.before`,
`@ext.replace`), your own touch points (`@ext.action`), settings (`ext.setting`, `@ext.setting_changed`), the page
and any open document, `ext.ask`, panels you draw (`ext.panel`), marks and line colours, timers. A call Needle
refuses raises `NeedleError` with the reason. Another language? Read and print lines (the bridge, below):
`sdk/lua/needle_sdk.lua` is the same helper for Lua programs.

## Testing your extension

Needle runs test scripts with no window: `needle --test my_test.lua` (`NEEDLE_CONFIG=$(mktemp -d)` gives it a
fresh settings folder). A test is Lua, with Needle running, your extensions loaded, and `test`:

```lua
local doc = needle.main.doc
doc:insert("one two")
test.key("ctrl+alt+y")                                   -- press keys (test.type("words") types letters)
test.check(test.wait(3, function() return needle.line.message == "2 words" end), "it counts the words")
test.check(test.journal_has("saved"), "the journal says so")
test.draw(); test.save_picture("/tmp/shot.ppm")         -- draw, and keep a picture of the screen
```

Everything `test` has:

```
test.key("ctrl+s")              press keys (then one tick)        test.type("words\nmore")   type (\n is Return)
test.click(x, y [, clicks])     click at a place on the screen    test.draw()                 draw once
test.wait(seconds [, until_fn]) let time pass (programs run, timers fire); with until_fn: stop as soon as it's
                                true, and give back whether it became true
test.check(ok, "what")          one check: a fail is printed, and Needle ends with 1
test.journal_has("words")       true if any journal line contains those words (a part of a line is enough)
test.extension(name)            its record: .status ("on", "off", "failed", "waiting"), .why, .problems, .kind
test.marks(name [, doc])        what a program marked: { l, c1, c2, how, colour } (or { l, margin, colour })
test.panel(name, panel)         what a program drew in a panel: its ops ("clear #000", "text 4 4 #fff hi" …)
test.save_picture(path)         the screen as a PPM picture
```

Where things are on the screen: `needle.views.areas` is a list of `{ view, x, y, w, h }` (each view, and the
rectangle it was given at the last draw; a program's panel has `view.pname`, its name). Needle's own tests are
in `tests/`: `make test` runs them all.

## extension.txt

Lines of `field: value`. Lines starting with `#` are notes. Mistakes never stop Needle: the menu lists them with
their line number.

```
name: hello                  its name (the folder's name if you leave it out)
about: Says hello.           one line about what it does (the menu shows it)
kind: lua                    lua or program
run: init.lua                lua: the file to run (init.lua if left out)
                             program: the command to start ("python3 -u main.py", "./thing", "sh main.sh")
needs: menu, other-thing     extensions that must be on first; if one is off, this one waits
version: 1
author: you
power: limited               lua only: a fenced world (its own folder only, no programs; see "Power")
power: full                  program only: may also run any Lua inside Needle (the "lua" call)
key: ctrl+alt+h              just a note for people: its main key
needle: 1.0                  the oldest Needle it works with (a newer one is needed: it fails, saying so)
setting: speed = 3 | whole number 1 to 10 | How fast.     a setting (as many lines as you like; see below)
network: yes                 program only: it may use the network (inside its wall; the default is no)
reads: home                  program only: what it may read inside its wall: own (default), home, everything
x_anything: …                your own fields: kept for your code (rec.x_anything), never called mistakes
```

### Needle's core points, and the way out

A Lua extension with `power: limited`, and a program without `power: full`, may hook Needle's core points
(`doc.save`, `doc.open`, `open`, `key`, `command`, `text`, `quit`, `draw`, `layout`) with before and after, but
not replace them: a save that silently does nothing, or every key swallowed, needs full trust. And whatever an
extension does, **Ctrl+Shift+Escape** turns every extension off for this run (they're back next start); no
extension can take that key.

### The wall (programs)

With bubblewrap (`bwrap`) installed, every program extension runs inside a wall: it sees the system's programs
and libraries (read-only), its own folder and its data folder (`$NEEDLE_DATA`, where it keeps things and puts
pictures it draws), an empty `/tmp`, and nothing else; no network. `network: yes` and `reads: home | everything`
in its extension.txt ask for more, and the INFO tab in settings shows what it got. The setting `bridge.wall`
is `auto` (a wall when bwrap is there), `on` (never without one) or `off`. Lua extensions run inside Needle:
for them `power: limited` is a fence, not a wall.

### Settings

Write them in extension.txt, one line each: `setting: name = default | kind | what it does`. The kind may be left
out (then it's guessed from the default). They show in settings (Ctrl+,) even while the extension is off, saved in
`~/.config/needle/settings.txt` as `NAME.name`. Read one with `ext.get("name")` (Lua) or the `setting` call (a
program). A wrong value is refused with the reason, in Ctrl+, and from `needle.set` (→ nil, why); one typed wrong
in settings.txt is ignored (the default is used) and the journal says so.

```
on/off                      setting: pictures = true | on/off | Show pictures.
number [A to B]             setting: glow = 0.35 | number 0 to 1 | Light around letters.
whole number [A to B]       setting: width = 480 | whole number 200 to 3000 | Panel width, in pixels.
one of a, b, c              setting: theme = mono | one of mono, colour | How it looks.
  (add "a colour")          setting: phosphor = white | one of white, green, amber, a colour | Its light.
colour                      setting: paper = #000000 | colour | The paper.      (#rgb, #rrggbb, #rrggbbaa)
key  file  folder  words    setting: font = | file | A TTF file.
```

Changes work at once: a Lua extension gets the signal `setting.changed` (name, value), a program gets the line
`setting <name> <value>`. (Settings made in code, `ext.setting(name, default, about [, kind])`, work the same,
but only show once its code has run.)
The name `needle` is taken: it's Needle's own.

## How an extension happens here

When Needle starts, this is the order of everything:

1. Needle's own core starts (`lua/start.lua`): the journal, touch points, settings, commands, the look, the page,
   the bottom line, the bridge.
2. It looks in `<needle>/extensions/` and then `~/.config/needle/extensions/`. Each folder is read: only
   `extension.txt`, no code yet.
3. They're put in order: everything an extension **needs** comes before it. Needs that go round in a circle fail.
4. One by one, each is either:
   - **off**: its name is in `~/.config/needle/extensions-off.txt` (or Needle runs as `needle --safe`)
   - **waiting**: something it needs isn't installed or isn't on, or nobody gives its kind yet (a program
     extension waits for the bridge; it starts the moment its giver loads)
   - **failed**: extension.txt is missing something, or the code has a mistake, or it errors while loading.
     Everything it made before failing is taken away again, so nothing half-made stays behind
   - **on**: its code ran to the end (a Lua extension), or its program started (a program extension)
5. The files from the command line open, and the signal `start` is sent.
6. From then on, every key, letter, click and frame goes through touch points, and the hooks run.

Every step is written in the **journal** (Ctrl+E → 3). Turning an extension off later (Space in Ctrl+E) takes
away what it made through Needle: its hooks, commands (a command it replaced comes back), keys, views,
overlays, docks, the touch points it defined, the calls it gave the bridge, its timers, watches, glass layer,
`needle.animate`, the keys it took away (they come back), and its program.
Whatever needs it goes to sleep. What it changed *directly* (a field of `needle.look`, a function it swapped
in `needle`, a glass shader, a program it started itself with `nc.run`) Needle can't see: undo those in
`ext.cleanup`. Turning it on again, or reloading it (R, or just saving one of its files), runs it fresh.

## Touch points

A touch point is a named place where Needle does something. Ctrl+E → 2 lists every one, who hooks it, how often
it ran, and example code for it. There are two kinds:

- an **action** does something: `doc.save`, `key`, `draw`, `page.draw_line` … It has Needle's own way of doing
  it, and you can hook it in three ways:

```lua
needle.before("doc.save", function(doc, path)
  -- runs first. return needle.STOP to stop it here (return needle.STOP, x to answer x instead)
end)
needle.after("doc.save", function(answer, doc, path)
  -- runs after, and sees the answer
end)
needle.replace("doc.save", function(original, doc, path)
  -- runs INSTEAD. call original(...) to still do the usual, or don't
  return original(doc, path)
end)
```

A before-hook that stops something answers in its place: for a save, `return needle.STOP, false, "why"` makes
the save fail with that reason (the bottom line says "Couldn't save: why"), just as a failed save would.

- a **signal** is news: `doc.changed`, `tick`, `start`, `setting.changed` … Listen with
  `needle.on("doc.changed", function(doc) … end)`. `on` works on actions too (after they happened).

Several extensions can hook the same point. `before`s and `after`s run in the order they were added. The last
`replace` runs first and gets the one before it as its `original`, down to Needle's own.

**Making your own points**, so other extensions can hook *your* extension:

```lua
needle.action("hello.greet", "Says the greeting.", function(name) needle.say("Hello " .. name) end, { args = "name" })
needle.call("hello.greet", "Aaryan")      -- do it, with every hook
needle.signal("hello.done", "Greeting finished.")
needle.emit("hello.done")
```

### The points Needle comes with
- typing and keys: `key` (keys, repeating), `text`, `command`, `key_up`, `composing` (an input method's typing in
  progress)
- the document: `doc.insert`, `doc.remove`, `doc.open`, `doc.save`, `doc.moved`, and `doc.changed` (doc, change),
  sent for every change, undo and redo too, with `change = {kind = "insert"/"remove", l, c, to_l, to_c, text,
  undo, redo}`
- the page: `page.draw_line`, `page.draw_cursor`, `page.margin`, `page.draw_margin`, `page.shown`, `open`, `drop`
- the screen: `draw`, `layout`, `draw.line`, `mouse`, `wheel`, `touch` (fingers), `resized`, `status`
- Needle itself: `start`, `tick`, `focus`, `quit`, `bye`, `setting.changed`, `extension.loaded`, `extension.off`,
  `file.changed`

## The needle table

Everything an extension uses is in `needle`:

```
hooks       needle.before / after / replace / on (point, fn)   needle.call / emit (point, …)
            needle.action / signal (name, about, …)            needle.STOP
commands    needle.command(name, about, fn [, when])           needle.key("ctrl+alt+x", name)
            needle.run(name, …)                                needle.commands.list / names() / keys_for(name)
saying      needle.say(words [, seconds])                      needle.ask{label=, text=, done=fn, suggest=fn, cancel=fn}
settings    needle.setting(name)  needle.set(name, value) → true | nil, why    needle.settings.define(name, default, about [, kind])
documents   needle.main.doc (the page's document)             needle.open(path)   needle.show(doc)   needle.docs
            needle.Doc.moves[name] = function(doc, n) return l, c end   (a new way to move: doc:move(name))
            needle.DocView.command(name, about, "keys", fn(view, doc))   (a page command, with its keys)
            needle.DocView.move_commands(move, "key")   (move:NAME and select:NAME, Shift selects)
            doc.lines, doc.l, doc.c (the cursor), doc:insert(t), doc:remove(l1,c1,l2,c2), doc:selection(),
            doc:selected_text(), doc:set_cursor(l,c[,select]), doc:move("word-right"), doc:undo(), doc:save()
            undo: changes of the same kind less than 0.8 s apart are one step (typing a word is one undo);
            doc:together(fn) makes everything fn changes one step; doc.break_group = true starts a new one
panels      needle.panels.add{ title =, view = } → the panel (its view gets the panel's rectangle; the panels
            extension keeps the width, panels.width, and the user resizes it)
screen      needle.View:extend()  needle.overlay(v)  needle.close_overlay(v)  needle.focus  needle.views.focus(v)
            needle.look.font  needle.look.text / background / dim / selection / cursor
the rest    needle.journal.add(kind, who, text)   needle.extensions (list, by_name, turn_on/off, reload)
            needle.bridge.add(name, about, fn)  (while the bridge is on)   needle.wake_in(seconds)   needle.menu
            needle.extensions.give_kind(name, {start = fn(rec) → true | false, why;  stop = fn(rec);  about = "…"})
            needle.animate(true/false)  (draw every frame while you move something; off by itself when you're off)
time        needle.later(seconds, fn) → t   needle.every(seconds, fn) → t   t:stop()
background  needle.task(function(task) … task.pause() / task.sleep(s) / task.run(argv) … end [, {done=, failed=}])
files       needle.watch(path) → w | nil, why  → the signal "file.changed" (path, changed|made|gone|moved)  w:stop()
keys        needle.unkey(keys [, command])   takes a key away (from Needle's own commands too) until you're off
panels      needle.dock(view, side, size) → dock (dock.size = 0 minimises)   needle.undock(view)
glass       needle.glass(shader [, order [, part]]) → true | false, why   needle.glass(nil) (your layers of the glass;
            a part name gives you several passes, each one's output the next one's u_screen)
```

A Lua extension also gets its own table as `...`:

```lua
local ext = ...
print(ext.name, ext.dir, ext.file("pic.png"))   -- its name, its folder, a file in it
ext.setting("speed", 3, "How fast.", "whole number 1 to 10")   -- in code (better: a `setting:` line in extension.txt)
local speed = ext.get("speed"); ext.set("speed", 4)   -- read and change one of its settings
ext.cleanup(function() --[[ undo things ]] end)   -- when it's turned off or reloaded (hooks/commands/keys go by themselves)
ext.say("…"); ext.log("…")                -- the bottom line; the journal
```

Plain Lua works too: `io` (files), `os`, `string`, `table`, `require` (your own modules:
`loadfile(ext.file("more.lua"))(ext)`).

## The C door (nc)

`nc` is everything Needle's C core does for Lua: what Lua can't do by itself.

```
drawing     nc.rect(x, y, w, h, "#rrggbb[aa]")   nc.clip(x, y, w, h) / nc.clip()   nc.size() → w, h
            nc.redraw()   (to draw every frame, use needle.animate(true))
            nc.pixels([x, y, w, h]) → w, h, bytes   what's on the screen so far, R G B A per pixel, row by row:
            send it to another screen (a tiny OLED), record it, or look at it
letters     nc.font(path, size) → font:text(words, x, y, colour) → x   font:width(words)   font:height()
            font:fallback(other_font)  (letters it lacks come from other; a circle of fonts is refused)
            font:shape(words [, {direction = "rtl", script = "deva", language = "hi"}]) →
              { {glyph=, at=byte, x=, y=, advance=}, … }, width   then font:glyphs(list, x, y, colour)
              joins letters the way their script needs (needs HarfBuzz: nc.can_shape() says)
bytes       nc.from_base64(text) → bytes
pictures    nc.picture(path) → pic   nc.picture_from_pixels(w, h, bytes) → pic   (made in memory)
            pic:size() → w, h   pic:draw(x, y [, w, h])   (PNG, JPG, BMP, GIF's first frame …)
the glass   nc.glass(layer_name, shader [, order]) → true | false, why   nc.glass(layer_name, "") removes it
            nc.glass_layers() → { {name=, order=}, … }   nc.glass_value(name, a [, b, c, d])   nc.gpu()
            (extensions use needle.glass: the layer is named after them and goes when they're off)
window      nc.title(words)  nc.fullscreen(true)  nc.window_size() → w, h  nc.window_size(w, h)  nc.quit()
            nc.pointer("text" | "hand" | "arrow" | …)  nc.clipboard() / nc.clipboard(text)  nc.time()
            nc.held() → {ctrl, shift, alt, super}
files       nc.list(folder) → { {name=, folder=}, … }   nc.info(path) → {size, modified, folder, file, mode}
            nc.make_folder(path)   nc.real_path(path)   nc.set_mode(path, mode)
programs    nc.run({"cmd", "arg"}, {folder=, env={"K=V"}}) → p   (never waits for anything:)
            p:write(text) → how many bytes it took now (send the rest later), or nil when it stopped listening
            p:read() / p:read_errors() → what arrived (at most 64 KB), "" for nothing yet, nil when it closed
            p:alive() → true | false, exit_code   p:kill()   p:close_input()   p:close() (stop it and let it go)
watching    nc.watch(path) → number   nc.unwatch(number)   nc.watch_news() → { {path, kind}, … }
            (extensions use needle.watch: news arrives as a signal, and stops when they're off)
places      nc.data_dir (Needle's files)   nc.config_dir (~/.config/needle)   nc.home
```

## Views, panels and overlays

A view draws itself in a rectangle and gets the keyboard's letters and the mouse when it's in front:

```lua
local Clock = needle.View:extend()
Clock.name = "clock"
function Clock:draw(x, y, w, h)
  nc.rect(x, y, w, h, needle.look.background)
  needle.look.font:text(os.date("%H:%M:%S"), x + 20, y + 20, needle.look.text)
  needle.wake_in(1)                       -- tick me again in a second, so the clock moves
end
function Clock:text(t) end                -- letters typed while it has focus
function Clock:mouse(kind, x, y, button, clicks) end   -- "down" / "up" / "move"
function Clock:wheel(dx, dy) end
```

A panel is a view **docked** to an edge; the page gets what's left:

```lua
local clock = Clock:new()
local dock = needle.dock(clock, "right", 300)       -- "left", "right", "top" or "bottom"; 300 pixels
dock.size = 0                                       -- minimised (change it any time: dragging, a key …)
needle.undock(clock)                                -- gone
```

Docks from different extensions sit side by side (the first docked is outermost) and never overlap. While a view
is being dragged it keeps the mouse, even outside itself, so resizing by dragging an edge just works. Where
everything goes is decided by the **layout** touch point (the docks, then the page); replace it only for a
whole new arrangement.

An **overlay** covers the whole screen above everything (the extension menu is one): `needle.overlay(view)`,
`needle.close_overlay(view)`. Keys for a view: give its commands a `when`, e.g.
`function() return needle.views.top() == my_view end`.

## The glass

Everything Needle draws goes to the screen through a pane of glass, made of **layers**: GPU shaders, one per
extension. The canvas goes through them from the lowest order to the highest, each seeing what the one before
made. With no layers it shows as it is. A CRT is one layer:

```lua
local ok, why = needle.glass([[
uniform float curve;
void main() {
  vec2 p = v_uv * 2.0 - 1.0;
  p *= 1.0 + curve * dot(p, p);                          // bend it like old glass
  vec2 uv = p * 0.5 + 0.5;
  if (uv.x < 0.0 || uv.y < 0.0 || uv.x > 1.0 || uv.y > 1.0) { color = vec4(0.0); return; }
  float line = 0.85 + 0.15 * sin(uv.y * u_size.y * 3.14159);   // scanlines
  vec4 now = texture(u_screen, uv) * line;
  color = max(now, texture(u_previous, v_uv) * 0.85);   // burn-in: last frame fades slowly
}]], 10)                                                  -- order 10: after layers with lower orders
nc.glass_value("curve", 0.08)
needle.animate(true)            -- if it moves by itself (flicker, u_time), draw every frame
```

Already there for you: `u_screen` (what's under your layer), `u_previous` (what *your layer* made last frame: for
burn-in, trails, phosphor glow), `u_size` (pixels), `u_time` (seconds), `v_uv` (where you are, 0 to 1), `color`
(what to show). `nc.glass_value(name, a, b, c, d)` gives one to four numbers to every layer: declare them as
`float`, `vec2`, `vec3` or `vec4`. A shader with a mistake changes nothing: `needle.glass` answers false and the
reason (its line numbers count from your shader's first line). Calling it again changes your layer;
`needle.glass(nil)` removes it, and turning your extension off removes it too. With no GPU (`nc.gpu()` is false,
as on a Raspberry Pi 3 or older) there's no glass, and drawing stays plain. Up to 16 layers.

## Program extensions and the bridge

A program extension is any program. Its `extension.txt`:

```
name: counter
kind: program
run: python3 -u main.py
```

Needle starts it inside its folder and they talk in lines: what Needle says arrives on the program's input, what
it prints goes to Needle. Words in a line are separated by **TABs**; inside a word write a tab as `\t`, a line
break as `\n`, a backslash as `\\`. What it prints on its error output goes to the journal.

```
program → Needle                          Needle → program
say <words>                               hello <protocol> <its name>
log <words>                               event <point> <args…>
on <touch point>                          run <command> <args…>
command <name> <about>                    reply <id> ok <answers…>
key <keys> <command>                      reply <id> error <why>
setting <name> <default> <about> [kind]   ask <id> before|replace|do <point> <args…>
                                          setting <name> <value>   (one of its settings changed)
call <id> <what> <args…>                  panel-size <panel> <w> <h>
before <point>                            panel-mouse <panel> <down|up|move> <x> <y> <button> <clicks>
replace <point>                           panel-wheel <panel> <dx> <dy>
answer <id> go | stop [answers…]          panel-text <panel> <letters>
       | original | done [answers…]       panel-key <panel> <keys>
action <name> <about>                     bye
signal <name> <about>
emit <name> <args…>
panel <name> <left|right|top|bottom> <size>
draw <name> <op> <op> …
panel-keys <name> <keys…>                 ("*" = every key but typing; "-ctrl+shift+*" leaves those to Needle)
overlay <name>  ·  overlay-close <name>   (a view over the whole window; draw on it like a panel)
mark <doc> <line> <col> <col> <underline|box|back> <colour>
margin <doc> <line> <colour> <words>  ·  marks-clear <doc>     (doc: its path; "" for the page shown)
line-look <doc> <line> <col> <col> <colour> [<col> <col> <colour> …]   (colours kept until that line changes)
cursor-look <bar|block|underline|usual> [colour]
panel-close <name>
bye
```

**Documents, places and arguments.** A document is named by its path; a page with no file yet is `(new page)`,
and `""` (or `(new page)`) in a line that names one means the page shown. Lines and columns count from 1;
columns count bytes of the line (UTF-8), and a span `<from> <to>` covers from `<from>` up to, not including,
`<to>`. In `event` and `ask` lines, a touch point's arguments arrive as words: a document becomes its path, a
view or table becomes `key=value key=value …` (in values `\s` is a space, `\n` a line break, `\\` a backslash;
`ext.fields(word)` reads it back), `true`/`false` and numbers as they are. docs/REFERENCE.md lists every touch
point with its arguments.

**Stopping and replacing.** After `before <point>`, Needle sends `ask <id> before <point> <args…>` each time it
happens and waits for `answer <id> go` or `answer <id> stop [answers…]`. After `replace <point>`, it sends
`ask <id> replace …` and waits for `answer <id> original` (do it the usual way) or `answer <id> done
[answers…]`. `action <name>` makes a touch point of its own: doing it sends `ask <id> do <name> <args…>`, answered
with `done [answers…]`. Needle waits at most `bridge.answer_ms` (300 ms) and then goes on the usual way, so a slow
program slows Needle down but never stops it. While answering, the program may `call` Needle (to read the text,
say); its own hooks hit meanwhile are skipped, so nothing deadlocks. Answers arrive as words.

**Panels.** `panel side right 300` docks a panel named `side`. `draw side <op> <op> …` says what's in it (the
whole picture, each time); each op is one TAB-separated word: `clear <colour>`, `rect <x> <y> <w> <h> <colour>`,
`text <x> <y> <colour> <words…>`, `picture <x> <y> <w> <h> <path>` (reloaded when the file changes), and
`pixels <x> <y> <w> <h> <base64>` (w × h × 4 bytes, R G B A). Positions are inside the panel. Needle tells it the
panel's size, clicks, the wheel, typed letters, and the keys it asked for with `panel-keys` while it has focus.
That's enough for a file tree, a preview, or a browser streaming its picture.

The calls (`call 1 text` → `reply 1 ok <the words>`; `call 1 text doc=/x/y.py` for another open document):
`text`, `path`, `selection`, `cursor`, `set_cursor`, `select`, `remove`, `insert`, `replace_all`, `docs`, `open`,
`save`, `measure`, `ask` (a question on the bottom line, with choices), `command` (its own commands and Needle's),
`setting`, `set` (its own settings), `commands`, `focus` (give one of its panels the keyboard, or the page),
`focused`, `clipboard` (set it; reading it needs `power: full`), and `lua` (needs `power: full`). docs/REFERENCE.md says what
each does; Ctrl+E → 4 lists them too, with any added by Lua extensions
(`needle.bridge.add(name, about, function(rec, …) return answers end)`).

A program that ends with exit code 0, or says `bye`, is *stopped*; any other code is *failed*, with its last
error line as the reason. Its commands and hooks go with it. Lines waiting for a slow program are kept for it
(up to 4 MB; past that it's stopped as stuck), and a program that floods is read 500 lines a tick, so neither
can freeze Needle.

**power and the wall.** Without `power: full`, a program can't use the `lua` call, can't replace Needle's core
points (it may still stop them, with a reason), and changes only its own settings. While any of its calls runs it
can't save or change files in Needle's folder or any extension's. Inside its wall (with bubblewrap installed),
what its calls reach is held to the wall too: it opens only files the wall lets it read, and runs only its own
commands and Needle's.

## Power

Three levels, set by `power:` in extension.txt:

- **limited** (Lua only): the extension runs in a fenced world (`lua/sandbox.lua`). It reads, writes, lists,
  watches and opens files only in its own folder and its data folder (`~/.config/needle/data/NAME`); it can't
  start programs (so it can't reach the network); it can't change `needle` or `nc`, reach other extensions,
  the bridge, the menu, or other extensions' settings; no `debug`, no `require`, no bytecode. It still does what
  editing extensions do: hooks, commands, keys, views, docks, timers, the glass, and reading the pages *you*
  open. A save it makes, or a save it redirects through a `replace`, outside its folder is refused.
- **normal** (the default): everything Needle's own code can do.
- **full** (programs): normal, plus running Lua inside Needle through the bridge, and replacing core points.

A limited extension also can't replace Needle's core points (`doc.save`, `key`, `command` … it may stop them),
take a key another extension's command has, reach Needle's own classes (`Doc`, `DocView`, `View`, `look` are
read-only to it), or run other extensions' commands.

`limited` is a fence, inside Needle's own process. For code you don't trust at all there's a **wall**:
`wall: yes` in a Lua extension's extension.txt runs its init.lua in its own process (`needle --host`), inside
the same bubblewrap wall as programs, with a `needle` shaped like the real one (`sdk/lua/host.lua` lists what it
has: commands, keys, every kind of hook, settings, the page and documents, ask, panels, marks; not drawing with
`nc` or hooks on every frame). Programs are always walled (when bubblewrap is installed), except one with
`power: full` and `wall: no`, which runs as you (a terminal has to: it runs your shell). That one asks you
first, even if it comes with Needle: it stays off until you turn it on in the manager (Space) and allow it.

## When something fails

Needle is built so that an extension's mistakes stay that extension's:

- **a mistake in extension.txt**: listed in Ctrl+E under its extension, with the line
- **a mistake in the code** (it won't even run): the extension *fails*; Ctrl+E shows the message, file and line
- **an error while loading**: it fails, and everything it made so far is taken away again
- **an error later** (in a hook, a command, while drawing): Needle writes it in the journal (with the whole
  traceback) and carries on. A failing `before`/`after` is skipped; a failing `replace` falls back to the
  original (unless it had already called it, so nothing happens twice); a view that fails to draw says so in its
  place, and a layout area that makes no sense is skipped. The extension stays on, marked with its error count
- **code that runs too long** (an endless loop): after 2 seconds it's stopped with an error, like any other
- **a program that crashes, floods or stops listening**: it *fails* (or is read a bit at a time); Needle goes on

What Needle can't stop: a Lua extension without a wall has your power, so it *can* end Needle on purpose
(`os.exit`), delete files, or replace Needle's own functions. Give the ones you don't trust `wall: yes` (or write
them as programs: those are walled anyway). If an extension swallows your keys, **Ctrl+Shift+Escape** turns
every extension off for this run; no extension can take that key. If Needle ever stops answering, Ctrl+C (or
`kill`) twice ends it.

To find it: **Ctrl+E**. EXTENSIONS shows what failed and why; **J** shows only that extension in the journal;
**Enter** on a failure opens the file at the line. `needle --check` prints the same from a terminal.
`needle --safe` starts with no extensions at all.

## Rules every extension follows

These keep any number of extensions understandable:

1. **extension.txt says what it is**, before any of its code runs. `about:` is one honest line.
2. **Change Needle only through touch points** (and `nc`). Never edit Needle's own files from an extension:
   then turning it off really undoes it.
3. **Name things after yourself**: commands `NAME:verb`, settings `NAME.thing` (ext.setting does it),
   your own touch points `NAME.something`. Then the menu can show who did what.
4. **Ask Needle, so it can take it back**: `needle.glass`, `needle.later`/`every`, `needle.watch`, `needle.dock`,
   `needle.unkey`, `needle.animate` all go by themselves when you're off. Undo what Needle can't see (a colour you
   set in `needle.look`, a function you swapped, a program you ran yourself with `nc.run`) in `ext.cleanup`.
5. **Ask for the least power that works.** `power: limited` if it only needs its own folder.
6. **Say what you need** with `needs:` instead of hoping the other one loaded first.
7. **Make your own touch points** for the things other extensions might want to change. Then your extension
   is as moddable as Needle.
8. **Keep it readable**: say at the top of each file what it does; one file per job.

## Sharing an extension

An extension is a folder: zip it, or put it in a Git repository. To add someone's:
`git clone URL ~/.config/needle/extensions/NAME`, then Ctrl+E (or I in the manager, Ctrl+Shift+X). Read it
first: a Lua extension can do anything you can do. If you don't trust it, add `wall: yes` to its extension.txt.

## How Needle's own extensions do it (recipes)

Each idea Needle was planned with is now an extension, made the same way yours would be. To do the same, read it:

- **a settings screen**: `extensions/settings` (`needle.settings.list`, `settings.of`, `needle.set`, an overlay)
- **a start screen**: `extensions/dashboard` (an overlay opened on `start`; `needle.dashboard.add` for entries)
- **a screen effect**: `extensions/crt` (two layers of the glass: `needle.glass(shader, order, part)`,
  `u_previous` for burn-in, `nc.glass_value`; clicks bent to match by replacing `mouse`)
- **line numbers, brackets, indenting, find and replace**: `extensions/editor-basics` (`page.margin`,
  `page.draw_margin`, `page.draw_line`, before `doc.insert`, `doc:together` for one undo)
- **changing keys**: `extensions/keys` (`needle.commands.keys`, `needle.unkey` + `needle.key`)
- **colouring code**: `extensions/colours` (replace `page.draw_line`); from a program: `line-look`
- **a folder tree**: `extensions/files` · **panels with tabs**: `extensions/panels` (`needle.panels.add`)
- **pictures and documents**: `extensions/media` (replace `open`; `nc.picture`; a program for PDF and DOCX)
- **a browser in a panel**: `extensions/litehtml` (C++) and `extensions/netsurf` (Python): programs drawing
  a panel with `picture`, getting its clicks and keys
- **a program with no wall, in C**: `extensions/terminal` (`power: full`, `wall: no`; it speaks the bridge's
  lines itself, with no SDK: `call`, `panel`, `draw`, `panel-keys`, `overlay`)
- **errors from a language server**: `extensions/lsp` (Python): `mark`, `margin`, `ask` with choices, `doc=`
- **a live view of your code's output**: `extensions/live` (a panel; on `doc.save`, or after a pause in typing)
- **other scripts (Hindi, Arabic …)**: `extensions/languages` (`font:fallback`, `font:shape`, `font:glyphs`)
- **tiny screens**: `extensions/tiny-screen` (a compact `layout`; `nc.pixels` sent to a program for an OLED)
- **background work**: `needle.task` (see the reference)
