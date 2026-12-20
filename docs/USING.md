# Using Needle

## What Needle is

Needle is a notepad. On its own it opens, types, selects, copies, undoes and saves. Everything else here comes from the extensions that come with it, and each can be turned off (Ctrl+Shift+X).

## Writing

| Keys | What they do |
|---|---|
| Ctrl+N | a new, empty page |
| Ctrl+O | open a file (Tab completes the name) |
| Ctrl+S / Ctrl+Shift+S | save / save as |
| Ctrl+Q | quit (it asks about unsaved pages) |
| Ctrl+Z / Ctrl+Y | undo / redo (typing a word is one undo) |
| Ctrl+A, Ctrl+C, Ctrl+X, Ctrl+V | select all, copy, cut, paste |
| arrows, Home, End, Page Up/Down | move (with Shift: select) |
| Ctrl+Home / Ctrl+End | the start / end of the page |
| Ctrl+← / Ctrl+→ | a word at a time |
| Ctrl+Backspace / Ctrl+Delete | delete a word |
| double click / triple click | pick a word / a line |
| Ctrl+F, F3, Ctrl+H | find, the next match, replace all |
| Alt+↑ / Alt+↓ | move the line up or down |
| Ctrl+Shift+D / Ctrl+Shift+K | copy the line / delete the line |
| Tab / Shift+Tab on a selection | indent / un-indent |

Line numbers, the current line, matching brackets, auto-indent and closing pairs come from **editor-basics**. Code is coloured by **colours**; **format** tidies it with your language's formatter (Ctrl+Shift+I).

## Around the page

| Keys | What they do |
|---|---|
| Ctrl+Alt+D | the start screen (START, your recent files, OPTIONS, LEARN) |
| Ctrl+B | the folder tree on the left; Ctrl+Shift+E goes into it |
| (in the tree) arrows, Enter, Ctrl+Enter | move, open, open beside the page |
| (in the tree) n, m, F2, Delete, h | new file, new folder, rename, delete, show hidden files |
| Ctrl+Alt+O | open a file beside the page, in a panel on the right |
| F6 | between the page and the panels |
| Ctrl+Alt+PageUp / PageDown | between panels |
| Ctrl+Alt+← / → | panels narrower / wider |
| Ctrl+Alt+M / Ctrl+Alt+W | minimise the panels / close one |
| Ctrl+Shift+P | run any command by its name |

## The terminal

**Ctrl+`** opens your shell in a panel at the bottom; Ctrl+` again goes back to the page, and back. **Ctrl+Shift+`** puts it over the whole window. The wheel (or Shift+PageUp/PageDown) scrolls back; drag to pick words, **Ctrl+Shift+C** copies them, **Ctrl+Shift+V** pastes. Its settings (the shell, the height, how much it keeps, its colours) are in Ctrl+, → terminal.

It runs your shell as you, with no wall, so it stays off until you allow it once: Ctrl+Shift+X, pick terminal, Space.

## Seeing more

| Keys | What it does |
|---|---|
| Ctrl+Alt+L | the live view: runs the program on your page and shows what it prints (again on every save) |
| Ctrl+Alt+U | open a web page in a browser panel (litehtml or NetSurf; it asks which when both are on) |
| opening a picture, PDF or document | **media** shows pictures and PDFs in a panel, and Word/ODT documents as text |
| Ctrl+Alt+C | the CRT screen (curved glass, scanlines; its look is in settings) |
| Ctrl+Alt+I | the map (what the file is, which Guix program it belongs to; needs Mask) |
| F1, Ctrl+Space, F12 | (with a language server installed) what's under the cursor, completion, go to where it's defined |

## Settings and extensions

| Keys | What it does |
|---|---|
| Ctrl+, | every setting: pick Needle or an extension on the left; INFO says what it is and what it needs |
| Ctrl+Shift+X | the extension manager: Space turns one on or off, I installs one from a Git link |
| Ctrl+Alt+K | every key; change any of them |
| Ctrl+E | the extension menu: what's on, what failed and why, the journal, and the guides |
| Ctrl+Shift+Escape | every extension off for now: the way out if one misbehaves |

A setting changes at once. Settings are kept in `~/.config/needle/settings.txt`, keys you changed in `keys.txt`, your own extensions in `extensions/`.

## When something goes wrong

- **Something stopped working**: Ctrl+E shows which extension failed and why; Enter on it opens the line.
- **Keys do nothing**: an extension may be taking them. Ctrl+Shift+Escape turns every extension off for this run.
- **It won't start right**: `needle --safe` starts the bare notepad, with no extensions; `needle --check` prints what loaded and what failed.
- **A program extension waits**: it needs something that isn't there (a tool, or the bridge); its INFO in Ctrl+, says what.

## Small screens and old computers

`NEEDLE_DRAW=plain needle` never uses the graphics chip (everything works except the glass, like the CRT). `NEEDLE_SIZE=480x320 needle` opens a small window; turn on **tiny-screen** for a compact layout.
