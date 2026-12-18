#!/usr/bin/env bash
# 3주차 미션 1 — 개선 후 재측정. 2주차와 같은 방법(limit-test.sh, POST /movie-records, 40초)으로
# 목표 RPS 를 lab 여러 개에 나눠 동시에 쏘고, 미션 표에 넣을 한 줄로 합친다.
#
#   bash scripts/week3-measure.sh 1200            # 2주차에 꺾였던 지점
#   bash scripts/week3-measure.sh 1200 1600 2000  # 새 한계 찾기 (단계 사이 70초 쉼)
#
# 전제
#   - 개선한 이미지가 배포돼 있다:  bash deploy/deploy.sh
#   - lab 2개가 떠 있다 (lab 1개는 1000rps 가 상한이라 1200 부터는 2개가 필요하다)
#       cd ~/Development/zero-downtime-lab && npm start               # :9376
#       cd ~/Development/zero-downtime-lab && PORT=9377 npm start     # :9377
#   - LABS 로 lab 주소 목록을 바꿀 수 있다 (쉼표 구분). 1000rps 이하만 잴 거면 1개여도 된다.
set -euo pipefail
cd "$(dirname "$0")/.."

LABS=${LABS:-http://localhost:9376,http://localhost:9377}
IFS=, read -ra LAB_LIST <<< "$LABS"
N=${#LAB_LIST[@]}
DURATION=${DURATION:-40}
OUT=deploy/results/week3
mkdir -p "$OUT"
[ $# -gt 0 ] || set -- 1200

for L in "${LAB_LIST[@]}"; do
  curl -sf "$L" >/dev/null || { echo "lab $L 이 안 떠 있습니다"; exit 1; }
done

first=1
for TOTAL in "$@"; do
  [ $first -eq 1 ] || sleep "${GAP:-70}"
  first=0
  PER=$(( TOTAL / N ))
  echo "▶ 목표 ${TOTAL}rps = lab ${N}개 × ${PER}rps"
  pids=()
  for i in "${!LAB_LIST[@]}"; do
    TAG="-of$TOTAL-$i" LAB="${LAB_LIST[$i]}" OUT="$OUT" DURATION="$DURATION" GAP=0 \
      bash scripts/limit-test.sh "$PER" &
    pids+=($!)
  done
  for p in "${pids[@]}"; do wait "$p"; done

  python3 - "$OUT" "$TOTAL" "$PER" "$N" "$DURATION" <<'PY' | tee -a "$OUT/summary.md"
import json, sys
out, total, per, n, dur = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
runs = [json.load(open(f"{out}/limit-{per}-of{total}-{i}.json")) for i in range(n)]
sent = sum(r["totals"]["sent"] for r in runs)
succ = sum(r["totals"]["success"] for r in runs)
fail = sum(r["totals"]["failure"] for r in runs)
drop = sum(r["totals"]["dropped"] for r in runs)
# 백분위수는 lab 끼리 합칠 수 없다 → 더 나쁜 쪽(최댓값)을 적는다. 2주차 1200 도 a/b 가 거의 같았다.
p95 = max(r["percentiles"]["p95"] for r in runs)
p99 = max(r["percentiles"]["p99"] for r in runs)
types = {}
for r in runs:
    for k, v in r["totals"]["byType"].items():
        types[k] = types.get(k, 0) + v
kinds = ", ".join(f"{k} {v}" for k, v in types.items() if v) or "-"
print(f"| {total} | {succ/dur:.1f}/s | {p95:,}ms | {p99:,}ms | {fail/sent*100:.2f}% ({fail:,} / {sent:,}) | {kinds} | {drop:,} |")
PY
done
echo
echo "표 머리: | 목표 RPS | 처리량 | p95 | p99 | 에러율 (실패/보낸 수) | 실패 유형 | dropped |"
echo "누적 요약: $OUT/summary.md"
