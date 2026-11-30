-- =====================================================================
--  영화 평점 서비스 운영 DB 스키마 (MySQL 8.0)
--  RDS 에서 한 번 실행해 테이블을 준비합니다. 운영 앱은 ddl-auto: validate 라
--  테이블을 만들지 않고, 이 스키마가 엔티티와 맞는지만 검사합니다.
--
--  실행 (EC2 안에서, 비밀번호는 프롬프트에 입력):
--    mysql -h {RDS_ENDPOINT} -P 3306 -u {DB_USER} -p umc_movie < 01_schema.sql
-- =====================================================================

SET NAMES utf8mb4;

-- ---------------------------------------------------------------------
-- member : 회원 (entity/Member.java)
-- UNIQUE 키 이름에 email / nickname 이 들어가야 GlobalExceptionHandler 가
-- 동시 가입 시 제약 위반을 MEMBER4091 / MEMBER4092 로 바꿔 응답할 수 있습니다.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS member (
    member_id  BIGINT       NOT NULL AUTO_INCREMENT,
    email      VARCHAR(254) NOT NULL,
    password   VARCHAR(60)  NOT NULL COMMENT 'BCrypt 해시',
    nickname   VARCHAR(50)  NOT NULL,
    created_at DATETIME(6)  NOT NULL,
    updated_at DATETIME(6)  NOT NULL,
    PRIMARY KEY (member_id),
    UNIQUE KEY uq_member_email (email),
    UNIQUE KEY uq_member_nickname (nickname)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- ---------------------------------------------------------------------
-- rating : 평점 (entity/Rating.java)
-- 한 회원은 한 영화에 평점을 하나만 남깁니다. (member_id, movie_id) UNIQUE 키가
-- 유저별 평점 조회(member_id 로 찾기)의 인덱스 역할도 함께 합니다.
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS rating (
    rating_id  BIGINT      NOT NULL AUTO_INCREMENT,
    member_id  BIGINT      NOT NULL,
    movie_id   BIGINT      NOT NULL COMMENT 'TMDB 영화 ID (외래 키 아님)',
    score      TINYINT     NOT NULL COMMENT '1~5',
    comment    TEXT        NULL,
    created_at DATETIME(6) NOT NULL,
    updated_at DATETIME(6) NOT NULL,
    PRIMARY KEY (rating_id),
    UNIQUE KEY uq_rating_member_movie (member_id, movie_id),
    CONSTRAINT fk_rating_member FOREIGN KEY (member_id) REFERENCES member (member_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- ---------------------------------------------------------------------
-- favorite : 즐겨찾기 (entity/Favorite.java)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS favorite (
    favorite_id BIGINT      NOT NULL AUTO_INCREMENT,
    member_id   BIGINT      NOT NULL,
    movie_id    BIGINT      NOT NULL COMMENT 'TMDB 영화 ID (외래 키 아님)',
    created_at  DATETIME(6) NOT NULL,
    updated_at  DATETIME(6) NOT NULL,
    PRIMARY KEY (favorite_id),
    UNIQUE KEY uq_favorite_member_movie (member_id, movie_id),
    CONSTRAINT fk_favorite_member FOREIGN KEY (member_id) REFERENCES member (member_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
