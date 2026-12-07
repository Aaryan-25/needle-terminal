-- position: "line 12, col 4" on the right of the bottom line. (power: limited: it only reads the page.)
needle.after("status", function(s, doc)
  if not (s and doc) then return end
  local col = (utf8.len(doc.lines[doc.l], 1, doc.c - 1) or doc.c - 1) + 1
  table.insert(s.right, 1, "line " .. doc.l .. ", col " .. col)
end)
