# Needle reference

Made by Needle from itself (`lua/reference.lua` and what's running): if it's here, it exists; if it exists, it's here (tests/reference.lua checks both). The guide, with examples, is docs/EXTENSIONS.md.

## The needle table (Lua)

| | |
|---|---|
| `needle.before(point, fn)` | Run fn(args…) before a touch point. Return needle.STOP to stop it (needle.STOP, x answers x instead). |
| `needle.after(point, fn)` | Run fn(answer, args…) after a touch point. |
| `needle.replace(point, fn)` | Run fn(original, args…) instead of a touch point; call original(args…) to still do the usual. |
| `needle.on(point, fn)` | Hear a signal (or an action, after it happened): fn(args…). |
| `needle.call(point, …) → answers` | Do an action, with every hook. |
| `needle.emit(point, …)` | Send a signal. |
| `needle.action(name, about, fn [, {args=, answer=}])` | Make a touch point of your own that others can hook. |
| `needle.signal(name, about [, {args=}])` | Make a signal of your own. |
| `needle.STOP` | What a before-hook returns to stop a touch point. |
| `needle.command(name, about, fn [, when])` | A command. when() → false hides it (keys for views: when the view is on top). |
| `needle.key(keys, command)` | A key for a command: "ctrl+alt+h". The newest key wins; Ctrl+Alt+K shows them all. |
| `needle.unkey(keys [, command])` | Take a key away (Needle's own too) until your extension is off. |
| `needle.run(name, …) → answers` | Run a command by name. |
| `needle.say(words [, seconds])` | Words on the bottom line. |
| `needle.ask{label=, text=, done=fn(answer), suggest=fn(text) → list, cancel=fn}` | Ask on the bottom line. suggest gives what Tab offers. |
| `needle.setting(name) → value` | A setting's value (its default if it's not set, or set wrong). |
| `needle.set(name, value) → true \| nil, why` | Change a setting: checked against its kind, saved, and setting.changed is sent. nil: back to its default. |
| `needle.open(path) → doc` | Open a file (or show it, if it's open already). |
| `needle.show(doc)` | Put a document on the page. |
| `needle.current_doc() → doc` | The document on the page. |
| `needle.docs` | Every open document. |
| `needle.main` | The page (a DocView): needle.main.doc is its document. |
| `needle.View` | The kind every view is made from: needle.View:extend(), then :draw(x, y, w, h), :mouse, :wheel, :text. |
| `needle.Doc` | Documents: needle.Doc.new([path]), and needle.Doc.moves[name] = fn(doc, n) → l, c (a new way to move). |
| `needle.DocView` | The page's kind: DocView.command(name, about, keys, fn(view, doc)), DocView.move_commands(move, key). |
| `needle.overlay(view)` | Put a view over everything (until close_overlay). |
| `needle.close_overlay(view)` | Take an overlay away. |
| `needle.dock(view, side, size) → dock` | Dock a view at an edge (left, right, top, bottom); dock.size = 0 minimises it. |
| `needle.undock(view)` | Take a docked view away. |
| `needle.focus` | The view the keyboard is on (needle.views.focus(view) moves it). |
| `needle.views` | The views: views.top() (the overlay in front), views.focus(view), views.areas (where each is), views.line_height(). |
| `needle.look` | Colours and the font: look.font, look.text, look.background, look.dim, look.selection, look.cursor, look.size. |
| `needle.line` | The bottom line: line.message (what it says), line.asking (the question, while one is asked). |
| `needle.later(seconds, fn) → timer` | fn() once, later. timer:stop(). |
| `needle.every(seconds, fn) → timer` | fn() again and again. timer:stop(). |
| `needle.task(fn(task) [, {done=, failed=}]) → task` | Background work in pieces between frames: task.pause(), task.sleep(s), task.run(argv) → out, err, code. |
| `needle.watch(path) → watch \| nil, why` | Watch a file or folder: the signal file.changed (path, kind). watch:stop(). |
| `needle.wake_in(seconds)` | Draw and tick again in that long (a clock that moves). |
| `needle.animate(true \| "glass" \| false)` | Draw every frame while something moves ("glass": only the glass). |
| `needle.glass(shader [, order [, part]]) → true \| false, why` | Your layer(s) of the glass (GPU shaders). glass(nil) removes them. |
| `needle.journal` | journal.add(kind, who, text), journal.entries, journal.of(name). |
| `needle.extensions` | Every extension: list, by_name, turn_on(name), turn_off(name), reload(name), find_new(), needed_by(name), give_kind(…). |
| `needle.settings` | Every setting: settings.list, settings.of(owner), settings.define(name, default, about [, kind]), settings.kind(spec). |
| `needle.commands` | Every command: commands.list, commands.names(), commands.keys, commands.keys_for(name), commands.ready(c). |
| `needle.touch` | The touch points themselves: touch.points (name → kind, about, args, hooks, calls), touch.owner. |
| `needle.services` | What extensions asked for: services.of(name) → timers, tasks, watches, glass … |
| `needle.sandbox` | power: limited: sandbox.limited (the fenced extensions), sandbox.inside(name, path). |
| `needle.explain` | Mistakes explained: explain.closest(word, list), explain.did_you_mean(word, list), explain.check(…). |
| `needle.started` | true once Needle has started (the signal start was sent). |
| `needle.version` | Needle's version. |
| `needle.bridge` | (the bridge extension) bridge.add(name, about, fn(rec, …) → answers): a call programs can use; bridge.calls, bridge.running. |
| `needle.menu` | (the menu extension) the extension menu's view. |
| `needle.dashboard` | (the dashboard extension) dashboard.add{ title =, key =, run = fn [, section =] }: an entry on the start screen. |
| `needle.panels` | (the panels extension) panels.add{ title =, view = } → a panel on the right, with tabs. |
| `needle.files` | (the files extension) the folder tree: files.root, files.rebuild(). |
| `needle.colours` | (the colours extension) how code is coloured. |
| `needle.languages` | (the languages extension) scripts and fonts for other languages. |
| `needle.format` | (the format extension) format(doc): tidy a document with its formatter. |

## An extension's own table: `local ext = ...`

| | |
|---|---|
| `ext.name` | The extension's name. |
| `ext.dir` | Its folder. |
| `ext.file(path) → full path` | A file in its folder. |
| `ext.get(name) → value` | One of its settings ("speed" is NAME.speed). |
| `ext.set(name, value) → true \| nil, why` | Change one of its settings. |
| `ext.setting(name, default, about [, kind]) → value` | Make a setting in code (better: a `setting:` line in extension.txt). |
| `ext.say(words)` | The bottom line, with its name. |
| `ext.log(words)` | The journal, under its name. |
| `ext.record(kind, text)` | The journal, with a kind of your own. |
| `ext.cleanup(fn)` | fn() when it's turned off or reloaded: undo what Needle can't see. |

## The C door: nc

| | |
|---|---|
| `nc.rect(x, y, w, h, colour)` | A filled rectangle (#rrggbb or #rrggbbaa). |
| `nc.clip(x, y, w, h) / clip()` | Draw only inside a rectangle / everywhere again. |
| `nc.size() → w, h` | The window's size in pixels. |
| `nc.redraw()` | Draw again soon. |
| `nc.pixels([x, y, w, h]) → w, h, bytes` | What's drawn so far, R G B A per pixel. |
| `nc.font(path, size) → font \| nil, why` | A font: font:text(words, x, y, colour) → x, font:width(w), font:height(), font:ascent(), font:fallback(f), font:shape(w), font:glyphs(w). |
| `nc.can_shape() → bool` | Is HarfBuzz there (joined scripts)? |
| `nc.picture(path) → picture \| nil, why` | A picture (PNG, JPEG, GIF, BMP, PPM …): picture:draw(x, y [, w, h]), picture:size(). |
| `nc.picture_from_pixels(w, h, bytes) → picture` | A picture from R G B A bytes. |
| `nc.info(path) → {size, modified, folder} \| nil, why` | What a file is. |
| `nc.list(folder) → entries \| nil, why` | What's in a folder: { name, folder }. |
| `nc.make_folder(path)` | Make a folder. |
| `nc.real_path(path) → path` | The path with links and .. resolved. |
| `nc.run(argv [, {folder=, env=}]) → program \| nil, why` | Start a program: p:read(), p:read_errors(), p:write(t), p:alive() → alive, code, p:close(). |
| `nc.watch(path) → id` | Watch a file or folder (needle.watch does this for you, and takes it back). |
| `nc.unwatch(id)` | Stop watching. |
| `nc.watch_news() → list` | What changed since last asked (Needle asks every tick). |
| `nc.clipboard([text]) → text` | Read or set the clipboard. |
| `nc.time() → seconds` | A clock in seconds (with fractions). |
| `nc.sleep(seconds)` | Wait (don't: it stops everything). |
| `nc.held() → {ctrl, shift, alt, gui}` | Which modifier keys are down. |
| `nc.pointer() → x, y` | Where the mouse is. |
| `nc.title(text)` | The window's title. |
| `nc.fullscreen(on)` | Full screen or not. |
| `nc.window_size(w, h)` | Ask for a window size. |
| `nc.set_mode(mode)` | Needle's own drawing mode (internal). |
| `nc.show_now()` | Show what's drawn now (tests). |
| `nc.frames(on \| "glass")` | Draw every frame (needle.animate does this for you). |
| `nc.gpu() → bool` | Is there a GPU (and so the glass)? |
| `nc.glass(name, shader, order) → ok, why` | A layer of the glass (needle.glass does this for you). |
| `nc.glass_layers() → list` | The glass's layers. |
| `nc.glass_value(name, a [, b, c, d])` | A number (or vec2–4) every glass layer can read. |
| `nc.from_base64(text) → bytes` | Decode base64. |
| `nc.quit()` | End Needle. |
| `nc.home` | Your home folder. |
| `nc.config_dir` | Needle's settings folder (~/.config/needle). |
| `nc.data_dir` | Where Needle itself is. |

## Touch points

| point | kind | args | what |
|---|---|---|---|
| `bye` | signal |  | Needle is closing. |
| `colours.kind` | action (colours) | kind, piece | The colour for one kind of piece (keyword, string, comment, number, plain, heading, hash). |
| `command` | action | name, … | Runs a command by its name. |
| `composing` | signal | text, start, length | Typing in progress from an input method (Hindi, Japanese …): not typed yet. |
| `doc.changed` | signal | doc, change {kind = insert/remove, l, c, to_l, to_c, text, undo, redo} | A document changed (typing, removing, undo, redo): once per change, saying what changed. |
| `doc.insert` | action | doc, text | Types text at the cursor, replacing what's selected. |
| `doc.moved` | signal | doc | A document's cursor moved. |
| `doc.open` | action | path | Reads a file into a new document. |
| `doc.remove` | action | doc, l1, c1, l2, c2 | Removes the words from (l1, c1) up to (l2, c2). |
| `doc.save` | action | doc, path (nil: its own) | Writes a document to its file. |
| `draw` | action | w, h | Draws the whole screen: the areas, the overlays, then the bottom line. |
| `draw.line` | action | x, y, w, h | Draws the bottom line (where Needle says things and asks). |
| `drop` | action | path | A file was dropped on the window: opens it. |
| `extension.loaded` | signal | its record | An extension finished loading. |
| `extension.off` | signal | its record | An extension was turned off, failed or is reloading: everything it made is being taken away. |
| `file.changed` | signal | path, kind (changed/made/gone/moved) | A file or folder being watched (needle.watch) changed on disk. |
| `files.row` | action (files) | row {path, name, folder, depth} | What one row of the folder tree says. |
| `files.row_colour` | action (files) | row {path, name, folder, depth} | The colour of one row's words (nil: the usual colour). |
| `focus` | signal | true / false | The window got or lost the keyboard. |
| `key` | action | keys ("ctrl+s"), repeating (true while held down) | A key was pressed: runs the command bound to it, if it can run now. |
| `key_up` | signal | keys | A key was let go. |
| `layout` | action | w, h | Decides where each view goes: the docks around the edges, the page in what's left. Answers { {view=, x=, y=, w=, h=}, … }. |
| `mouse` | action | kind (down/up/move), x, y, button, clicks | The mouse was pressed, let go or moved: goes to the view under it (or the one being dragged). |
| `open` | action | path | Opens a file on the page. |
| `page.draw_cursor` | action | view, doc, x, y, h | Draws the cursor. |
| `page.draw_line` | action | view, doc, line, x, y | Draws one line of the page's words. |
| `page.draw_margin` | action | view, doc, line, x, y, w | Draws in the left margin, once per line. |
| `page.margin` | action | view, doc | How much room the page leaves on its left (for line numbers and such). |
| `page.shown` | signal | view, doc | A document was put on a page. |
| `panels.closed` | signal (panels) | panel | A panel was closed. |
| `panels.opened` | signal (panels) | panel | A panel was added. |
| `quit` | action |  | Closes Needle (asks first if something isn't saved). |
| `resized` | signal | w, h (pixels) | The window changed size. |
| `setting.changed` | signal | name, value | A setting changed. |
| `start` | signal |  | Needle has started: every extension is loaded and the files are open. |
| `status` | action | doc (the page's document, if any) | The words on the bottom line when nothing is said or asked. |
| `text` | action | text | Letters were typed: go to the view that has the keyboard. |
| `tick` | signal | time in seconds | About 2 to 60 times a second (more while programs run or something animates). |
| `touch` | signal | kind (down/up/move), finger, x, y, pressure | A finger on a touch screen. |
| `wheel` | action | dx, dy | The mouse wheel turned: goes to the view under the mouse. |

## A program says (the bridge)

| line | what |
|---|---|
| `action <name> <about>` | a touch point of its own: doing it sends ask <id> do <name> <args…> → answer <id> done [answers…] |
| `answer <id> go | stop | original | done [answers…]` | the answer to an ask |
| `before <point>` | ask me before it happens: ask <id> before <point> <args…> → answer <id> go \| stop [answers…] |
| `bye` | I'm done |
| `call <id> <what> <args…>` | ask Needle (a call, below) → reply <id> ok <answers…> \| reply <id> error <why> |
| `command <name> <about>` | a command; running it sends run <name> <args…> |
| `cursor-look <bar|block|underline|usual> [colour]` | how the cursor looks |
| `draw <name> <op> <op> …` | what's in a panel: clear <c>, rect <x> <y> <w> <h> <c>, text <x> <y> <c> <words>, picture <x> <y> <w> <h> <path>, pixels <x> <y> <w> <h> <base64> |
| `emit <name> <args…>` | send a signal |
| `key <keys> <command>` | a key for a command |
| `line-look <doc> <line> <col> <col> <colour> …` | colours for parts of a line, kept until that line changes |
| `log <words>` | write in the journal |
| `margin <doc> <line> <colour> <words>` | a sign in a line's margin |
| `mark <doc> <line> <col> <col> <underline|box|back> <colour>` | a mark on a document's words, drawn every frame |
| `marks-clear <doc>` | take away all its marks on a document |
| `on <point>` | tell me when it happens → event <point> <args…> |
| `overlay <name>` | a view over the whole window (draw on it like a panel) |
| `overlay-close <name>` | close it |
| `panel <name> <left|right|top|bottom> <size>` | a panel it draws |
| `panel-close <name>` | close a panel |
| `panel-keys <name> <keys…>` | the keys its panel gets while it has focus |
| `replace <point>` | ask me instead: ask <id> replace <point> <args…> → answer <id> original \| done [answers…] |
| `say <words>` | show words on the bottom line |
| `setting <name> <default> <about> [kind]` | a setting (better: a setting: line in extension.txt) |
| `signal <name> <about>` | a signal of its own |

## Needle says to a program

| | |
|---|---|
| `hello <protocol> <its name>` | Once, at the start. Its environment has NEEDLE_EXTENSION, NEEDLE_DATA (its own folder), NEEDLE_SDK. |
| `event <point> <args…>` | Something it asked to hear about happened. A document is its path; a table is "key=value …". |
| `run <command> <args…>` | One of its commands was run. |
| `reply <id> ok <answers…> \| reply <id> error <why>` | The answer to a call. |
| `ask <id> before\|replace\|do <point> <args…>` | Needle waits (at most bridge.answer_ms) for its answer. |
| `setting <name> <value>` | One of its settings changed. |
| `panel-size <panel> <w> <h> · panel-mouse <panel> <down\|up\|move> <x> <y> <button> <clicks>` | Its panel's size; the mouse in it. |
| `panel-wheel <panel> <dx> <dy> · panel-text <panel> <letters> · panel-key <panel> <keys>` | The wheel, letters and keys in its panel. |
| `bye` | Needle is ending: end too. |

## A program's calls (`call <id> <what> [doc=<path>] <args…>`)

| call | what |
|---|---|
| `ask` | <question> [start text] [choices…]: ask on the bottom line → the answer (error "cancelled" if they don't); choices are offered as they type |
| `clipboard` | [text]: put text on the clipboard; with none → what's there (reading it needs power: full) |
| `command` | <name> <args…>: run a command (a walled program: its own and Needle's, not other extensions') |
| `commands` | → every command's name |
| `cursor` | → line, column (in bytes) |
| `docs` | → every open document (its path, or "(new page)"); the page shown first |
| `focus` | [panel name]: give that panel (or overlay) of its own the keyboard; none → the page |
| `focused` | → the name of its panel that has the keyboard, or nothing |
| `insert` | <words>: type words at the cursor |
| `lua` | <code>: run Lua inside Needle → what it returns (needs power: full) |
| `measure` | <words> → how wide they are on the page, and a line's height (pixels) |
| `open` | <path>: open a file (a walled program: only what its wall lets it read) |
| `path` | → the page's file (empty for a new page) |
| `remove` | <line> <col> <line> <col>: delete the words between two places |
| `replace_all` | <words>: the page becomes these words |
| `save` | save the page |
| `select` | <line> <col> <line> <col>: select from one place to the other |
| `selection` | → the selected words |
| `set` | <name> <value>: change one of its own settings (error: why it was refused) |
| `set_cursor` | <line> <column>: move the cursor |
| `setting` | <name> → its value |
| `text` | → all the words of the page |

## Kinds of setting (`setting: name = default | kind | what it does`)

`on/off` · `number` · `number A to B` · `whole number` · `whole number A to B` · `one of a, b, c` (add `a colour` to allow #rrggbb too) · `colour` · `key` · `file` · `folder` · `words`. Left out: guessed from the default.

## extension.txt fields

`name` · `about` · `kind` (lua, program) · `run` · `needs` · `version` · `author` · `power` (limited, normal, full) · `key` · `needle` · `setting` · `network` (yes, no) · `reads` (own, home, everything) · `wall` (yes: a Lua extension in its own walled process) · `x_anything` (your own).

