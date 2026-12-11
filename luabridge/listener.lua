-- FCEUX TCP listener
-- Halts the emulation on load, opens a TCP socket that waits for incoming connections
-- and shows the connection status and the listening port on the screen.
-- A connected client controls the emulation with newline-terminated text commands:
--   continue   run the emulation
--   stop       halt the emulation again
--   advanceEmulation [n]
--              run n frames (default 1) while halted, halt again and then reply "ok"
--   screenshot <path>
--              save the current frame as a PNG to <path> (case and spaces are kept) and then reply "ok"
--   status     reply with JSON: {"frame":1234,"running":true}
--   readbyte <address>, readbytesigned <address>
--              reply with memory.readbyte / memory.readbytesigned of <address>
--   readword <low> [high], readwordsigned <low> [high]
--              reply with memory.readword / memory.readwordsigned
--   readbyterange <address> <length>
--              reply with memory.readbyterange as a JSON array of bytes: [0,255,16]; <length> is 0..65536
--   getregister <name>
--              reply with memory.getregister: a, x, y, s, p or pc
--   writebyte <address> <value>
--              memory.writebyte <value> (0..255) to <address> and then reply "ok"
--   setregister <name> <value>
--              memory.setregister: a, x, y, s, p take 0..255, pc takes 0..65535; then reply "ok"
--              While halted, writes go into the frozen state, so they persist and the
--              halted frame does not move.
-- Numbers are decimal or 0x-prefixed hex.
-- Every command is answered with one line: "ok", the requested value or "error: <reason>".
-- While an advanceEmulation or screenshot is in progress, other commands get "error: busy",
-- except status, read and write commands, which are answered immediately.
--
-- FCEUX embeds its own Lua without exporting the C API, so native modules like LuaSocket
-- can't be loaded. Instead the socket is owned by a python3 helper started with io.popen:
-- it reports its state by appending marker lines to a temp file that we poll every frame.

-- Config ---------------------------------------------------------------------
local HOST = "127.0.0.1"
local PORT = 5000
local DEBUG = true          -- print every connection event, command and reply to the Lua console

-- State ----------------------------------------------------------------------
local helper = nil           -- write handle to the helper's stdin (closing it stops the helper)
local helperPath = nil
local statusPath = nil
local statusFile = nil
local statusOffset = 0
local recvBuffer = ""
local status = "starting"    -- starting | listening | connected | failed
local clientAddr = ""
local freezeState = savestate.object()
local frozen = false
local running = false        -- false = emulation halted (the initial state)
local lastCommand = ""       -- last received command and our answer, shown on screen
local commandCount = 0
local advanceRemaining = 0   -- frames left of a running advanceEmulation command
local screenshotPending = false -- a screenshot was requested; FCEUX writes it when the frame is drawn

local function log(fmt, ...)
    if DEBUG then
        print(string.format("[listener f%d] " .. fmt, emu.framecount(), ...))
    end
end

-- Accepts one client at a time; when it leaves, goes back to waiting for the next one.
-- Lines received from the client are reported as "#CMD <line>"; lines read from stdin
-- are sent on to the client. Exits when stdin reaches EOF, i.e. when the emulator
-- closes the pipe or dies.
local HELPER_SCRIPT = [[
import os, socket, sys, threading

host, port, status_path = sys.argv[1], int(sys.argv[2]), sys.argv[3]
out = open(status_path, "a", buffering=1)

conn = None

def watch_stdin():
    for line in sys.stdin:
        c = conn
        if c:
            try:
                c.sendall(line.encode())
            except OSError:
                pass
    os._exit(0)

threading.Thread(target=watch_stdin, daemon=True).start()

server = socket.socket()
server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    server.bind((host, port))
    server.listen(1)
except OSError as e:
    out.write("#FAILED %s\n" % e)
    sys.exit(1)
out.write("#LISTENING\n")

while True:
    conn, addr = server.accept()
    out.write("#CONNECTED %s:%d\n" % addr[:2])
    pending = b""
    while True:
        data = conn.recv(4096)
        if not data:
            break
        pending += data
        while b"\n" in pending:
            line, pending = pending.split(b"\n", 1)
            out.write("#CMD %s\n" % line.decode(errors="replace").strip())
    conn.close()
    conn = None
    out.write("#LISTENING\n")
]]

local function shutdown()
    if helper then
        helper:close()
        helper = nil
    end
    if statusFile then
        statusFile:close()
        statusFile = nil
    end
    if statusPath then
        os.remove(statusPath)
        statusPath = nil
    end
    if helperPath then
        os.remove(helperPath)
        helperPath = nil
    end
end

