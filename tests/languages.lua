-- languages: fonts for other scripts, joined letters, the cursor on such lines
local Lg = needle.languages
test.check(Lg and needle.extensions.by_name.languages.status == "on", "languages comes with Needle and is on")
if not Lg.script then test.check(true, "no Hindi font on this system: skipped") return end
local d = needle.main.doc
d:insert("नमस्ते world")
test.draw()
test.check(needle.extensions.by_name.languages.runtime_errors == 0, "a Hindi line draws")
if Lg.shaping then
  local joined = Lg.script:shape("नमस्ते")
  test.check(#joined < utf8.len("नमस्ते"), "letters join (" .. #joined .. " shapes for " .. utf8.len("नमस्ते") .. " letters)")
  -- the cursor after the Hindi word sits where the shaped word ends
  local v = needle.main
  local end_of_word = #"नमस्ते" + 1
  local x = v:x_of(1, end_of_word)
  local _, w = Lg.script:shape("नमस्ते")
  test.check(x == w, "the cursor is measured on the joined shapes (" .. x .. " = " .. w .. ")")
  -- a click just after the word lands after it
  local l, c = v:spot(v.text_x + w + 1, v.y + 8)
  test.check(c == end_of_word, "a click lands on the right letter (" .. c .. ")")
end
needle_event("composing", "क", 0, 1); test.draw()
test.check(Lg.composing == "क", "what an input method is composing is shown")
needle_event("composing", "", 0, 0)
needle.extensions.turn_off("languages")
test.check(needle.DocView.measure == needle.DocView.plain_measure, "turned off: measuring is back to plain")
