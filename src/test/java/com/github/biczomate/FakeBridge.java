package com.github.biczomate;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.PrintWriter;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.function.Function;

/**
 * Test stand-in for luabridge/listener.lua: accepts one client and answers every
 * received command line with the responder's reply. A null reply closes the client.
 */
final class FakeBridge implements AutoCloseable {
    private final ServerSocket server;
    private final List<String> received = Collections.synchronizedList(new ArrayList<>());

    FakeBridge(Function<String, String> responder) throws IOException {
        server = new ServerSocket(0, 1, InetAddress.getLoopbackAddress());
        Thread thread = new Thread(() -> serve(responder), "fake-bridge");
        thread.setDaemon(true);
        thread.start();
    }

    int port() {
        return server.getLocalPort();
    }

    List<String> received() {
        synchronized (received) {
            return List.copyOf(received);
        }
    }

    private void serve(Function<String, String> responder) {
        try (Socket client = server.accept();
             BufferedReader in = new BufferedReader(new InputStreamReader(client.getInputStream()));
             PrintWriter out = new PrintWriter(client.getOutputStream(), true)) {
            String line;
            while ((line = in.readLine()) != null) {
                received.add(line);
                String reply = responder.apply(line);
                if (reply == null) {
                    return;
                }
                out.println(reply);
            }
        } catch (IOException ignored) {
            // the test closed the bridge
        }
    }

    @Override
    public void close() throws IOException {
        server.close();
    }
}