local function start()
    assert(string.match(HOST, "^[%w%.%-]+$"), "invalid HOST")
    helperPath = os.tmpname()
    statusPath = os.tmpname()
    local f = assert(io.open(helperPath, "w"))
    f:write(HELPER_SCRIPT)
    f:close()
    local cmd = string.format("python3 '%s' '%s' %d '%s' 2>/dev/null", helperPath, HOST, PORT, statusPath)
    helper = io.popen(cmd, "w")
    statusFile = io.open(statusPath, "r")
    if not helper or not statusFile then
        shutdown()
        status = "failed"
    end
end

local function reply(text)
    log("reply: %s", text)
    if helper then
        helper:write(text .. "\n")
        helper:flush()
    end
end

local READ_USAGE = {
    readbyte = "readbyte <address>",
    readbytesigned = "readbytesigned <address>",
    readword = "readword <low> [high]",
    readwordsigned = "readwordsigned <low> [high]",
    readbyterange = "readbyterange <address> <length>",
    getregister = "getregister <name>",
}

local MAX_RANGE = 0x10000     -- the whole CPU address space

-- Parses a whole decimal or 0x-prefixed hex number; nil for anything else.
local function parseInteger(text)
    local n = tonumber(text)
    if n and n == math.floor(n) and math.abs(n) ~= math.huge then
        return n
    end
    return nil
end

-- Runs a read command and returns its reply. Never raises: a failing memory call
-- becomes an "error: ..." reply, so a bad argument can't stop the listener.
local function runRead(verb, args)
    local minArgs, maxArgs = 1, 1
    if verb == "readword" or verb == "readwordsigned" then
        maxArgs = 2
    elseif verb == "readbyterange" then
        minArgs, maxArgs = 2, 2
    end
    if #args < minArgs or #args > maxArgs then
        return "error: usage: " .. READ_USAGE[verb]
    end
    if verb == "getregister" then
        local ok, value = pcall(memory.getregister, args[1])
        if not ok or value == nil then
            return "error: unknown register '" .. args[1] .. "'"
        end
        return string.format("%d", value)
    end
    local numbers = {}
    for i, arg in ipairs(args) do
        numbers[i] = parseInteger(arg)
        if not numbers[i] then
            return "error: invalid number '" .. arg .. "'"
        end
    end
    if verb == "readbyterange" then
        local length = numbers[2]
        if length < 0 then
            return "error: length must not be negative"
        elseif length > MAX_RANGE then
            -- FCEUX allocates the range on the C stack; a huge length would crash the emulator
            return "error: length must be at most " .. MAX_RANGE
        elseif length == 0 then
            return "[]"
        end
        local ok, bytes = pcall(memory.readbyterange, numbers[1], length)
        if not ok then
            return "error: " .. tostring(bytes)
        elseif type(bytes) ~= "string" then
            return "error: readbyterange returned no data"
        end
        local values = {}
        for i = 1, #bytes do
            values[i] = string.byte(bytes, i)
        end
        return "[" .. table.concat(values, ",") .. "]"
    end
    local ok, value = pcall(memory[verb], unpack(numbers))
    if not ok then
        return "error: " .. tostring(value)
    end
    return string.format("%d", value)
end

local WRITE_USAGE = {
    writebyte = "writebyte <address> <value>",
    setregister = "setregister <name> <value>",
}

local REGISTER_MAX = { a = 255, x = 255, y = 255, s = 255, p = 255, pc = 65535 }

-- Applies a memory write. While halted, freeze() reloads freezeState every frame, which
-- would undo the write, so the write goes into freezeState itself: load the halted frame,
-- write, save it again.
local function applyWrite(fn, ...)
    if frozen and not running and advanceRemaining == 0 then
        savestate.load(freezeState)
        local ok, err = pcall(fn, ...)
        savestate.save(freezeState)
        return ok, err
    end
    return pcall(fn, ...)
end

-- Runs a write command and returns its reply. Never raises, like runRead.
local function runWrite(verb, args)
    if #args ~= 2 then
        return "error: usage: " .. WRITE_USAGE[verb]
    end
    local target, max = nil, 255
    if verb == "setregister" then
        target = args[1]
        max = REGISTER_MAX[target]
        if not max then
            return "error: unknown register '" .. target .. "'"
        end
    else
        target = parseInteger(args[1])
        if not target then
            return "error: invalid number '" .. args[1] .. "'"
        end
    end
    local value = parseInteger(args[2])
    if not value then
        return "error: invalid number '" .. args[2] .. "'"
    elseif value < 0 or value > max then
        return "error: value must be 0.." .. max
    end
    local ok, err = applyWrite(memory[verb], target, value)
    if not ok then
        return "error: " .. tostring(err)
    end
    return "ok"
end

