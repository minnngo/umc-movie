package com.umc.movie.config;

import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.http.HttpHeaders;
import org.springframework.test.web.servlet.MockMvc;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.options;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.header;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

// 브라우저가 실제 요청 전에 보내는 사전 요청(OPTIONS)을 흉내 내서 CORS 허용 목록을 확인합니다.
@SpringBootTest(properties = "cors.allowed-origins=http://localhost:5173,https://movie.example.com")
@AutoConfigureMockMvc
class CorsTest {

    @Autowired
    private MockMvc mockMvc;

    @Test
    @DisplayName("허용 목록에 있는 프론트 주소의 사전 요청에는 Access-Control-Allow-Origin을 응답한다")
    void allowedOrigin() throws Exception {
        mockMvc.perform(options("/ratings")
                        .header(HttpHeaders.ORIGIN, "https://movie.example.com")
                        .header(HttpHeaders.ACCESS_CONTROL_REQUEST_METHOD, "POST"))
                .andExpect(status().isOk())
                .andExpect(header().string(HttpHeaders.ACCESS_CONTROL_ALLOW_ORIGIN, "https://movie.example.com"));
    }

    @Test
    @DisplayName("허용 목록에 없는 주소의 사전 요청은 403으로 거절한다")
    void disallowedOrigin() throws Exception {
        mockMvc.perform(options("/ratings")
                        .header(HttpHeaders.ORIGIN, "https://evil.example.com")
                        .header(HttpHeaders.ACCESS_CONTROL_REQUEST_METHOD, "POST"))
                .andExpect(status().isForbidden());
    }
}
