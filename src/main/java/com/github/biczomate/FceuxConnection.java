package com.github.biczomate;

import com.github.biczomate.tools.EmulationStatus;
import tools.jackson.core.JacksonException;
import tools.jackson.databind.ObjectMapper;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.PrintWriter;
import java.net.Socket;
import java.util.Arrays;
import java.util.List;

public class FceuxConnection {
    private final Socket socket;
    private final PrintWriter out;
    private final BufferedReader in;
    private final ObjectMapper objectMapper;

    public FceuxConnection(Socket socket, ObjectMapper objectMapper) throws IOException {
        this.socket = socket;
        this.out = new PrintWriter(socket.getOutputStream(), true);
        this.in = new BufferedReader(new InputStreamReader(socket.getInputStream()));
        this.objectMapper = objectMapper;
    }

    public void stopEmulation() {
        sendCommand("stop");
    }

    public void continueEmulation() {
        sendCommand("continue");
    }

    public EmulationStatus status() {
        return sendCommandWithExpectedResponse("status", EmulationStatus.class);
    }

    public void advanceEmulation(Integer n) {
        if (n == null) {
            sendCommand("advanceEmulation");
        } else {
            sendCommand("advanceEmulation %s".formatted(n));
        }
    }


    public void takeScreenshot(String path) {
        sendCommand("screenshot %s".formatted(path));
    }

    public int readByte(int address) {
        return sendCommandWithIntResponse("readbyte %d".formatted(address));
    }

    public int readByteSigned(int address) {
        return sendCommandWithIntResponse("readbytesigned %d".formatted(address));
    }

    public int readWord(int addressLow, Integer addressHigh) {
        return sendCommandWithIntResponse(wordCommand("readword", addressLow, addressHigh));
    }

    public int readWordSigned(int addressLow, Integer addressHigh) {
        return sendCommandWithIntResponse(wordCommand("readwordsigned", addressLow, addressHigh));
    }

    public List<Integer> readByteRange(int address, int length) {
        int[] bytes = sendCommandWithExpectedResponse("readbyterange %d %d".formatted(address, length), int[].class);
        return Arrays.stream(bytes).boxed().toList();
    }

    public int getRegister(String name) {
        return sendCommandWithIntResponse("getregister %s".formatted(name));
    }

    public void writeByte(int address, int value) {
        sendCommand("writebyte %d %d".formatted(address, value));
    }

    public void setRegister(String name, int value) {
        sendCommand("setregister %s %d".formatted(name, value));
    }

    private static String wordCommand(String verb, int addressLow, Integer addressHigh) {
        return addressHigh == null
                ? "%s %d".formatted(verb, addressLow)
                : "%s %d %d".formatted(verb, addressLow, addressHigh);
    }

    private void sendCommand(String command) {
        String response = exchange(command);
        if (!"ok".equals(response)) {
            throw unexpectedReply(response);
        }
    }

    private int sendCommandWithIntResponse(String command) {
        String response = exchange(command);
        try {
            return Integer.parseInt(response);
        } catch (NumberFormatException e) {
            throw unexpectedReply(response);
        }
    }

    private <T> T sendCommandWithExpectedResponse(String command, Class<T> responseType) {
        String response = exchange(command);
        try {
            return objectMapper.readValue(response, responseType);
        } catch (JacksonException e) {
            throw unexpectedReply(response);
        }
    }

    /**
     * Sends one command and reads its one-line reply as a single step, so concurrent
     * callers can't receive each other's replies.
     */
    private synchronized String exchange(String command) {
        if (command.indexOf('\n') >= 0 || command.indexOf('\r') >= 0) {
            // the bridge would read it as two commands and every later reply would be off by one
            throw new FceuxBridgeException("command must not contain line breaks");
        }
        String response;
        try {
            out.println(command);
            response = in.readLine();
        } catch (IOException e) {
            throw new FceuxBridgeException("FCEUX bridge I/O error: " + e.getMessage());
        }
        if (response == null) {
            throw new FceuxBridgeException("FCEUX bridge closed the connection");
        }
        if (response.startsWith("error:")) {
            throw new FceuxBridgeException(response);
        }
        return response;
    }

    private static FceuxBridgeException unexpectedReply(String response) {
        return new FceuxBridgeException("unexpected reply: " + response);
    }
}
