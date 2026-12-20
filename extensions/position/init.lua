-- position: on the right of the bottom line, where the cursor is and how long the page is:
--   "line 12 of 340, col 4"   and, with words selected, "3 lines, 12 words, 58 letters selected".
-- (power: limited: it only reads the page.)
-- HOW IT WORKS: after Needle builds the bottom line's words ("status"), this adds one more at the front of the right
-- side. col = how many LETTERS (not bytes) are before the cursor, plus 1. With a selection: count its lines, words
-- (runs of non-spaces) and letters instead.
needle.after("status", function(s, doc)
  if not (s and doc) then return end
  local col = (utf8.len(doc.lines[doc.l], 1, doc.c - 1) or doc.c - 1) + 1
  local l1, _, l2 = doc:selection()
  if l1 then
    local text = doc:selected_text()
    local words = 0
    for _ in text:gmatch("%S+") do words = words + 1 end
    local lines = l2 - l1 + 1
    table.insert(s.right, 1, (lines > 1 and (lines .. " lines, ") or "") .. words .. (words == 1 and " word, " or " words, ") ..
      (utf8.len(text) or #text) .. " letters selected")
  else
    table.insert(s.right, 1, "line " .. doc.l .. " of " .. #doc.lines .. ", col " .. col)
  end
end)