local function runCommand(command)
    commandCount = commandCount + 1
    log("command #%d received: '%s'", commandCount, command)
    lastCommand = string.format("#%d %s", commandCount, command)
    local rawCommand = command
    command = string.lower(command)
    local screenshotPath = string.match(rawCommand, "^%a+%s+(.-)%s*$")
    local advanceArg = string.match(command, "^advanceemulation%s*(%d*)$")
    local words = {}
    for word in string.gmatch(command, "%S+") do
        words[#words + 1] = word
    end
    local verb = table.remove(words, 1)
    if (advanceRemaining > 0 or screenshotPending) and command ~= "status" and not READ_USAGE[verb]
            and not WRITE_USAGE[verb] then
        reply("error: busy")
    elseif READ_USAGE[verb] then
        reply(runRead(verb, words))
    elseif WRITE_USAGE[verb] then
        reply(runWrite(verb, words))
    elseif string.match(command, "^screenshot%s") or command == "screenshot" then
        if not screenshotPath or screenshotPath == "" or command == "screenshot" then
            reply("error: screenshot needs a path")
        else
            gui.savescreenshotas(screenshotPath)
            screenshotPending = true
            log("saving screenshot to %s", screenshotPath)
        end
    elseif advanceArg then
        local frames = advanceArg == "" and 1 or tonumber(advanceArg)
        if running then
            reply("error: emulation is running")
        elseif frames < 1 then
            reply("error: frame count must be at least 1")
        else
            advanceRemaining = frames
            -- otherwise, when n = 1, advanceRemaining is back to 0 by the time freeze()
            -- runs, and it would reload the halted frame instead of saving the new one
            frozen = false
            log("advancing %d frame(s)", frames)
        end
    elseif command == "continue" then
        running = true
        log("emulation running")
        reply("ok")
    elseif command == "stop" then
        running = false
        log("emulation halted")
        reply("ok")
    elseif command == "status" then
        reply(string.format('{"frame":%d,"running":%s}', emu.framecount(), tostring(running)))
    else
        reply("error: unknown command '" .. command .. "'")
    end
end

-- Reads the marker lines the helper appended since the last poll.
local function pollStatus()
    if not statusFile then
        return
    end
    -- seeking clears the EOF flag, otherwise reads would keep returning nothing
    statusFile:seek("set", statusOffset)
    local chunk = statusFile:read("*a")
    if not chunk or chunk == "" then
        return
    end
    statusOffset = statusOffset + #chunk
    recvBuffer = recvBuffer .. chunk
    while true do
        local lineEnd = string.find(recvBuffer, "\n", 1, true)
        if not lineEnd then
            break
        end
        local line = string.sub(recvBuffer, 1, lineEnd - 1)
        recvBuffer = string.sub(recvBuffer, lineEnd + 1)
        if line == "#LISTENING" then
            status = "listening"
            clientAddr = ""
            log("listening on %s:%d", HOST, PORT)
        elseif string.sub(line, 1, 10) == "#CONNECTED" then
            status = "connected"
            clientAddr = string.sub(line, 12)
            log("client connected: %s", clientAddr)
        elseif string.sub(line, 1, 4) == "#CMD" then
            runCommand(string.sub(line, 6))
        elseif string.sub(line, 1, 7) == "#FAILED" then
            status = "failed"
            log("listen failed: %s", string.sub(line, 9))
        end
    end
end

-- Holds the game still while halted. emu.pause() would also stop this script, so
-- instead the state is saved once and reloaded every frame.
local function freeze()
    if running or advanceRemaining > 0 then
        frozen = false
    elseif not frozen then
        savestate.save(freezeState)
        frozen = true
    else
        savestate.load(freezeState)
    end
end

local function drawStatus()
    gui.text(2, 10, string.format("Port: %d", PORT))
    if status == "listening" then
        gui.text(2, 19, "Status: waiting for connection")
    elseif status == "connected" then
        gui.text(2, 19, "Status: connected")
        gui.text(2, 28, "Client: " .. clientAddr)
    elseif status == "failed" then
        gui.text(2, 19, "Status: listen failed")
    else
        gui.text(2, 19, "Status: starting")
    end
    if lastCommand ~= "" then
        gui.text(2, 46, "Last cmd: " .. lastCommand)
    end
    gui.text(2, 37, running and "Emulation running" or "Emulation halted")
end

emu.registerexit(shutdown)

start()

while true do
    pollStatus()
    drawStatus()
    emu.frameadvance()
    if screenshotPending then
        screenshotPending = false
        reply("ok")
    end
    if advanceRemaining > 0 then
        advanceRemaining = advanceRemaining - 1
        if advanceRemaining == 0 then
            reply("ok")
        end
    end
    -- after the frame, so the next commands see exactly the halted frame, not the one
    -- the game ran on from it
    freeze()
end
