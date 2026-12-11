package com.github.biczomate.tools;

import com.github.biczomate.FceuxConnection;
import lombok.RequiredArgsConstructor;
import org.springframework.ai.mcp.annotation.McpTool;
import org.springframework.ai.mcp.annotation.McpToolParam;
import org.springframework.stereotype.Component;

import java.util.List;

@Component
@RequiredArgsConstructor
public class FceuxTools {
    private final FceuxConnection fceuxConnection;

    @McpTool(description = "Halt (pause) the emulation on the current frame. The game state is frozen: the frame counter stops,"
            + " and memory reads, writes and setRegister act on that frozen frame. Has no effect if already halted."
            + " The emulation starts out halted when the FCEUX Lua bridge is loaded.",
            annotations = @McpTool.McpAnnotations(title = "Stop Emulation", readOnlyHint = false, destructiveHint = false, idempotentHint = true, openWorldHint = false))
    public void stopEmulation() {
        fceuxConnection.stopEmulation();
    }

    @McpTool(description = "Resume running the emulation in real time until stopEmulation is called. Has no effect if"
            + " already running. To step a precise number of frames instead, keep it halted and use advanceEmulation.",
            annotations = @McpTool.McpAnnotations(title = "Continue Emulation", readOnlyHint = false, destructiveHint = false, idempotentHint = true, openWorldHint = false))
    public void continueEmulation() {
        fceuxConnection.continueEmulation();
    }

    @McpTool(description = "Get the emulation status: frame is the FCEUX frame counter (emu.framecount) and running is"
            + " true while the emulation runs freely, false while halted. Tool calls run one at a time: a status"
            + " call sent while advanceEmulation or screenshot is still running waits for it to finish.",
            annotations = @McpTool.McpAnnotations(title = "Emulation Status", readOnlyHint = true, destructiveHint = false, idempotentHint = true, openWorldHint = false))
    public EmulationStatus status() {
        return fceuxConnection.status();
    }

    @McpTool(description = "Run exactly n frames (default 1) from the halted state, then halt again; returns once the frames"
            + " have run. Fails if the emulation is running (call stopEmulation first) or if n is less than 1."
            + " Use it to step the game frame by frame and observe memory or the screen in between.",
            annotations = @McpTool.McpAnnotations(title = "Advance Emulation", readOnlyHint = false, destructiveHint = false, idempotentHint = false, openWorldHint = false))
    public void advanceEmulation(@McpToolParam(required = false, description = "Number of frames to run before halting again, at least 1. Defaults to 1.") Integer n) {
        fceuxConnection.advanceEmulation(n);
    }

    @McpTool(description = "Save the current emulator frame as a PNG image to the given path and return once it is written."
            + " Works whether the emulation is running or halted. Read the file afterwards to look at it.",
            annotations = @McpTool.McpAnnotations(title = "Take Screenshot", readOnlyHint = false, destructiveHint = true, idempotentHint = true, openWorldHint = false))
    public void screenshot(@McpToolParam(description = "File path for the PNG, on the machine running FCEUX; use an absolute path, since a"
            + " relative one resolves against FCEUX's working directory. Case and spaces are kept.") String path) {
        fceuxConnection.takeScreenshot(path);
    }

    private static final String ADDRESS = "CPU address as an integer, e.g. 8194 for $2002.";
    private static final String READ_NOTES = " There is no address limit, and reading I/O registers (e.g. $2002) can have"
            + " side effects; the caller decides what is safe to read. The value is read at the current frame."
            + " Tool calls run one at a time: a read sent while advanceEmulation or screenshot is still running"
            + " waits for it to finish.";

    @McpTool(description = "Read one unsigned byte (0..255) of CPU address space with FCEUX memory.readbyte." + READ_NOTES,
            annotations = @McpTool.McpAnnotations(title = "Read Byte", readOnlyHint = true, destructiveHint = false, idempotentHint = true, openWorldHint = false))
    public int readByte(@McpToolParam(description = ADDRESS) Integer address) {
        return fceuxConnection.readByte(address);
    }

    @McpTool(description = "Read one signed byte (-128..127) of CPU address space with FCEUX memory.readbytesigned." + READ_NOTES,
            annotations = @McpTool.McpAnnotations(title = "Read Signed Byte", readOnlyHint = true, destructiveHint = false, idempotentHint = true, openWorldHint = false))
    public int readByteSigned(@McpToolParam(description = ADDRESS) Integer address) {
        return fceuxConnection.readByteSigned(address);
    }

