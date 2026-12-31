package com.arengineering.llmgateway.config;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.client.reactive.ReactorClientHttpConnector;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.netty.http.client.HttpClient;

@Configuration
public class WebClientConfig {

    @Bean
    WebClient ollamaWebClient(GatewayProperties properties) {
        return WebClient.builder()
                .baseUrl(properties.ollama().baseUrl())
                // Ollama is local-first: never route it through an env/system proxy.
                .clientConnector(new ReactorClientHttpConnector(HttpClient.create().noProxy()))
                // Embeddings and model lists can be sizeable; raise the in-memory cap.
                .codecs(codecs -> codecs.defaultCodecs().maxInMemorySize(16 * 1024 * 1024))
                .build();
    }
}
