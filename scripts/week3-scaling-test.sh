#!/usr/bin/env bash
# 3주차 미션 3 — CPU(또는 메모리)에 부하를 주고, Auto Scaling 이 일어나는 동안 요청이 실패 없이 들어오는지 확인.
#
#   bash scripts/week3-scaling-test.sh            # CPU
#   MODE=mem bash scripts/week3-scaling-test.sh   # 메모리
#
# 전제: deploy/04-autoscaling.sh 를 실행했고, zero-downtime-lab 이 localhost:9376 에 떠 있다.
#
# 흐름
#   1. lab 으로 일정한 트래픽(기본 150rps, 15분)을 ALB 에 흘린다 — 사용자 역할
#   2. 1분 뒤 InService 인스턴스 전부에 SSM 으로 부하를 건다 (기본 10분)
#        cpu: 코어 수만큼 busy loop. nice 19 라 앱이 CPU 를 먼저 쓴다 → 지표는 100% 인데 앱은 덜 느려진다
#        mem: MEM_MB 만큼 메모리를 잡고 있는다. oom_score_adj=1000 이라 OOM 이 나면 java 대신 이게 죽는다
#   3. 15초마다 ASG 대수 · 타겟 healthy 수 · 경보 상태 · lab 실패 수를 찍는다
#   4. 끝나면 결과를 deploy/results/scaling-<mode>.{json,log} 에 남긴다
#
# 성공 기준: ASG 가 늘어났고(2 → 3), 그동안 lab 실패가 0.
set -euo pipefail
cd "$(dirname "$0")/.."
source deploy/env.sh

MODE=${MODE:-cpu}
RPS=${RPS:-150}
DURATION=${DURATION:-900}      # lab 전체 시간
STRESS_SEC=${STRESS_SEC:-600}  # 부하 시간 — 경보 3분 + 부팅·헬스체크 3~5분이 들어가야 한다
MEM_MB=${MEM_MB:-250}
LAB=${LAB:-http://localhost:9376}
OUT=deploy/results/scaling-$MODE
mkdir -p deploy/results

ALB=$(aws elbv2 describe-load-balancers --names "$ALB_NAME" --query 'LoadBalancers[0].DNSName' --output text)
TG=$(aws elbv2 describe-target-groups --names "$TG_NAME" --query 'TargetGroups[0].TargetGroupArn' --output text)
curl -sf "$LAB/api/runs" >/dev/null 2>&1 || curl -sf "$LAB" >/dev/null || { echo "lab($LAB) 이 안 떠 있습니다: cd ~/Development/zero-downtime-lab && npm start"; exit 1; }

case "$MODE" in
  cpu) LOAD="for i in \$(seq \$(nproc)); do nohup nice -n 19 timeout ${STRESS_SEC} sh -c 'while :; do :; done' >/dev/null 2>&1 & done" ;;
  mem) LOAD="nohup nice -n 19 timeout ${STRESS_SEC} sh -c \"echo 1000 > /proc/self/oom_score_adj; exec python3 -c 'import time;b=bytearray(${MEM_MB}<<20);[b.__setitem__(i,1) for i in range(0,len(b),4096)];time.sleep(${STRESS_SEC})'\" >/dev/null 2>&1 &" ;;
  *) echo "MODE=cpu|mem"; exit 1 ;;
esac

# 1. 트래픽 — 이메일 중복 확인(GET, DB 조회, 데이터가 쌓이지 않음)
say "1. lab 시작: ${RPS}rps × ${DURATION}s → http://$ALB"
RUN=$(jq -n --arg url "http://$ALB/members/email/scale{{counter}}@test.local" \
          --argjson rps "$RPS" --argjson d "$DURATION" '{
  name: "3주차 스케일링 검증",
  target: { url: $url, method: "GET", headers: {}, body: "", timeoutMs: 5000 },
  success: { statusCodes: [200] },
  load: { rps: $rps, durationSec: $d },
  analysis: { slowThresholdMs: 1000, baselineSec: 30, minConsecutiveFailures: 3 }
}' | curl -sf -X POST "$LAB/api/runs" -H 'Content-Type: application/json' -d @- | jq -r .runId)
echo "  runId=$RUN   (브라우저 $LAB 에서도 볼 수 있습니다)"

: > "$OUT.log"
log() { echo "$*" | tee -a "$OUT.log"; }
snapshot() {
  local asg healthy alarm lab
  asg=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" \
          --query 'AutoScalingGroups[0].[DesiredCapacity, length(Instances[?LifecycleState==`InService`])]' --output text)
  healthy=$(aws elbv2 describe-target-health --target-group-arn "$TG" \
          --query "length(TargetHealthDescriptions[?TargetHealth.State=='healthy'])" --output text)
  alarm=$(aws cloudwatch describe-alarms --alarm-name-prefix "TargetTracking-$ASG_NAME-AlarmHigh" \
          --query 'MetricAlarms[].StateValue' --output text | tr '\t' ',')
  lab=$(curl -s "$LAB/api/runs/$RUN" | jq -r '"\(.status) sent=\(.totals.sent) fail=\(.totals.failure)"')
  log "$(date +%H:%M:%S)  desired/inService=$(echo $asg | tr ' ' /)  healthy=$healthy  alarmHigh=${alarm:-?}  lab: $lab"
}

# 2. 1분 기다렸다가 부하
for _ in 1 2 3 4; do snapshot; sleep 15; done
IDS=($(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" \
         --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId' --output text))
say "2. ${MODE} 부하 ${STRESS_SEC}s → ${IDS[*]}"
PARAMS=$(mktemp)
python3 -c 'import json,sys; print(json.dumps({"commands": [sys.argv[1]]}))' "$LOAD" > "$PARAMS"
aws ssm send-command --instance-ids "${IDS[@]}" --document-name AWS-RunShellScript \
  --parameters "file://$PARAMS" --query Command.CommandId --output text >/dev/null
rm -f "$PARAMS"
log "$(date +%H:%M:%S)  ── ${MODE} 부하 시작 (${IDS[*]})"

# 3. 관찰
say "3. 관찰 (15초 간격, lab 이 끝날 때까지)"
while [ "$(curl -s "$LAB/api/runs/$RUN" | jq -r .status)" != finished ]; do
  snapshot
  sleep 15
done
snapshot

# 4. 결과
curl -s "$LAB/api/runs/$RUN" > "$OUT.json"
say "4. 결과"
aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG_NAME" --max-items 5 \
  --query 'Activities[].[StartTime,StatusCode,Description]' --output table | tee -a "$OUT.log"
jq -r '"총 요청 \(.totals.sent)  성공 \(.totals.success)  실패 \(.totals.failure) \(.totals.byType)  p95 \(.percentiles.p95)ms  p99 \(.percentiles.p99)ms  다운타임 \(.downtimeMs)ms"' "$OUT.json" | tee -a "$OUT.log"
echo
echo "원본: $OUT.json  /  타임라인: $OUT.log"
echo "부하가 끝나면 ASG 는 약 15분에 걸쳐 2대로 돌아옵니다 (스케일인은 보수적으로 동작)."
