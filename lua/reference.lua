-- reference.lua: every piece an extension can use, in one list, so the reference can't go wrong:
--   reference.markdown() → docs/REFERENCE.md (made from this list and from Needle itself: its touch points,
--   the bridge's calls and lines, the kinds of setting). tests/reference.lua checks that every function Needle
--   has is listed here, that everything listed here exists, and that docs/REFERENCE.md is what this makes now.
-- To add a function to Needle: add its line here too (the test says so if you forget).

-- HOW THIS FILE FITS: a plain list of { "what you write", "what it does" } pairs, in sections. tools/reference.lua
-- (run by `make reference`) turns it into docs/REFERENCE.md; tests/reference.lua checks the list matches Needle.
local reference = {}

reference.needle = {
  { "before(point, fn)", "Run fn(args…) before a touch point. Return needle.STOP to stop it (needle.STOP, x answers x instead)." },
  { "after(point, fn)", "Run fn(answer, args…) after a touch point." },
  { "replace(point, fn)", "Run fn(original, args…) instead of a touch point; call original(args…) to still do the usual." },
  { "on(point, fn)", "Hear a signal (or an action, after it happened): fn(args…)." },
  { "call(point, …) → answers", "Do an action, with every hook." },
  { "emit(point, …)", "Send a signal." },
  { "action(name, about, fn [, {args=, answer=}])", "Make a touch point of your own that others can hook." },
  { "signal(name, about [, {args=}])", "Make a signal of your own." },
  { "STOP", "What a before-hook returns to stop a touch point." },
  { "command(name, about, fn [, when])", "A command. when() → false hides it (keys for views: when the view is on top)." },
  { "key(keys, command)", "A key for a command: \"ctrl+alt+h\". The newest key wins; Ctrl+Alt+K shows them all." },
  { "unkey(keys [, command])", "Take a key away (Needle's own too) until your extension is off." },
  { "run(name, …) → answers", "Run a command by name." },
  { "say(words [, seconds])", "Words on the bottom line." },
  { "ask{label=, text=, done=fn(answer), suggest=fn(text) → list, cancel=fn}", "Ask on the bottom line. suggest gives what Tab offers." },
  { "setting(name) → value", "A setting's value (its default if it's not set, or set wrong)." },
  { "set(name, value) → true | nil, why", "Change a setting: checked against its kind, saved, and setting.changed is sent. nil: back to its default." },
  { "open(path) → doc", "Open a file (or show it, if it's open already)." },
  { "show(doc)", "Put a document on the page." },
  { "current_doc() → doc", "The document on the page." },
  { "docs", "Every open document." },
  { "main", "The page (a DocView): needle.main.doc is its document." },
  { "View", "The kind every view is made from: needle.View:extend(), then :draw(x, y, w, h), :mouse, :wheel, :text." },
  { "Doc", "Documents: needle.Doc.new([path]), and needle.Doc.moves[name] = fn(doc, n) → l, c (a new way to move)." },
  { "DocView", "The page's kind: DocView.command(name, about, keys, fn(view, doc)), DocView.move_commands(move, key)." },
  { "overlay(view)", "Put a view over everything (until close_overlay)." },
  { "close_overlay(view)", "Take an overlay away." },
  { "dock(view, side, size) → dock", "Dock a view at an edge (left, right, top, bottom); dock.size = 0 minimises it." },
  { "undock(view)", "Take a docked view away." },
  { "focus", "The view the keyboard is on (needle.views.focus(view) moves it)." },
  { "views", "The views: views.top() (the overlay in front), views.focus(view), views.areas (where each is), views.line_height()." },
  { "look", "Colours and the font: look.font, look.text, look.background, look.dim, look.selection, look.cursor, look.size." },
  { "line", "The bottom line: line.message (what it says), line.asking (the question, while one is asked)." },
  { "later(seconds, fn) → timer", "fn() once, later. timer:stop()." },
  { "every(seconds, fn) → timer", "fn() again and again. timer:stop()." },
  { "task(fn(task) [, {done=, failed=}]) → task", "Background work in pieces between frames: task.pause(), task.sleep(s), task.run(argv) → out, err, code." },
  { "watch(path) → watch | nil, why", "Watch a file or folder: the signal file.changed (path, kind). watch:stop()." },
  { "wake_in(seconds)", "Draw and tick again in that long (a clock that moves)." },
  { "animate(true | \"glass\" | false)", "Draw every frame while something moves (\"glass\": only the glass)." },
  { "glass(shader [, order [, part]]) → true | false, why", "Your layer(s) of the glass (GPU shaders). glass(nil) removes them." },
  { "journal", "journal.add(kind, who, text), journal.entries, journal.of(name)." },
  { "extensions", "Every extension: list, by_name, turn_on(name), turn_off(name), reload(name), find_new(), needed_by(name), give_kind(…)." },
  { "settings", "Every setting: settings.list, settings.of(owner), settings.define(name, default, about [, kind]), settings.kind(spec)." },
  { "commands", "Every command: commands.list, commands.names(), commands.keys, commands.keys_for(name), commands.ready(c)." },
  { "touch", "The touch points themselves: touch.points (name → kind, about, args, hooks, calls), touch.owner." },
  { "services", "What extensions asked for: services.of(name) → timers, tasks, watches, glass …" },
  { "sandbox", "power: limited: sandbox.limited (the fenced extensions), sandbox.inside(name, path)." },
  { "explain", "Mistakes explained: explain.closest(word, list), explain.did_you_mean(word, list), explain.check(…)." },
  { "started", "true once Needle has started (the signal start was sent)." },
  { "version", "Needle's version." },
  -- given by the extensions that come with Needle (there while they're on)
  { "bridge", "(the bridge extension) bridge.add(name, about, fn(rec, …) → answers): a call programs can use; bridge.calls, bridge.running." },
  { "menu", "(the menu extension) the extension menu's view." },
  { "dashboard", "(the dashboard extension) dashboard.add{ title =, key =, run = fn [, section =] }: an entry on the start screen." },
  { "panels", "(the panels extension) panels.add{ title =, view = } → a panel on the right, with tabs." },
  { "files", "(the files extension) the folder tree: files.root, files.rebuild()." },
  { "colours", "(the colours extension) how code is coloured." },
  { "languages", "(the languages extension) scripts and fonts for other languages." },
  { "format", "(the format extension) format(doc): tidy a document with its formatter." },
}

reference.ext = {
  { "name", "The extension's name." },
  { "dir", "Its folder." },
  { "file(path) → full path", "A file in its folder." },
  { "get(name) → value", "One of its settings (\"speed\" is NAME.speed)." },
  { "set(name, value) → true | nil, why", "Change one of its settings." },
  { "setting(name, default, about [, kind]) → value", "Make a setting in code (better: a `setting:` line in extension.txt)." },
  { "say(words)", "The bottom line, with its name." },
  { "log(words)", "The journal, under its name." },
  { "record(kind, text)", "The journal, with a kind of your own." },
  { "cleanup(fn)", "fn() when it's turned off or reloaded: undo what Needle can't see." },
}

reference.nc = {
  { "rect(x, y, w, h, colour)", "A filled rectangle (#rrggbb or #rrggbbaa)." },
  { "clip(x, y, w, h) / clip()", "Draw only inside a rectangle / everywhere again." },
  { "size() → w, h", "The window's size in pixels." },
  { "redraw()", "Draw again soon." },
  { "pixels([x, y, w, h]) → w, h, bytes", "What's drawn so far, R G B A per pixel." },
  { "font(path, size) → font | nil, why", "A font: font:text(words, x, y, colour) → x, font:width(w), font:height(), font:ascent(), font:fallback(f), font:shape(w), font:glyphs(w)." },
  { "can_shape() → bool", "Is HarfBuzz there (joined scripts)?" },
  { "picture(path) → picture | nil, why", "A picture (PNG, JPEG, GIF, BMP, PPM …): picture:draw(x, y [, w, h]), picture:size()." },
  { "picture_from_pixels(w, h, bytes) → picture", "A picture from R G B A bytes." },
  { "info(path) → {size, modified, folder} | nil, why", "What a file is." },
  { "list(folder) → entries | nil, why", "What's in a folder: { name, folder }." },
  { "make_folder(path)", "Make a folder." },
  { "real_path(path) → path", "The path with links and .. resolved." },
  { "run(argv [, {folder=, env=}]) → program | nil, why", "Start a program: p:read(), p:read_errors(), p:write(t), p:alive() → alive, code, p:close()." },
  { "watch(path) → id", "Watch a file or folder (needle.watch does this for you, and takes it back)." },
  { "unwatch(id)", "Stop watching." },
  { "watch_news() → list", "What changed since last asked (Needle asks every tick)." },
  { "clipboard([text]) → text", "Read or set the clipboard." },
  { "time() → seconds", "A clock in seconds (with fractions)." },
  { "sleep(seconds)", "Wait (don't: it stops everything)." },
  { "held() → {ctrl, shift, alt, gui}", "Which modifier keys are down." },
  { "pointer() → x, y", "Where the mouse is." },
  { "title(text)", "The window's title." },
  { "fullscreen(on)", "Full screen or not." },
  { "window_size(w, h)", "Ask for a window size." },
  { "set_mode(mode)", "Needle's own drawing mode (internal)." },
  { "show_now()", "Show what's drawn now (tests)." },
  { "frames(on | \"glass\")", "Draw every frame (needle.animate does this for you)." },
  { "gpu() → bool", "Is there a GPU (and so the glass)?" },
  { "glass(name, shader, order) → ok, why", "A layer of the glass (needle.glass does this for you)." },
  { "glass_layers() → list", "The glass's layers." },
  { "glass_value(name, a [, b, c, d])", "A number (or vec2–4) every glass layer can read." },
  { "from_base64(text) → bytes", "Decode base64." },
  { "quit()", "End Needle." },
  { "home", "Your home folder." },
  { "config_dir", "Needle's settings folder (~/.config/needle)." },
  { "data_dir", "Where Needle itself is." },
}

-- what a program says to Needle (the bridge), each line's words
reference.lines = {
  say = "<words> — show words on the bottom line",
  log = "<words> — write in the journal",
  on = "<point> — tell me when it happens → event <point> <args…>",
  command = "<name> <about> — a command; running it sends run <name> <args…>",
  key = "<keys> <command> — a key for a command",
  setting = "<name> <default> <about> [kind] — a setting (better: a setting: line in extension.txt)",
  call = "<id> <what> <args…> — ask Needle (a call, below) → reply <id> ok <answers…> | reply <id> error <why>",
  bye = "— I'm done",
  before = "<point> — ask me before it happens: ask <id> before <point> <args…> → answer <id> go | stop [answers…]",
  replace = "<point> — ask me instead: ask <id> replace <point> <args…> → answer <id> original | done [answers…]",
  action = "<name> <about> — a touch point of its own: doing it sends ask <id> do <name> <args…> → answer <id> done [answers…]",
  signal = "<name> <about> — a signal of its own",
  emit = "<name> <args…> — send a signal",
  answer = "<id> go | stop | original | done [answers…] — the answer to an ask",
  panel = "<name> <left|right|top|bottom> <size> — a panel it draws",
  draw = "<name> <op> <op> … — what's in a panel: clear <c>, rect <x> <y> <w> <h> <c>, text <x> <y> <c> <words>, picture <x> <y> <w> <h> <path>, pixels <x> <y> <w> <h> <base64>",
  ["panel-keys"] = "<name> <keys…> — the keys its panel gets while it has focus",
  ["panel-close"] = "<name> — close a panel",
  overlay = "<name> — a view over the whole window (draw on it like a panel)",
  ["overlay-close"] = "<name> — close it",
  mark = "<doc> <line> <col> <col> <underline|box|back> <colour> — a mark on a document's words, drawn every frame",
  margin = "<doc> <line> <colour> <words> — a sign in a line's margin",
  ["marks-clear"] = "<doc> — take away all its marks on a document",
  ["line-look"] = "<doc> <line> <col> <col> <colour> … — colours for parts of a line, kept until that line changes",
  ["cursor-look"] = "<bar|block|underline|usual> [colour] — how the cursor looks",
}
reference.lines_to_program = {
  { "hello <protocol> <its name>", "Once, at the start. Its environment has NEEDLE_EXTENSION, NEEDLE_DATA (its own folder), NEEDLE_SDK." },
  { "event <point> <args…>", "Something it asked to hear about happened. A document is its path; a table is \"key=value …\"." },
  { "run <command> <args…>", "One of its commands was run." },
  { "reply <id> ok <answers…> | reply <id> error <why>", "The answer to a call." },
  { "ask <id> before|replace|do <point> <args…>", "Needle waits (at most bridge.answer_ms) for its answer." },
  { "setting <name> <value>", "One of its settings changed." },
  { "panel-size <panel> <w> <h> · panel-mouse <panel> <down|up|move> <x> <y> <button> <clicks>", "Its panel's size; the mouse in it." },
  { "panel-wheel <panel> <dx> <dy> · panel-text <panel> <letters> · panel-key <panel> <keys>", "The wheel, letters and keys in its panel." },
  { "bye", "Needle is ending: end too." },
}

-- section(): one markdown table: a "## title" heading, then one row per pair. A "|" inside the text would break the
-- table, so it is written as "\|".
local function section(out, title, rows, prefix)
  out[#out + 1] = "## " .. title .. "\n"
  out[#out + 1] = "| | |\n|---|---|"
  for _, r in ipairs(rows) do
    out[#out + 1] = "| `" .. (prefix or "") .. r[1]:gsub("|", "\\|") .. "` | " .. r[2]:gsub("|", "\\|") .. " |"
  end
  out[#out + 1] = ""
end

-- the whole reference, as markdown (what docs/REFERENCE.md holds)
-- HOW markdown() WORKS: the title -> the needle table, the ext table, nc -> the touch points, read from Needle
-- itself (only Needle's own and built-in extensions' points, not yours), sorted -> if the bridge is on: the lines a
-- program can say (each written "args — what"), what Needle says to programs, and the bridge's calls ->
-- the kinds of setting and the extension.txt fields (fixed text). Everything is joined with line breaks.
-- Note: a reference.lines entry without " — " in it would stop this with an error.
function reference.markdown()
  local out = { "# Needle reference",
    "",
    "Made by Needle from itself (`lua/reference.lua` and what's running): if it's here, it exists; if it exists, " ..
    "it's here (tests/reference.lua checks both). The guide, with examples, is docs/EXTENSIONS.md.",
    "" }
  section(out, "The needle table (Lua)", reference.needle, "needle.")
  section(out, "An extension's own table: `local ext = ...`", reference.ext, "ext.")
  section(out, "The C door: nc", reference.nc, "nc.")
  -- touch points, from Needle itself (the ones Needle and the extensions that come with it define)
  out[#out + 1] = "## Touch points\n"
  out[#out + 1] = "| point | kind | args | what |\n|---|---|---|---|"
  local names = {}
  for name, p in pairs(needle.touch.points) do
    if p.kind ~= "not defined yet" and (p.owner == "needle" or needle.extensions.by_name[p.owner or ""] and needle.extensions.by_name[p.owner].origin ~= "yours") then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  for _, name in ipairs(names) do
    local p = needle.touch.points[name]
    out[#out + 1] = "| `" .. name .. "` | " .. p.kind .. (p.owner ~= "needle" and (" (" .. p.owner .. ")") or "") ..
      " | " .. (p.args or ""):gsub("|", "\\|") .. " | " .. (p.about or ""):gsub("|", "\\|") .. " |"
  end
  out[#out + 1] = ""
  -- the bridge
  if needle.bridge then
    out[#out + 1] = "## A program says (the bridge)\n"
    out[#out + 1] = "| line | what |\n|---|---|"
    local ls = {}
    for k in pairs(reference.lines) do ls[#ls + 1] = k end
    table.sort(ls)
    for _, k in ipairs(ls) do
      local args, what = reference.lines[k]:match("^(.-)%s*— (.*)$")
      out[#out + 1] = "| `" .. k .. (args ~= "" and (" " .. args) or "") .. "` | " .. what:gsub("|", "\\|") .. " |"
    end
    out[#out + 1] = ""
    section(out, "Needle says to a program", reference.lines_to_program)
    out[#out + 1] = "## A program's calls (`call <id> <what> [doc=<path>] <args…>`)\n"
    out[#out + 1] = "| call | what |\n|---|---|"
    local cs = {}
    for k in pairs(needle.bridge.calls) do cs[#cs + 1] = k end
    table.sort(cs)
    for _, k in ipairs(cs) do out[#out + 1] = "| `" .. k .. "` | " .. (needle.bridge.calls[k].about or ""):gsub("|", "\\|") .. " |" end
    out[#out + 1] = ""
  end
  out[#out + 1] = "## Kinds of setting (`setting: name = default | kind | what it does`)\n"
  out[#out + 1] = "`on/off` · `number` · `number A to B` · `whole number` · `whole number A to B` · `one of a, b, c` " ..
    "(add `a colour` to allow #rrggbb too) · `colour` · `key` · `file` · `folder` · `words`. Left out: guessed from the default."
  out[#out + 1] = ""
  out[#out + 1] = "## extension.txt fields\n"
  out[#out + 1] = "`name` · `about` · `kind` (lua, program) · `run` · `needs` · `version` · `author` · `power` " ..
    "(limited, normal, full) · `key` · `needle` · `setting` · `network` (yes, no) · `reads` (own, home, everything) · " ..
    "`wall` (yes: a Lua extension in its own walled process) · `x_anything` (your own)."
  out[#out + 1] = ""
  return table.concat(out, "\n")
end

return reference
