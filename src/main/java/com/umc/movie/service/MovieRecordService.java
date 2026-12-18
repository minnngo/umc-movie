package com.umc.movie.service;

import com.umc.movie.dto.CreateMovieRecordRequest;
import com.umc.movie.dto.FavoriteResponse;
import com.umc.movie.dto.MovieRecordResponse;
import com.umc.movie.dto.RatingResponse;
import com.umc.movie.entity.Favorite;
import com.umc.movie.entity.Member;
import com.umc.movie.entity.Rating;
import com.umc.movie.exception.ApiException;
import com.umc.movie.repository.FavoriteRepository;
import com.umc.movie.repository.MemberRepository;
import com.umc.movie.repository.RatingRepository;
import lombok.RequiredArgsConstructor;
import org.hibernate.exception.ConstraintViolationException;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.sql.SQLException;
import java.util.Set;

/**
 * 3주차 3.2 — 쿼리 왕복을 5번에서 2번으로 줄였습니다.
 *
 * <pre>
 * 이전: 회원 조회 → 평점 중복 확인 → 즐겨찾기 중복 확인 → 평점 저장 → 즐겨찾기 저장
 * 이후:                                                   평점 저장 → 즐겨찾기 저장
 * </pre>
 *
 * 지운 세 쿼리가 하던 검사는 DB 제약이 대신합니다.
 * <ul>
 *   <li>회원 조회 → rating/favorite 의 member_id 외래 키 : 없는 회원이면 INSERT 가 거절된다 (MySQL 1452)</li>
 *   <li>평점 중복 확인 → rating (member_id, movie_id) 유니크 : 같은 (회원, 영화)면 INSERT 가 거절된다 (MySQL 1062)</li>
 *   <li>즐겨찾기 중복 확인 → favorite (member_id, movie_id) 유니크</li>
 * </ul>
 * 제약 위반이 나면 트랜잭션 전체가 롤백되므로 "둘 다 저장되거나 둘 다 안 된다"는 약속은 그대로입니다.
 * 응답 코드(MEMBER404_1 / RATING409_1 / FAVORITE409_1)도 이전과 같습니다.
 */
@Service
@RequiredArgsConstructor
public class MovieRecordService {

    private final MemberRepository memberRepository;
    private final RatingRepository ratingRepository;
    private final FavoriteRepository favoriteRepository;

    // DB 가 돌려주는 에러 번호. 제약 "이름" 은 스키마를 누가 만들었느냐에 따라 달라서(01_schema.sql 의
    // uq_rating_member_movie 이거나, Hibernate 가 자동 생성한 UKr8hmc9... 이거나) 기준으로 삼지 않는다.
    private static final Set<Integer> UNIQUE_VIOLATION = Set.of(1062, 23505);              // MySQL ER_DUP_ENTRY, H2
    private static final Set<Integer> FK_VIOLATION = Set.of(1452, 23503, 23506);           // MySQL ER_NO_REFERENCED_ROW_2, H2

    @Transactional
    public MovieRecordResponse create(Long memberId, CreateMovieRecordRequest request) {
        // SELECT 없이 id 만 든 프록시를 만듭니다. INSERT 의 member_id 값으로만 쓰입니다.
        Member memberRef = memberRepository.getReferenceById(memberId);

        // id 생성 전략이 IDENTITY 라 save() 시점에 INSERT 가 바로 나갑니다.
        // 그래서 제약 위반도 그 save() 에서 바로 터지고, "어느 INSERT 가 막혔는지" 로 원인을 가릴 수 있습니다.
        Rating savedRating;
        try {
            savedRating = ratingRepository.save(Rating.builder()
                    .member(memberRef)
                    .movieId(request.movieId())
                    .score(request.score())
                    .comment(request.comment())
                    .build());
        } catch (DataIntegrityViolationException e) {
            throw translate(e, "RATING409_1", "이미 이 영화에 평점을 남기셨습니다.");
        }

        FavoriteResponse favoriteResponse = null;
        if (request.addToFavorites()) {
            try {
                Favorite savedFavorite = favoriteRepository.save(Favorite.builder()
                        .member(memberRef)
                        .movieId(request.movieId())
                        .build());
                favoriteResponse = FavoriteResponse.from(savedFavorite);
            } catch (DataIntegrityViolationException e) {
                // 여기서 던지면 위에서 저장한 평점도 함께 롤백됩니다
                throw translate(e, "FAVORITE409_1", "이미 이 영화를 즐겨찾기하셨습니다.");
            }
        }

        return new MovieRecordResponse(RatingResponse.from(savedRating), favoriteResponse);
    }

    /** 유니크 위반 → 409(이 INSERT 의 중복 코드), 외래 키 위반 → 404 MEMBER404_1. 예전 사전 검사와 같은 응답입니다. */
    private RuntimeException translate(DataIntegrityViolationException e, String conflictCode, String conflictMessage) {
        int vendorCode = e.getMostSpecificCause() instanceof SQLException sql ? sql.getErrorCode() : -1;
        boolean unique = UNIQUE_VIOLATION.contains(vendorCode)
                || (e.getCause() instanceof ConstraintViolationException cve
                    && cve.getKind() == ConstraintViolationException.ConstraintKind.UNIQUE);
        if (unique) {
            return new ApiException(HttpStatus.CONFLICT, conflictCode, conflictMessage);
        }
        if (FK_VIOLATION.contains(vendorCode)) {
            return new ApiException(HttpStatus.NOT_FOUND, "MEMBER404_1", "해당 회원을 찾을 수 없습니다.");
        }
        return e; // 예상하지 못한 위반(NOT NULL 등)은 숨기지 않고 그대로 올려 보냅니다
    }
}
