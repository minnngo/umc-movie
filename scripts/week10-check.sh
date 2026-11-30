#!/usr/bin/env bash
# 10주차 배포 점검 — 배포된 서버에 회원가입부터 즐겨찾기까지 순서대로 요청하고 결과를 보여줍니다.
# 토큰은 앞부분만 보여주고 가립니다. 제출용 캡처에 그대로 써도 됩니다.
#
# 사용법: bash scripts/week10-check.sh [API 주소]
#   예) bash scripts/week10-check.sh http://3.27.26.168:8080
set -uo pipefail

BASE=${1:-http://3.27.26.168:8080}
TS=$(date +%H%M%S)
EMAIL="week10-$(date +%m%d)$TS@umc.com"
NICK="w10$TS" # 닉네임은 12자 이하여야 합니다
PASSWORD='Umc1234!'

# "설명 | 상태코드 | code | result 요약" 한 줄을 찍습니다.
# accessToken 은 앞 12자만 남기고 가리고, 한글 폭을 계산해 열을 맞춥니다.
PRINT_LINE_PY=$(cat <<'PY'
import sys, json, unicodedata
label, status = sys.argv[1], sys.argv[2]
raw = sys.stdin.read()

def width(s):
    return sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in s)

def pad(s, n):
    return s + " " * max(n - width(s), 0)

def mask(o):
    if isinstance(o, dict):
        return {k: (v[:12] + "...(가림)" if k == "accessToken" and isinstance(v, str) else mask(v)) for k, v in o.items()}
    if isinstance(o, list):
        return [mask(x) for x in o]
    return o

try:
    d = mask(json.loads(raw))
    if isinstance(d, dict) and "code" in d:
        code, result = d["code"], d.get("result")
    else:
        code, result = ("(목록)" if isinstance(d, list) else "-"), d
    detail = json.dumps(result, ensure_ascii=False)
except Exception:
    code, detail = "-", raw
print(f"{pad(label, 40)} {status}  {pad(code, 14)} {detail[:90]}")
PY
)

# 응답 본문은 stdin 으로, 설명과 상태 코드는 인자로 넘깁니다.
print_line() {
  python3 -c "$PRINT_LINE_PY" "$1" "$2"
}

# 요청을 보내고 결과 한 줄을 찍습니다. 응답 본문은 LAST_BODY 에 남겨 다음 단계에서 씁니다.
call() {
  local label=$1; shift
  local out status body
  out=$(curl -s -m 10 -w $'\n%{http_code}' "$@")
  status=$(printf '%s' "$out" | tail -n 1)
  body=$(printf '%s' "$out" | sed '$d')
  printf '%s' "$body" | print_line "$label" "$status"
  LAST_BODY=$body
}

JSON='Content-Type: application/json'

echo "=================================================================="
echo " 영화 평점 서비스 배포 점검"
echo " API 주소 : $BASE"
echo " 점검 시각: $(date '+%Y-%m-%d %H:%M:%S')"
echo " 테스트 회원: $EMAIL"
echo "=================================================================="

call "0. 헬스 체크 GET /health" "$BASE/health"
call "1. 회원가입 POST /members" -X POST "$BASE/members" -H "$JSON" \
  -d "{\"email\":\"$EMAIL\",\"password\":\"$PASSWORD\",\"nickname\":\"$NICK\"}"
MEMBER_ID=$(printf '%s' "$LAST_BODY" | python3 -c 'import sys,json;print(json.load(sys.stdin)["result"]["memberId"])' 2>/dev/null)

call "2. 로그인 POST /auth/login" -X POST "$BASE/auth/login" -H "$JSON" \
  -d "{\"email\":\"$EMAIL\",\"password\":\"$PASSWORD\"}"
TOKEN=$(printf '%s' "$LAST_BODY" | python3 -c 'import sys,json;print(json.load(sys.stdin)["result"]["accessToken"])' 2>/dev/null)
AUTH="Authorization: Bearer $TOKEN"

call "3. 내 정보 (토큰 없음)" "$BASE/members/me"
call "3. 내 정보 (토큰 있음)" "$BASE/members/me" -H "$AUTH"
call "4. 평점 등록 POST /ratings" -X POST "$BASE/ratings" -H "$AUTH" -H "$JSON" \
  -d '{"movieId":550,"score":5,"comment":"배포 확인"}'
call "4. 유저별 평점 GET /members/$MEMBER_ID/ratings" "$BASE/members/$MEMBER_ID/ratings"
call "5. 내 즐겨찾기 (빈 목록)" "$BASE/favorites" -H "$AUTH"
call "5. 즐겨찾기 여부 (등록 전)" "$BASE/favorites/550" -H "$AUTH"
call "5. 즐겨찾기 등록 POST /favorites" -X POST "$BASE/favorites" -H "$AUTH" -H "$JSON" -d '{"movieId":550}'
call "5. 즐겨찾기 여부 (등록 후)" "$BASE/favorites/550" -H "$AUTH"
call "6. 평점 중복 등록" -X POST "$BASE/ratings" -H "$AUTH" -H "$JSON" \
  -d '{"movieId":550,"score":4,"comment":"다시"}'
call "6. 즐겨찾기 중복 등록" -X POST "$BASE/favorites" -H "$AUTH" -H "$JSON" -d '{"movieId":550}'
echo "=================================================================="
