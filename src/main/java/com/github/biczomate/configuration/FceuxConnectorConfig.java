package com.github.biczomate.configuration;

import com.github.biczomate.FceuxConnection;
import lombok.extern.slf4j.Slf4j;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import tools.jackson.databind.ObjectMapper;

import java.net.Socket;

@Configuration
@Slf4j
public class FceuxConnectorConfig {
    @Bean
    public FceuxConnection fceuxConnection(ObjectMapper objectMapper) {
        try {
            Socket socket = new Socket((String) null, 5000);
            return new FceuxConnection(socket, objectMapper);
        } catch (Exception e) {
            log.error("Failed to create FCEUX Connection", e);
            throw new RuntimeException(e);
        }
    }
}
