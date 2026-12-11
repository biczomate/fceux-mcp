-- Tests for listener.lua's command handling, outside FCEUX.
-- Run from the repository root:  lua5.1 luabridge/test/listener_test.lua
--
-- The FCEUX APIs (emu, memory, gui, savestate) and the python helper are stubbed.
-- Commands are fed the way the helper does it, as "#CMD <line>" markers appended to the
-- status file, and the replies are captured from the helper's stdin pipe.

local LISTENER = "luabridge/listener.lua"
local DONE = {}

local replies, frame, script, exitHandler
-- the fake machine: RAM, CPU registers and the emulated frame (rewound by savestate.load,
-- unlike the driver's `frame`), plus the emulated frame of every savestate.save
local ram, regs, emuFrame, saves
local tmpnames = {}

-- FCEUX stubs ---------------------------------------------------------------
emu = {
    framecount = function() return frame end,
    registerexit = function(fn) exitHandler = fn end,
    frameadvance = function()
        frame = frame + 1
        emuFrame = emuFrame + 1
        -- the game runs: it changes x and rewrites $20 every frame
        regs.x = (regs.x + 1) % 256
        ram[0x20] = 0xAA
        local commands = script[frame]
        if not commands then
            error(DONE)
        end
        -- start() takes two temp names: the helper script, then the status file
        local f = assert(io.open(tmpnames[2], "a"))
        for _, command in ipairs(commands) do
            f:write("#CMD " .. command .. "\n")
        end
        f:close()
    end,
}
gui = { text = function() end, savescreenshotas = function() end }
local function copy(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end
savestate = {
    object = function() return {} end,
    save = function(obj)
        obj.ram, obj.regs, obj.emuFrame = copy(ram), copy(regs), emuFrame
        saves[#saves + 1] = emuFrame
    end,
    load = function(obj)
        if obj.ram then
            ram, regs, emuFrame = copy(obj.ram), copy(obj.regs), obj.emuFrame
        end
    end,
}
memory = {
    readbyte = function(a)
        if a == 99999 then error("bad address") end
        if ram[a] then return ram[a] end
        return a % 256
    end,
    writebyte = function(a, v)
        if a == 99999 then error("bad address") end
        ram[a] = v
    end,
    setregister = function(name, v) regs[name] = v end,
    readbytesigned = function(a) return -5 end,
    readword = function(lo, hi) return lo * 1000 + (hi or 0) end,
    readwordsigned = function(lo, hi) return -(lo * 1000 + (hi or 0)) end,
    readbyterange = function(a, len)
        if a == 7777 then return end  -- FCEUX returns nothing for a range it rejects
        local chars = {}
        for i = 0, len - 1 do
            chars[#chars + 1] = string.char((a + i) % 256)
        end
        return table.concat(chars)
    end,
    getregister = function(name) return regs[name] end,
}

local realTmpname = os.tmpname
os.tmpname = function()
    local name = realTmpname()
    tmpnames[#tmpnames + 1] = name
    return name
end

io.popen = function()
    return {
        write = function(_, text)
            for line in string.gmatch(text, "([^\n]*)\n") do
                replies[#replies + 1] = line
            end
        end,
        flush = function() end,
        close = function() end,
    }
end

-- Runs the listener; script[n] lists the commands that arrive after frame n.
-- Returns the replies sent, in order.
local function run(frames)
    replies, frame, script, tmpnames = {}, 0, frames, {}
    ram, regs, emuFrame, saves = {}, { a = 7, x = 0, pc = 32768 }, 0, {}
    local chunk = assert(loadfile(LISTENER))
    local realPrint = print
    print = function() end  -- the listener's DEBUG log
    local ok, err = pcall(chunk)
    print = realPrint
    if exitHandler then exitHandler() end
    if ok or err ~= DONE then
        error("listener stopped unexpectedly: " .. tostring(err), 0)
    end
    return replies
end

-- Sends each command on its own frame and returns their replies.
local function ask(...)
    local frames = {}
    for i, command in ipairs({ ... }) do
        frames[i] = { command }
    end
    return run(frames)
end

-- Tests -----------------------------------------------------------------------
local tests = {}
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end

local function assertReplies(expected, actual)
    local e, a = table.concat(expected, " | "), table.concat(actual, " | ")
    if e ~= a then
        error(string.format("\n  expected: %s\n  actual:   %s", e, a), 0)
    end
end

test("readbyte accepts decimal and 0x hex in any case", function()
    assertReplies({ "16", "16", "16" }, ask("readbyte 16", "readbyte 0x10", "READBYTE 0X10"))
end)

test("readbytesigned replies with a negative value", function()
    assertReplies({ "-5" }, ask("readbytesigned 0"))
end)

test("readword passes the optional high address", function()
    assertReplies({ "3000", "3004" }, ask("readword 3", "readword 3 4"))
end)

test("readwordsigned passes the optional high address", function()
    assertReplies({ "-3000", "-3004" }, ask("readwordsigned 3", "readwordsigned 3 4"))
end)

test("readbyterange replies with a JSON array", function()
    assertReplies({ "[1,2,3]", "[]" }, ask("readbyterange 1 3", "readbyterange 0 0"))
end)

test("readbyterange rejects a negative length", function()
    assertReplies({ "error: length must not be negative" }, ask("readbyterange 0 -1"))
end)

test("readbyterange rejects a length beyond the 64 KiB address space", function()
    assertReplies({ "[1]", "error: length must be at most 65536" },
        ask("readbyterange 1 1", "readbyterange 0 65537"))
end)

test("readbyterange reports a missing result instead of stopping the listener", function()
    assertReplies({ "error: readbyterange returned no data", "1" }, ask("readbyterange 7777 2", "readbyte 1"))
end)

test("getregister is case-insensitive and reports unknown names", function()
    assertReplies({ "32768", "32768", "error: unknown register 'foo'" },
        ask("getregister pc", "getregister PC", "getregister foo"))
end)

test("invalid numbers are reported", function()
    assertReplies({ "error: invalid number 'abc'", "error: invalid number '1.5'", "error: invalid number 'inf'" },
        ask("readbyte abc", "readbyte 1.5", "readbyte inf"))
end)

test("wrong argument counts report usage", function()
    assertReplies({
        "error: usage: readbyte <address>",
        "error: usage: readbytesigned <address>",
        "error: usage: readword <low> [high]",
        "error: usage: readwordsigned <low> [high]",
        "error: usage: readbyterange <address> <length>",
        "error: usage: getregister <name>",
    }, ask("readbyte", "readbytesigned 1 2", "readword 1 2 3", "readwordsigned",
        "readbyterange 1", "getregister"))
end)

test("a failing memory call replies with its error instead of stopping the listener", function()
    local r = ask("readbyte 99999", "readbyte 1")
    assert(#r == 2, "expected 2 replies, got " .. #r)
    assert(string.find(r[1], "^error: .*bad address"), "unexpected reply: " .. r[1])
    assert(r[2] == "1", "unexpected reply: " .. r[2])
end)

test("reads are answered immediately during advanceEmulation; other commands stay busy", function()
    assertReplies({ "16", "error: busy", '{"frame":2,"running":false}', "ok" },
        run({ { "advanceEmulation 3" }, { "readbyte 16", "stop", "status" }, {}, {}, {} }))
end)

test("writebyte replies ok and the value can be read back", function()
    assertReplies({ "ok", "ok", "5" }, run({ { "continue" }, { "writebyte 16 5" }, { "readbyte 16" } }))
end)

test("a write while halted survives the freeze reload", function()
    assertReplies({ "ok", "5" }, run({ { "writebyte 0x10 5" }, {}, {}, { "readbyte 16" } }))
end)

test("setregister while halted survives the freeze reload", function()
    assertReplies({ "ok", "4660" }, run({ { "setregister PC 0x1234" }, {}, {}, { "getregister pc" } }))
end)

test("while halted, writes read back although the game changes the state every frame", function()
    assertReplies({ "ok", "ok", "5", "9" },
        run({ { "writebyte 0x20 5", "setregister x 9" }, {}, {}, { "readbyte 32", "getregister x" } }))
end)

test("a write while halted keeps the halted frame", function()
    assertReplies({ "ok" }, run({ { "writebyte 16 5" }, {}, {} }))
    assert(#saves == 2, "expected the halt save and one write save, got " .. #saves)
    for i, f in ipairs(saves) do
        assert(f == saves[1], string.format("save %d at frame %d, halted frame is %d", i, f, saves[1]))
    end
end)

test("write values are range-checked", function()
    assertReplies({ "ok", "error: value must be 0..255", "error: value must be 0..255",
        "ok", "error: value must be 0..255", "ok", "error: value must be 0..65535",
        "error: invalid number 'abc'" },
        ask("writebyte 0 255", "writebyte 0 256", "writebyte 0 -1",
            "setregister a 255", "setregister a 300", "setregister pc 65535", "setregister pc 65536",
            "writebyte 0 abc"))
end)

test("setregister reports unknown registers", function()
    assertReplies({ "error: unknown register 'foo'" }, ask("setregister foo 1"))
end)

test("write usage errors", function()
    assertReplies({ "error: usage: writebyte <address> <value>", "error: usage: setregister <name> <value>" },
        ask("writebyte 1", "setregister a"))
end)

test("a failing write replies with its error instead of stopping the listener", function()
    local r = ask("writebyte 99999 1", "readbyte 1")
    assert(#r == 2, "expected 2 replies, got " .. #r)
    assert(string.find(r[1], "^error: .*bad address"), "unexpected reply: " .. r[1])
    assert(r[2] == "1", "unexpected reply: " .. r[2])
end)

test("writes are answered immediately during advanceEmulation", function()
    assertReplies({ "ok", "error: busy", "ok", "9" },
        run({ { "advanceEmulation 3" }, { "writebyte 16 9", "stop" }, {}, {}, { "readbyte 16" }, {} }))
end)

-- emu.framecount() is the driver's counter, which savestate.load does not rewind, so
-- these check register x: the stub game increments it every frame and the halted frame has x = 1
test("advanceEmulation 1 advances exactly one frame and stays there", function()
    assertReplies({ "1", "ok", "2", "2" },
        run({ { "getregister x" }, { "advanceEmulation 1" }, {}, { "getregister x" }, {}, { "getregister x" }, {} }))
end)

test("advanceEmulation without a count advances exactly one frame", function()
    assertReplies({ "1", "ok", "2", "2" },
        run({ { "getregister x" }, { "advanceEmulation" }, {}, { "getregister x" }, {}, { "getregister x" }, {} }))
end)

test("advanceEmulation 2 advances exactly two frames", function()
    assertReplies({ "1", "ok", "3", "3" },
        run({ { "getregister x" }, { "advanceEmulation 2" }, {}, { "getregister x" }, {}, { "getregister x" }, {} }))
end)

-- Runner ----------------------------------------------------------------------
local failed = 0
for _, t in ipairs(tests) do
    local ok, err = pcall(t.fn)
    if ok then
        print("PASS " .. t.name)
    else
        failed = failed + 1
        print("FAIL " .. t.name .. ": " .. tostring(err))
    end
end
print(string.format("%d tests, %d failed", #tests, failed))
os.exit(failed == 0 and 0 or 1)
