# Planned extensions

Your ideas for Needle's extensions, kept here so none is lost. Built so far: all six "must" ones: **panels**, **files**, **editor-basics**, **manager**, **dashboard**, **keys**. (Also coming with
Needle: menu, bridge, word-editing, command-palette, position.) Each one is an ordinary extension, built and turned off the
same way as any other, and follows docs/EXTENSIONS.md.

"Must" means it's needed before Needle is comfortable to use every day; "later" means it waits for those.

| # | Extension | Your words | Uses | When |
|---|---|---|---|---|
| 1 | **Extension manager** ✓ built (`manager`) | Extension manager with in-extension settings | `needle.extensions`, `needle.settings.list`, an overlay | must, **done** |
| 2 | **Start dashboard** ✓ built (`dashboard`) | A game-like menu or dashboard on the start screen, like Neovim's: basic navigation, user friendly, beginner friendly | overlay on `start`, commands | must, **done** |
| 3 | **Panels** ✓ built | Panels on the right, like Claude opens files on the right while making itself smaller; sizes for them, minimising | `needle.dock`, dragging; gives `needle.panels` to other extensions | must, **done** |
| 4 | **Folder tree** ✓ built (`files`) | A folder system like in VS Code | a docked view, `nc.list`, `needle.watch`, `needle.open` | must, **done** |
| 5 | **Code editor basics** ✓ built (`editor-basics`) | Common code editor extensions | `page.margin`, `page.draw_margin`, `page.draw_line`, `before("doc.insert")` | must, **done** |
| 6 | **Shortcut-keys manager** ✓ built (`keys`) | Shortcut-keys manager | `needle.commands.keys`, `needle.unkey`, `needle.key` | must, **done** |
| 7 | **CRT screen** ✓ built (`crt`) | CRT screen (from the CRT terminal), with all its look settings | `needle.glass` layer, `u_previous`, `nc.glass_value`, `needle.animate` | built: the old Needle's two-pass CRT, ported, with its presets |
| 8 | **Code structurer and colourer** ✓ built (`colours`, `format`) | Automatic code structurer, colourer, and stuff | `page.draw_line`, `doc.changed`, a formatter program before `doc.save` | built |
| 9 | **Languages manager** ✓ built (`languages`) | Languages manager | `font:fallback`, `font:shape` (HarfBuzz), `composing`, settings per language | built |
| 10 | **Media and docs opener** ✓ built (`media`) | Media opener. Docs opener. | replace `open`, `nc.picture`, a converter program for PDF/DOCX | built |
| 11 | **Live view** ✓ built (`live`) | The live system running on the right: HTML first, a smaller one for other languages, then Android | a program extension with a panel | built: runs your page's program on save and shows its output or picture (HTML through litehtml; Android still to come) |
| 12 | **Browser** (two extensions) ✓ built (`litehtml`, `netsurf`, `browse`) | A browser openable by commands. Never Chrome or Chromium. **litehtml** and **NetSurf**, one extension each; when both are there you choose which opens a page. Each is its own program drawing in a panel; it fetches through curl and every connection is shown. | program extensions with a panel, the bridge's `ask` call | both built, and `browse` (Ctrl+Alt+U) asks which |
| 13 | **Mask cages and rooms** | Invoke cages or rooms from the Mask, and have extensions from it | `run: mask run <cage> -- …`, commands that open rooms | later (needs Mask) |
| 14 | **Tiny screens / Raspberry Pi** ✓ built (`tiny-screen`) | (asked: can the port be an extension?) | `NEEDLE_SIZE`, `nc.window_size`, `nc.pixels` sent to the display | built |
| 15 | **Settings and info** ✓ built (`settings`) | "There needs be a settings manager for extensions." Info tab and settings as one extension. | INFO and SETTINGS tabs (Ctrl+,); settings written in extension.txt with a kind; wrong values refused; changes at once (programs hear `setting <name> <value>`) | built, waiting for your check |
| 16 | **Map** ✓ built (`map`) | The map: everything in the OS on the map, readable, through Mask | `mask where` / `mask source` in the background, a panel, `needle.files.open_folder` | built |
| 17 | **Terminal** ✓ built (`terminal`) | Needle is a notepad, not a terminal emulator: a terminal extension (panel by default, a key for the whole window) | a program with no wall, `panel`, `overlay`, `panel-keys` | built; rewritten in C (Dec 2026), the Python one removed |
| 18 | **Language servers** ✓ built (`lsp`) | Common code-editor features | `mark`, `margin`, `ask` with choices | built |

## Order for the "must" ones
1. ~~**Panels (3)**~~ done: the folder tree (4), and later the live view, browser and docs opener, sit in them.
2. ~~**Folder tree (4)**~~ and ~~**code editor basics (5)**~~ done.
3. ~~**Extension manager (1)**~~ done.
4. ~~**Start dashboard (2)**~~ and ~~**shortcut-keys manager (6)**~~ done.

## Not planned (said "not now")
- Audio, video, more than one window: big, and nothing above needs them yet.

## Built after the reviews
- **The terminal in C**: the Python terminal (and pyte) replaced by `terminal.c`; `tests/terminal_screen.lua`.
- **Background work**: `needle.task` (pieces between frames; `task.pause`, `task.sleep`, `task.run`).
- **Programs draw the page**: `line-look` (colours for parts of a line) and `cursor-look`, kept until the line changes.
- **lsp**: language servers (errors, hover, completion, definition).
- **netsurf** and **browse**.
