package com.github.biczomate;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import tools.jackson.databind.json.JsonMapper;

import java.io.IOException;
import java.net.Socket;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.function.Function;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

class FceuxConnectionTest {
    private FakeBridge bridge;

    @AfterEach
    void closeBridge() throws IOException {
        if (bridge != null) {
            bridge.close();
        }
    }

    private FceuxConnection connect(Function<String, String> responder) throws IOException {
        bridge = new FakeBridge(responder);
        return new FceuxConnection(new Socket("127.0.0.1", bridge.port()), new JsonMapper());
    }

    private FceuxConnection replyingWith(String reply) throws IOException {
        return connect(command -> reply);
    }

    @Test
    void readByteSendsDecimalAddressAndParsesReply() throws IOException {
        FceuxConnection c = replyingWith("200");
        assertEquals(200, c.readByte(0x2002));
        assertEquals(List.of("readbyte 8194"), bridge.received());
    }

    @Test
    void readByteSignedParsesNegativeReply() throws IOException {
        FceuxConnection c = replyingWith("-128");
        assertEquals(-128, c.readByteSigned(16));
        assertEquals(List.of("readbytesigned 16"), bridge.received());
    }

    @Test
    void readWordWithoutHighAddressSendsOneArgument() throws IOException {
        FceuxConnection c = replyingWith("65535");
        assertEquals(65535, c.readWord(0x10, null));
        assertEquals(List.of("readword 16"), bridge.received());
    }

    @Test
    void readWordSignedWithHighAddressSendsBoth() throws IOException {
        FceuxConnection c = replyingWith("-32768");
        assertEquals(-32768, c.readWordSigned(0x10, 0x20));
        assertEquals(List.of("readwordsigned 16 32"), bridge.received());
    }

    @Test
    void readByteRangeParsesJsonArray() throws IOException {
        FceuxConnection c = replyingWith("[0,255,16]");
        assertEquals(List.of(0, 255, 16), c.readByteRange(0, 3));
        assertEquals(List.of("readbyterange 0 3"), bridge.received());
    }

    @Test
    void readByteRangeParsesEmptyArray() throws IOException {
        FceuxConnection c = replyingWith("[]");
        assertEquals(List.of(), c.readByteRange(0, 0));
    }

    @Test
    void getRegisterSendsNameUnchanged() throws IOException {
        FceuxConnection c = replyingWith("32768");
        assertEquals(32768, c.getRegister("pc"));
        assertEquals(List.of("getregister pc"), bridge.received());
    }

    @Test
    void bridgeErrorOnReadCarriesBridgeText() throws IOException {
        FceuxConnection c = replyingWith("error: unknown register 'q'");
        var e = assertThrows(FceuxBridgeException.class, () -> c.getRegister("q"));
        assertEquals("error: unknown register 'q'", e.getMessage());
    }

    @Test
    void writeByteSendsDecimalArguments() throws IOException {
        FceuxConnection c = replyingWith("ok");
        c.writeByte(0x2007, 0xFF);
        assertEquals(List.of("writebyte 8199 255"), bridge.received());
    }

    @Test
    void setRegisterSendsNameUnchanged() throws IOException {
        FceuxConnection c = replyingWith("ok");
        c.setRegister("pc", 0x8000);
        assertEquals(List.of("setregister pc 32768"), bridge.received());
    }

    @Test
    void bridgeErrorOnWriteCarriesBridgeText() throws IOException {
        FceuxConnection c = replyingWith("error: value must be 0..255");
        var e = assertThrows(FceuxBridgeException.class, () -> c.writeByte(0, 256));
        assertEquals("error: value must be 0..255", e.getMessage());
    }

    @Test
    void bridgeErrorOnExistingCommandCarriesBridgeText() throws IOException {
        FceuxConnection c = replyingWith("error: busy");
        var e = assertThrows(FceuxBridgeException.class, c::continueEmulation);
        assertEquals("error: busy", e.getMessage());
    }

    @Test
    void unexpectedReplyIsReported() throws IOException {
        FceuxConnection c = replyingWith("what");
        var stop = assertThrows(FceuxBridgeException.class, c::stopEmulation);
        assertEquals("unexpected reply: what", stop.getMessage());
        var read = assertThrows(FceuxBridgeException.class, () -> c.readByte(0));
        assertEquals("unexpected reply: what", read.getMessage());
    }

    @Test
    void closedConnectionFails() throws IOException {
        FceuxConnection c = connect(command -> null);
        var e = assertThrows(FceuxBridgeException.class, () -> c.readByte(0));
        assertEquals("FCEUX bridge closed the connection", e.getMessage());
    }

    @Test
    void concurrentCallsGetTheirOwnReplies() throws Exception {
        FceuxConnection c = connect(command -> command.substring("readbyte ".length()));
        List<Callable<Void>> workers = new ArrayList<>();
        for (int t = 0; t < 8; t++) {
            int thread = t;
            workers.add(() -> {
                for (int i = 0; i < 250; i++) {
                    int address = thread * 1000 + i;
                    assertEquals(address, c.readByte(address));
                }
                return null;
            });
        }
        try (ExecutorService pool = Executors.newFixedThreadPool(8)) {
            for (Future<Void> f : pool.invokeAll(workers)) {
                f.get();
            }
        }
    }

    @Test
    void lineBreakInCommandIsRejectedWithoutDesyncingReplies() throws IOException {
        FceuxConnection c = connect(command -> command.startsWith("readbyte ") ? "7" : "1");
        var e = assertThrows(FceuxBridgeException.class, () -> c.getRegister("a\nb"));
        assertEquals("command must not contain line breaks", e.getMessage());
        assertThrows(FceuxBridgeException.class, () -> c.takeScreenshot("x\r.png"));
        assertEquals(7, c.readByte(0));
        assertEquals(List.of("readbyte 0"), bridge.received());
    }
}
