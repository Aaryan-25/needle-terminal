# How Needle works inside

## Reading this

You don't need to read code to understand Needle. This guide follows what happens, step by step, from the moment it starts to the moment a letter appears on the page. The file names are there so you know where each part lives.

## The big picture

Needle is three layers, each knowing less than the one above:

1. **The C core** (`src/`): the small part that talks to the computer. It opens the window, reads keys and the mouse, draws letters and rectangles, starts programs, watches files. It never decides what anything *means*.
2. **Needle itself, in Lua** (`lua/`): the notepad. It decides what a key does, what a document is, how a page is drawn. Every one of those decisions is a **touch point**: a named place that extensions can hook.
3. **Extensions** (`extensions/`, and yours in `~/.config/needle/extensions/`): everything else, from line numbers to the terminal. Each hooks the touch points it needs.

So when you change how Needle behaves, you never edit Needle: you add or change an extension.

## 1. Starting

1. `main.c` opens the window and starts Lua.
2. `lua/start.lua` builds the `needle` table (what every extension uses): the journal, touch points, settings, commands, the look, the page, the bottom line.
3. `lua/extensions.lua` looks in Needle's own `extensions/` folder, then in yours. It reads each one's `extension.txt` first, with no code yet, so it knows what each is and what it needs.
4. It puts them in order (what an extension needs loads before it) and loads each one. One that fails is taken away again cleanly, and Ctrl+E says why; the others carry on.
5. The files you asked for open, and the signal `start` goes out.

## 2. The loop

From then on, Needle waits for something to happen, and does nothing in between (`main.c`):

1. **Something happens**: a key, a letter, a click, the window changing size, a file changing on disk, a program saying something.
2. **The C core names it** and hands it to Lua (`needle_event` in `start.lua`). That's all C does with it.
3. **Lua passes it through a touch point**: a key goes through `key`, then `command`; typing goes through `text`, then `doc.insert`. At each one, extensions' hooks run: *before* (they can stop it), *instead* (they can replace it), *after* (they see what happened).
4. **If anything changed, it draws.** The layout puts the docks (panels) round the edges and the page in the middle (`views.lua`); each view draws itself onto a picture in memory (`canvas.c`, letters by `letters.c`).
5. **The glass** puts that picture on the screen (`glass.c`): through GPU shaders when an extension added some (the CRT is one), or as it is. With no graphics chip, it draws plain.

## 3. Typing a letter, all the way

You press **a**:

- SDL tells the C core; the C core tells Lua "text: a".
- Lua sends it through the `text` touch point, then to the page, which calls `doc.insert`. **editor-basics** hooks `doc.insert` before it happens (that's how a `(` gets its `)`).
- The document changes (`doc.lua`): the line, the cursor, and an undo step. The signal `doc.changed` goes out: **colours**, **lsp**, **live** hear it.
- Needle draws: `docview.lua` draws each line through `page.draw_line` (that's where colours paint keywords), the margin through `page.draw_margin` (line numbers), the cursor through `page.draw_cursor`.

## 4. Two kinds of extension

- **Lua extensions** run inside Needle. They can do anything Needle's own code does. The fastest kind.
- **Program extensions** are any program, in any language. Needle starts it and they talk in **lines of words**, through the **bridge** (`extensions/bridge`). The program can hear and stop touch points, add commands and keys, and draw its own panels. `programs.c` reads and writes its lines without ever waiting, so a slow program never freezes Needle. The terminal is one: a program in C that runs your shell and draws it in a panel.

Program extensions run inside a **wall** (bubblewrap): they see only their own folder unless they ask for more. A Lua extension can ask for a wall too (`wall: yes`).

## 5. Taking things back

Everything an extension makes *through Needle* (hooks, commands, keys, panels, timers, glass layers) is written down as its own. Turn it off, and all of it goes: a key it took comes back, a command it replaced comes back. That's why every extension can be turned off safely, and why Ctrl+Shift+Escape can always get you out.

## 6. Where things are kept

- **Settings** (`settings.lua`): every setting, with its kind, so a wrong value is refused. Kept in `~/.config/needle/settings.txt`.
- **The journal** (`journal.lua`): everything that happened, loads, failures with file and line, programs talking. Ctrl+E → 3.
- **Keys** (`commands.lua`): every key is a command's key; the **keys** extension shows and changes them.

## Three rules that keep it findable

1. **C never decides what anything does.** It only names events and passes them to Lua.
2. **Everything Needle does goes through a touch point.** So any of it can be changed by an extension.
3. **Only `extensions.lua` loads code**, and everything an extension makes is owned by it.

So when something goes wrong: Ctrl+E names the extension; its journal shows what it did; and the touch point it hooked is where it happened.
