package com.umc.movie.controller;

import com.umc.movie.entity.Favorite;
import com.umc.movie.entity.Member;
import com.umc.movie.repository.FavoriteRepository;
import com.umc.movie.repository.MemberRepository;
import com.umc.movie.repository.RatingRepository;
import com.umc.movie.util.JwtUtil;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.ResultActions;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

/**
 * 3주차 3.2 — 사전 조회 3개를 지우고 DB 제약에 맡긴 뒤에도 응답이 예전과 같은지 확인합니다.
 *
 * 다른 API 테스트와 달리 클래스에 @Transactional 을 걸지 않습니다.
 * 제약 위반 뒤 "정말 롤백됐는지" 를 별도 트랜잭션에서 읽어 봐야 하기 때문입니다. 대신 끝날 때 직접 지웁니다.
 */
@SpringBootTest
@AutoConfigureMockMvc
class MovieRecordApiTest {

    @Autowired private MockMvc mockMvc;
    @Autowired private MemberRepository memberRepository;
    @Autowired private RatingRepository ratingRepository;
    @Autowired private FavoriteRepository favoriteRepository;
    @Autowired private JwtUtil jwtUtil;

    private Member member;
    private String authorizationHeader;

    @BeforeEach
    void setUp() {
        member = memberRepository.save(Member.builder()
                .email("record@umc.com")
                .password("$2a$10$abcdefghijklmnopqrstuv")
                .nickname("기록왕")
                .build());
        authorizationHeader = bearer(member.getMemberId());
    }

    @AfterEach
    void tearDown() {
        favoriteRepository.deleteAll();
        ratingRepository.deleteAll();
        memberRepository.deleteAll();
    }

    @Test
    @DisplayName("평점과 즐겨찾기를 함께 저장하면 201 과 둘 다의 결과를 응답한다")
    void create() throws Exception {
        record(authorizationHeader, 550L, true)
                .andExpect(status().isCreated())
                .andExpect(jsonPath("$.result.rating.movieId").value(550))
                .andExpect(jsonPath("$.result.favorite.movieId").value(550));

        assertThat(ratingRepository.existsByMember_MemberIdAndMovieId(member.getMemberId(), 550L)).isTrue();
        assertThat(favoriteRepository.existsByMember_MemberIdAndMovieId(member.getMemberId(), 550L)).isTrue();
    }

    @Test
    @DisplayName("같은 영화에 다시 기록하면 유니크 제약이 막고 409 RATING409_1 을 응답한다")
    void duplicateRating() throws Exception {
        record(authorizationHeader, 550L, false).andExpect(status().isCreated());

        record(authorizationHeader, 550L, false)
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value("RATING409_1"));
    }

    @Test
    @DisplayName("이미 즐겨찾기한 영화면 409 FAVORITE409_1 을 응답하고, 먼저 저장된 평점도 롤백된다")
    void duplicateFavoriteRollsBackRating() throws Exception {
        favoriteRepository.save(Favorite.builder().member(member).movieId(600L).build());

        record(authorizationHeader, 600L, true)
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value("FAVORITE409_1"));

        assertThat(ratingRepository.existsByMember_MemberIdAndMovieId(member.getMemberId(), 600L)).isFalse();
    }

    @Test
    @DisplayName("없는 회원의 토큰이면 외래 키 제약이 막고 404 MEMBER404_1 을 응답한다")
    void unknownMember() throws Exception {
        record(bearer(999_999L), 550L, true)
                .andExpect(status().isNotFound())
                .andExpect(jsonPath("$.code").value("MEMBER404_1"));

        assertThat(ratingRepository.count()).isZero();
    }

    private ResultActions record(String authorization, long movieId, boolean addToFavorites) throws Exception {
        return mockMvc.perform(post("/movie-records")
                .header(HttpHeaders.AUTHORIZATION, authorization)
                .contentType(MediaType.APPLICATION_JSON)
                .content("""
                        {"movieId": %d, "score": 5, "comment": "좋아요", "addToFavorites": %b}
                        """.formatted(movieId, addToFavorites)));
    }

    private String bearer(Long memberId) {
        return "Bearer " + jwtUtil.createAccessToken(memberId, "record@umc.com");
    }
}
