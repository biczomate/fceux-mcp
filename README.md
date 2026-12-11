# fceux-mcp

An [MCP](https://modelcontextprotocol.io) server that lets an AI agent control the [FCEUX](https://fceux.com) NES emulator.

## How it works

```
MCP client ──HTTP──▶ fceux-mcp (Spring Boot, :8080/mcp) ──TCP──▶ listener.lua (inside FCEUX, :5000)
```

- **`luabridge/listener.lua`** runs inside FCEUX as a Lua script. FCEUX's embedded Lua
  can't load native modules such as LuaSocket, so the script starts a small `python3`
  helper that owns the TCP socket and relays commands through a temp file that the script
  polls every frame. Replies go back over the helper's stdin.
- **The Java server** (Spring AI MCP server, stateless HTTP transport) connects to the
  bridge on `localhost:5000` at startup and exposes each bridge command as an MCP tool.

The emulation starts **halted** as soon as the Lua script is loaded. While halted, the
script holds the game still by reloading a savestate every frame; memory and register
writes are applied to that frozen state so they persist.

## Requirements

- FCEUX with Lua scripting support
- `python3` on the machine running FCEUX (used by the bridge's socket helper)
- JDK 25 (the project uses Spring Boot 4 and Java's instance `main` method)
- `lua5.1` – only to run the Lua bridge tests

## Getting started

1. Start FCEUX, load a ROM, and open **File → Lua → New Lua Script Window**. Run
   `luabridge/listener.lua`. The overlay should show `Port: 5000` and
   `Status: waiting for connection`.
2. Start the MCP server (the bridge must already be listening, or startup fails):

   ```bash
   ./gradlew bootRun
   ```

   The MCP endpoint is then available at `http://localhost:8080/mcp`.
3. Point your MCP client at it. For Claude Code, `.mcp.json`:

   ```json
   {
     "mcpServers": {
       "fceux": {
         "type": "http",
         "url": "http://localhost:8080/mcp"
       }
     }
   }
   ```

## MCP tools

| Tool | Description |
|------|-------------|
| `stopEmulation` | Halt the emulation on the current frame. |
| `continueEmulation` | Resume running the emulation in real time. |
| `status` | Current frame counter and whether the emulation is running. |
| `advanceEmulation(n?)` | Run exactly `n` frames (default 1) from the halted state, then halt again. |
| `screenshot(path)` | Save the current frame as a PNG at `path` on the machine running FCEUX. |
| `readByte(address)` / `readByteSigned(address)` | Read one byte of CPU address space. |
| `readWord(addressLow, addressHigh?)` / `readWordSigned(...)` | Read a little-endian 16-bit word. |
| `readByteRange(address, length)` | Read `length` bytes (max 65536) as a list of ints. |
| `getRegister(name)` | Read a CPU register: `a`, `x`, `y`, `s`, `p`, `pc`. |
| `writeByte(address, value)` | Write one byte to CPU address space. |
| `setRegister(name, value)` | Set a CPU register (0..255, or 0..65535 for `pc`). |

Addresses are plain integers (e.g. `8194` for `$2002`). There is no address filtering:
reading or writing I/O registers can have side effects. Tool calls run one at a time.

## Bridge protocol

The Lua bridge accepts one client at a time and speaks a simple line-based text protocol,
so it can also be driven directly, e.g. with `nc localhost 5000`:

```
status                      → {"frame":1234,"running":false}
advanceEmulation 10         → ok            (after 10 frames have run)
readbyte 0x20               → 170
readbyterange 768 4         → [0,255,16,3]
writebyte 32 1              → ok
screenshot /tmp/frame.png   → ok
```

Every command gets exactly one reply line: `ok`, the requested value, or
`error: <reason>`. Numbers may be decimal or `0x`-prefixed hex. While an
`advanceEmulation` or `screenshot` is in progress, other commands (except `status`,
reads and writes) are answered with `error: busy`. See the header of
`luabridge/listener.lua` for the full command list.

## Configuration

- Bridge host/port: `HOST` and `PORT` at the top of `luabridge/listener.lua`
  (default `127.0.0.1:5000`). Set `DEBUG = false` to silence the Lua console log.
- The Java side connects to port `5000` on localhost (`FceuxConnectorConfig`).
- MCP server settings live in `src/main/resources/application.yaml`; the HTTP port can be
  changed with the standard `server.port` property.

## Development

```bash
./gradlew test                          # Java tests (uses a fake bridge, no FCEUX needed)
lua5.1 luabridge/test/listener_test.lua # Lua bridge tests (FCEUX APIs stubbed)
```

The Lua tests must be run from the repository root.
