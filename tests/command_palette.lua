-- command-palette: fuzzy, recent first, partial names run the best match
local ran = 0
needle.command("zz-hello-world", "Says a greeting.", function() ran = ran + 1 end)
test.key("ctrl+shift+p"); needle.line.asking.text = "zzhw"; test.key("return")
test.check(ran == 1, "letters in order find it (zzhw → zz-hello-world)")
test.key("ctrl+shift+p"); needle.line.asking.text = "greeting"; test.key("return")
test.check(ran == 2, "words from what it does find it")
test.key("ctrl+shift+p")
local first = needle.line.asking.suggest("")[1]
test.key("escape")
test.check(first == "zz-hello-world", "the one you ran last comes first")
