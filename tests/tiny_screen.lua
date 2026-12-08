-- tiny-screen: compact on a narrow window, and the mirror sends pictures to a program
local E = needle.extensions
test.check(E.by_name["tiny-screen"].status == "on", "tiny-screen comes with Needle and is on")
local function tree_shown() for _, a in ipairs(needle.views.areas) do if a.view == needle.files.view then return true end end return false end
test.draw()
test.check(tree_shown(), "a wide window: the tree shows")
needle_event("resized", 400, 300); test.draw()
test.check(not tree_shown(), "narrow: the tree hides")
needle_event("resized", 1000, 680); test.draw()
test.check(tree_shown(), "wide again: it's back")
-- the mirror: a program that keeps the first picture it gets
local got = nc.config_dir .. "/frame.pgm"
needle.set("tiny-screen.mirror", "head -c 8207 > '" .. got .. "'")   -- (8207 = the header + 128 × 64)
needle.main.doc:insert("hello tiny screen")
test.draw()
test.wait(3, function() local i = nc.info(got) return i and i.size >= 8207 end)
local f = io.open(got, "rb"); local pic = f and f:read("a") or ""; if f then f:close() end
test.check(pic:sub(1, 13) == "P5\n128 64\n255", "the mirror gets PGM pictures of the right size")
local lit = 0
for i = 15, #pic do if pic:byte(i) > 90 then lit = lit + 1 end end
test.check(lit > 20, "…with Needle's letters lit in them (" .. lit .. " bright pixels)")
needle.set("tiny-screen.mirror", "")
