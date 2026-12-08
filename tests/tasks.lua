-- needle.task: background work in small pieces; typing never waits
local sum, finished = 0, nil
local t = needle.task(function(task)
  for i = 1, 2000000 do sum = sum + i; if i % 1000 == 0 then task.pause() end end
  return sum
end, { done = function(r) finished = r end })
needle_event("tick")
test.check(t.running and finished == nil, "a long task doesn't run all at once")
-- typing still works while it runs
needle.show(needle.Doc.new()); test.type("hi")
test.check(needle.main.doc.lines[1] == "hi", "typing works while it runs")
test.wait(20, function() return finished ~= nil end)
test.check(finished == 2000001000000, "it finishes, and done gets what it returned")
-- a program, waited for without blocking
local out
needle.task(function(task) local o, _, code = task.run({ "sh", "-c", "sleep 0.2; echo done" }); out = o .. code end)
test.wait(5, function() return out ~= nil end)
test.check(out == "done\n0", "task.run waits for a program without blocking (" .. tostring(out) .. ")")
-- sleep, stop, failing
local woke = false
local s = needle.task(function(task) task.sleep(10); woke = true end)
s:stop(); test.wait(0.2)
test.check(not woke and not s.running, "stop ends a sleeping task")
local why
needle.task(function() error("on purpose") end, { failed = function(w) why = w end })
test.wait(1, function() return why ~= nil end)
test.check(why and why:find("on purpose"), "a failing task says why")
local stuck
needle.task(function() while true do end end, { failed = function(w) stuck = w end })
test.wait(5, function() return stuck ~= nil end)
test.check(stuck and stuck:find("without task.pause"), "a piece that never pauses is stopped after 2 s")
