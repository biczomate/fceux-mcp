package com.github.biczomate;

/**
 * A bridge command failed. The message is the bridge's own error reply
 * (e.g. {@code error: busy}) or a description of the connection problem.
 */
public class FceuxBridgeException extends RuntimeException {
    public FceuxBridgeException(String message) {
        super(message);
    }
}
