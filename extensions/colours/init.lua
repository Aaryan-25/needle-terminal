-- colours: colours code by what each part is. It replaces "page.draw_line": the line is cut into pieces
-- (keyword, quoted words, comment, number, plain) and each is drawn in its colour.
--   Languages come from the file's ending: see LANGS below (add one: a table with keywords and its comments).
--   Comments over many lines (/* */, --[[ ]], """ """) are followed from the top, remembered per line, and
--   worked out again only from the line that changed (doc.changed says which).
--   Setting colours.theme: "mono" (Needle's black and white: brightness tells them apart) or "colour".
--   Other extensions: needle.colours.languages (add or change a language), touch point "colours.kind"
--   (kind, piece) → colour, to change one colour.

local ext = ...

-- words(): turns "a b c" into a set {a=true, b=true, c=true} for fast "is this a keyword?" checks.
-- LANGS: per language: file endings, keywords, line comment, block comment open/close, quote letters;
-- hash = lines starting with # (C's #include) get their own colour; markdown is handled separately.
local function words(s) local t = {} for w in s:gmatch("%S+") do t[w] = true end return t end
local LANGS = {
  lua = { ends = { "lua" }, keywords = words "and break do else elseif end false for function goto if in local nil not or repeat return then true until while",
          line = "--", open = "--[[", close = "]]", quotes = { '"', "'" } },
  c = { ends = { "c", "h", "cpp", "hpp", "cc", "cxx", "glsl", "frag", "vert" },
        keywords = words "auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof static struct switch typedef union unsigned void volatile while bool true false NULL class public private protected namespace template typename new delete this virtual override uniform in out vec2 vec3 vec4 sampler2D",
        line = "//", open = "/*", close = "*/", quotes = { '"', "'" }, hash = true },
  python = { ends = { "py" }, keywords = words "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return True try while with yield",
             line = "#", open = '"""', close = '"""', quotes = { '"', "'" } },
  js = { ends = { "js", "ts", "jsx", "tsx", "mjs" }, keywords = words "async await break case catch class const continue debugger default delete do else export extends false finally for function if import in instanceof let new null return super switch this throw true try typeof undefined var void while with yield of",
         line = "//", open = "/*", close = "*/", quotes = { '"', "'", "`" } },
  shell = { ends = { "sh", "bash", "zsh" }, keywords = words "if then else elif fi for while until do done case esac in function return local export break continue exit echo printf read",
            line = "#", quotes = { '"', "'" } },
  json = { ends = { "json" }, keywords = words "true false null", quotes = { '"' } },
  markdown = { ends = { "md", "markdown" }, markdown = true },
}
local by_end = {}
for name, l in pairs(LANGS) do l.name = name; for _, e in ipairs(l.ends) do by_end[e] = l end end
needle.colours = { languages = LANGS, by_end = by_end }

-- Two colour sets. The "colours.kind" action answers the colour for a kind of piece; another extension can hook it.
local THEMES = {
  mono = { keyword = "#ffffff", string = "#a0a0a0", comment = "#5c5c5c", number = "#d0d0d0", plain = "#c4c4c4", heading = "#ffffff", hash = "#8a8a8a" },
  colour = { keyword = "#c792ea", string = "#c3e88d", comment = "#697098", number = "#f78c6c", plain = "#eeffff", heading = "#82aaff", hash = "#ffcb6b" },
}
needle.action("colours.kind", "The colour for one kind of piece (keyword, string, comment, number, plain, heading, hash).",
  function(kind) local t = THEMES[ext.get("theme")] or THEMES.mono; return t[kind] or t.plain end,
  { args = "kind, piece", answer = "a colour" })

local function lang_of(doc)
  local e = doc.path and doc.path:match("%.([%w]+)$")
  return e and by_end[e:lower()]
end

-- ------------------------------------------------------------------ cutting a line into pieces
-- state: nil, or "comment" / "string" when the line starts inside a comment or string that began above
-- HOW cut() WORKS: walks the line left to right, cutting it into (kind, text) pieces. `state` says whether the line
-- STARTS inside a comment left open on an earlier line. At each position, in this order: inside a comment ->
-- look for its end; a block comment opens -> comment; a line comment -> the rest is comment; a quote -> string
-- up to the matching quote (a backslash skips the next letter); a name -> keyword if it's in the list; a digit
-- not stuck to a name -> number. Everything else collects into "plain" pieces. Returns the pieces and the state
-- for the next line (still inside a comment or not).
local function cut(lang, s, state)
  local out, i, n = {}, 1, #s
  local function push(kind, a, b) if b >= a then out[#out + 1] = { kind, s:sub(a, b) } end end
  if lang.markdown then
    if s:match("^#+ ") then push("heading", 1, n) elseif s:match("^```") then push("comment", 1, n) else push("plain", 1, n) end
    return out, nil
  end
  if lang.hash and s:match("^%s*#") then push("hash", 1, n) return out, nil end
  local plain_from = 1
  local function flush(upto) push("plain", plain_from, upto) end
  while i <= n do
    if state == "comment" then
      local _, e = s:find(lang.close, i, true)
      push("comment", i, e or n)
      i = (e or n) + 1; plain_from = i
      if e then state = nil end                         -- (it ended here; else the next line starts inside it too)
    elseif lang.open and s:sub(i, i + #lang.open - 1) == lang.open then
      flush(i - 1); state = "comment"
      local _, e = s:find(lang.close, i + #lang.open, true)
      push("comment", i, e or n)
      i = (e or n) + 1; plain_from = i
      if e then state = nil end
    elseif lang.line and s:sub(i, i + #lang.line - 1) == lang.line then
      flush(i - 1); push("comment", i, n); i = n + 1; plain_from = i
    else
      local ch = s:sub(i, i)
      local quote
      for _, q in ipairs(lang.quotes or {}) do if q == ch then quote = q end end
      if quote then
        flush(i - 1)
        local j = i + 1
        while j <= n do
          local c = s:sub(j, j)
          if c == "\\" then j = j + 2 elseif c == quote then break else j = j + 1 end
        end
        push("string", i, math.min(j, n)); i = j + 1; plain_from = i
      elseif ch:match("[%a_]") then
        local a, b = s:find("^[%w_]+", i)
        if lang.keywords and lang.keywords[s:sub(a, b)] then flush(a - 1); push("keyword", a, b); plain_from = b + 1 end
        i = b + 1
      elseif ch:match("%d") and not s:sub(i - 1, i - 1):match("[%w_]") then
        local a, b = s:find("^0[xX]%x+", i)
        if not a then a, b = s:find("^%d+%.?%d*[eE]?[-+]?%d*", i) end
        flush(a - 1); push("number", a, b); plain_from = b + 1; i = b + 1
      else
        i = i + 1
      end
    end
  end
  flush(n)
  return out, state
end
needle.colours.cut = cut

-- the state each line starts in, remembered per document; worked out again from the first changed line only
-- HOW state_at() WORKS: per document, remember the state at the start of each line, valid up to line `valid`.
-- To know line l's state, continue cutting from the last valid line down to l. When a line changes, `valid` is
-- moved back to it, so only lines from there on are worked out again (and only as far as needed).
local memo = setmetatable({}, { __mode = "k" })
local function state_at(doc, lang, l)
  local m = memo[doc]
  if not m or m.lang ~= lang then m = { lang = lang, states = { [1] = false }, valid = 1 }; memo[doc] = m end
  if l > m.valid then
    local state = m.states[m.valid] or nil
    for k = m.valid, l - 1 do
      local _, next_state = cut(lang, needle.DocView.expand(doc.lines[k]), state or nil)
      state = next_state
      m.states[k + 1] = state or false
    end
    m.valid = l
  end
  return m.states[l] or nil
end
needle.on("doc.changed", function(doc, ch)
  local m = memo[doc]
  if m then m.valid = math.max(1, math.min(m.valid, (ch and ch.l or 1))) end
end)

-- ------------------------------------------------------------------ drawing
-- Drawing: no known language -> the usual way. Otherwise cut the line (knowing its starting state) and draw each
-- piece in its kind's colour, one after another.
needle.replace("page.draw_line", function(original, view, doc, l, x, y)
  local lang = lang_of(doc)
  if not lang then return original(view, doc, l, x, y) end
  local s = needle.DocView.expand(doc.lines[l])
  local pieces = cut(lang, s, state_at(doc, lang, l))
  local font = needle.look.font
  for _, p in ipairs(pieces) do
    x = font:text(p[2], x, y, needle.call("colours.kind", p[1], p[2]) or needle.look.text)
  end
end)