    @McpTool(description = "Read an unsigned little-endian 16-bit word (0..65535) with FCEUX memory.readword:"
            + " the low byte from addressLow, the high byte from addressHigh (defaults to addressLow + 1)." + READ_NOTES,
            annotations = @McpTool.McpAnnotations(title = "Read Word", readOnlyHint = true, destructiveHint = false, idempotentHint = true, openWorldHint = false))
    public int readWord(
            @McpToolParam(description = "CPU address of the low byte as an integer, e.g. 8194 for $2002.") Integer addressLow,
            @McpToolParam(required = false, description = "CPU address of the high byte as an integer. Defaults to addressLow + 1.") Integer addressHigh) {
        return fceuxConnection.readWord(addressLow, addressHigh);
    }

    @McpTool(description = "Read a signed little-endian 16-bit word (-32768..32767) with FCEUX memory.readwordsigned:"
            + " the low byte from addressLow, the high byte from addressHigh (defaults to addressLow + 1)." + READ_NOTES,
            annotations = @McpTool.McpAnnotations(title = "Read Signed Word", readOnlyHint = true, destructiveHint = false, idempotentHint = true, openWorldHint = false))
    public int readWordSigned(
            @McpToolParam(description = "CPU address of the low byte as an integer, e.g. 8194 for $2002.") Integer addressLow,
            @McpToolParam(required = false, description = "CPU address of the high byte as an integer. Defaults to addressLow + 1.") Integer addressHigh) {
        return fceuxConnection.readWordSigned(addressLow, addressHigh);
    }

    @McpTool(description = "Read length bytes of CPU address space starting at address with FCEUX memory.readbyterange,"
            + " returned as a list of unsigned ints (0..255)." + READ_NOTES,
            annotations = @McpTool.McpAnnotations(title = "Read Byte Range", readOnlyHint = true, destructiveHint = false, idempotentHint = true, openWorldHint = false))
    public List<Integer> readByteRange(
            @McpToolParam(description = "First CPU address as an integer, e.g. 768 for $0300.") Integer address,
            @McpToolParam(description = "Number of bytes to read.") Integer length) {
        return fceuxConnection.readByteRange(address, length);
    }

    @McpTool(description = "Read a CPU register with FCEUX memory.getregister. Valid names: a, x, y, s, p, pc."
            + " The value is read at the current frame; tool calls run one at a time.",
            annotations = @McpTool.McpAnnotations(title = "Get Register", readOnlyHint = true, destructiveHint = false, idempotentHint = true, openWorldHint = false))
    public int getRegister(@McpToolParam(description = "Register name: a, x, y, s, p or pc.") String name) {
        return fceuxConnection.getRegister(name);
    }

    private static final String WRITE_NOTES = " While the emulation is halted, the write persists: it stays visible to"
            + " later reads and the halted frame does not move. Tool calls run one at a time.";

    @McpTool(description = "Write one byte (0..255) to CPU address space with FCEUX memory.writebyte."
            + " There is no address limit, and writing I/O registers (e.g. $2007) can have side effects;"
            + " the caller decides what is safe to write." + WRITE_NOTES,
            annotations = @McpTool.McpAnnotations(title = "Write Byte", readOnlyHint = false, destructiveHint = true, idempotentHint = false, openWorldHint = false))
    public void writeByte(
            @McpToolParam(description = ADDRESS) Integer address,
            @McpToolParam(description = "Byte value to write, 0..255.") Integer value) {
        fceuxConnection.writeByte(address, value);
    }

    @McpTool(description = "Set a CPU register with FCEUX memory.setregister. Valid names: a, x, y, s, p, pc."
            + " Values are 0..255, or 0..65535 for pc." + WRITE_NOTES,
            annotations = @McpTool.McpAnnotations(title = "Set Register", readOnlyHint = false, destructiveHint = true, idempotentHint = true, openWorldHint = false))
    public void setRegister(
            @McpToolParam(description = "Register name: a, x, y, s, p or pc.") String name,
            @McpToolParam(description = "New register value: 0..255, or 0..65535 for pc.") Integer value) {
        fceuxConnection.setRegister(name, value);
    }
}
