-- the terminal's screen keeper (extensions/terminal/terminal.c), alone: bytes a shell could write go in
-- (`terminal --feed 40 10`), the letters on every row and the cursor come out. The expected screens are what
-- pyte (the Python terminal's screen keeper) made of them, and, where pyte and xterm disagree, what xterm does.
local rec = needle.extensions.by_name.terminal
local prog = rec and rec.dir .. "/terminal"
if not (prog and io.open(prog)) then test.check(false, "the terminal isn't built (make)") return end

local function screen(bytes, cols, rows)
  local path = os.tmpname()
  local f = io.open(path, "wb"); f:write(bytes); f:close()
  local p = io.popen(("%q --feed %d %d < %q"):format(prog, cols, rows, path))
  local out = p:read("a"); p:close(); os.remove(path)
  local lines = {}
  for l in (out .. ""):gmatch("([^\n]*)\n") do lines[#lines + 1] = l end
  local y, x = (lines[rows + 1] or ""):match("cursor (%d+) (%d+)")
  return lines, tonumber(y), tonumber(x)
end

local CASES = {
  { "words",
    "hello world\013\010second line",
    { "hello world", "second line" }, 1, 11 },
  { "a long line wraps",
    "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
    { "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", "xxxxxxxxxxxxxxx" }, 2, 15 },
  { "a full row, then return",
    "yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy\013\010next",
    { "yyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyyy", "next" }, 1, 4 },
  { "scrolling off the top",
    "line 0\013\010line 1\013\010line 2\013\010line 3\013\010line 4\013\010line 5\013\010line 6\013\010line 7\013\010line 8\013\010line 9\013\010line 10\013\010line 11\013\010line 12\013\010line 13\013\010line 14\013\010line 15\013\010line 16\013\010line 17\013\010line 18\013\010line 19\013\010line 20\013\010line 21\013\010line 22\013\010line 23\013\010line 24\013\010line 25\013\010line 26\013\010line 27\013\010line 28\013\010line 29\013\010",
    { "line 21", "line 22", "line 23", "line 24", "line 25", "line 26", "line 27", "line 28", "line 29" }, 9, 0 },
  { "colours",
    "\027[31mred \027[1;32mbold green\027[0m plain \027[38;5;208mo\027[38;2;1;2;3mt\027[m",
    { "red bold green plain ot" }, 0, 23 },
  { "cursor moves",
    "abc\027[5;10HX\027[2AY\027[3CZ\027[1DW\027[HQ",
    { "Qbc", "", "          Y   W", "", "         X" }, 0, 1 },
  { "erase line",
    "0123456789\027[5G\027[K\013\0100123456789\027[5G\027[1K\013\010abcdef\027[2K",
    { "0123", "     56789" }, 2, 6 },
  { "erase screen",
    "a\013\010b\013\010c\027[2J\027[Hd",
    { "d" }, 0, 1 },
  { "erase below and above",
    "row0\013\010row1\013\010row2\013\010row3\013\010row4\013\010row5\013\010row6\013\010row7\013\010\027[4;2H\027[J\027[2;2H\027[1J",
    { "", "  w1", "row2", "r" }, 1, 1 },
  { "insert and delete letters",
    "abcdef\027[3G\027[2@\013\010abcdef\027[3G\027[2P",
    { "ab  cdef", "abef" }, 1, 2 },
  { "insert and delete lines",
    "r0\013\010r1\013\010r2\013\010r3\013\010r4\013\010r5\013\010\027[2;1H\027[2L\027[5;1H\027[1M",
    { "r0", "", "", "r1", "r3", "r4", "r5" }, 4, 0 },
  { "reverse index",
    "\027[Htop\027Mup",
    { "   up", "top" }, 0, 5 },
  { "tabs",
    "a\009b\009c\013\010\009x",
    { "a       b       c", "        x" }, 1, 9 },
  { "backspace",
    "abc\008\008X",
    { "aXc" }, 0, 2 },
  { "save and restore",
    "ab\0277\027[5;5Hzz\0278Q",
    { "abQ", "", "", "", "    zz" }, 0, 3 },
  { "a title is skipped",
    "\027]0;my title\007after\027]2;t2\027\\more",
    { "aftermore" }, 0, 9 },
  { "progress bar",
    "\013[                    ]   0%\013[#                   ]   7%\013[##                  ]  14%\013[####                ]  21%\013[#####               ]  28%\013[#######             ]  35%\013[########            ]  42%\013[#########           ]  49%\013[###########         ]  56%\013[############        ]  63%\013[##############      ]  70%\013[###############     ]  77%\013[################    ]  84%\013[##################  ]  91%\013[################### ]  98%",
    { "[################### ]  98%" }, 0, 27 },
  { "erase letters",
    "abcdefgh\027[3G\027[3X",
    { "ab   fgh" }, 0, 2 },
  { "vertical position",
    "a\027[4dB\027[7GC",
    { "a", "", "", " B    C" }, 3, 7 },
  { "scroll region",
    "\027[3;6r\027[6;1Hs0\010\013s1\010\013s2\010\013s3\010\013s4\010\013s5\010\013",
    { "", "", "s3", "s4", "s5" }, 5, 0 },
  { "wide letters",
    "\230\151\165\230\156\172\232\170\158 ok",
    { "\230\151\165\230\156\172\232\170\158 ok" }, 0, 9 },
  { "a wide letter that doesn't fit goes to the next row",
    "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee\229\173\151",
    { "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee", "\229\173\151" }, 1, 2 },
  { "line drawing (ESC ( 0)",
    "\027(0lqqk\013\010mqqj\027(B ok",
    { "\226\148\140\226\148\128\226\148\128\226\148\144", "\226\148\148\226\148\128\226\148\128\226\148\152 ok" }, 1, 7 },
  { "repeat the letter before (CSI b)",
    "a\027[4b",
    { "aaaaa" }, 0, 5 },
  { "setting the scroll region puts the cursor home",
    "abc\027[2;5r",
    { "abc" }, 0, 0 },
  { "the other screen: a full-screen program leaves yours as it was",
    "before\027[?1049h\027[2J\027[Hin the program\027[?1049l!",
    { "before!" }, 0, 7 },
}

for _, c in ipairs(CASES) do
  local name, bytes, want, wy, wx = c[1], c[2], c[3], c[4], c[5]
  local got, y, x = screen(bytes, 40, 10)
  local same = y == wy and x == wx
  for r = 1, 10 do if (got[r] or "") ~= (want[r] or "") then same = false end end
  if not same then
    for r = 1, 10 do
      if (got[r] or "") ~= (want[r] or "") then print(("   row %d: got %q, wanted %q"):format(r - 1, got[r] or "", want[r] or "")) end
    end
    print(("   cursor: got %s %s, wanted %d %d"):format(y, x, wy, wx))
  end
  test.check(same, name)
end

-- speed: a long build log (20000 coloured lines) through the screen keeper
local lines = {}
for i = 1, 20000 do
  lines[i] = ("\27[3%dmline %d of a long build log, with some words \27[0mand more words to fill it out\r\n"):format(i % 8, i)
end
local got = screen(table.concat(lines), 120, 40)
test.check(got[39] and got[39]:find("line 20000", 1, true), "a long build log: the last line is on the screen")
