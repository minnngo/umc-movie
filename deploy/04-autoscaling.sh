#!/usr/bin/env bash
# 3주차 3.3 — CPU / 메모리 기준 Auto Scaling.
#   bash deploy/04-autoscaling.sh
#
# 하는 일 (여러 번 실행해도 안전합니다)
#   1. 인스턴스 역할에 CloudWatchAgentServerPolicy 추가 (메모리 지표 PutMetricData)
#   2. 시작 템플릿 새 버전 — userdata.sh 에 CloudWatch Agent 블록이 들어간 버전
#   3. 이미 떠 있는 인스턴스에도 SSM 으로 Agent 설치 (새 템플릿은 새 인스턴스에만 적용되므로)
#   4. ASG: 최대 3대 · 워밍업 · 헬스체크 ELB
#   5. CPU 대상 추적 정책 (평균 CPU 60%)
#   6. 메모리 대상 추적 정책 (평균 mem_used_percent 70%) — 평소 사용률을 먼저 보고 판단
#
# 조절값 (환경변수)
#   MAX_SIZE=3  WARMUP=180  CPU_TARGET=60  MEM_TARGET=70  FORCE_MEM=0
cd "$(dirname "$0")/.."
source deploy/env.sh

MAX_SIZE=${MAX_SIZE:-3}
# 워크북은 120초. 이 구성은 부팅 → docker 설치 → 이미지 pull → JVM 기동까지 3분 가까이 걸려(1주차 측정)
# 120초면 "아직 안 뜬 인스턴스" 의 낮은 CPU 가 평균에 섞여 스케일아웃을 일찍 멈춘다.
WARMUP=${WARMUP:-180}
CPU_TARGET=${CPU_TARGET:-60}
MEM_TARGET=${MEM_TARGET:-70}
FORCE_MEM=${FORCE_MEM:-0}

# SSM 명령을 여러 인스턴스에 보내고 전부 끝날 때까지 기다린다
ssm_run() {   # ssm_run <parameters.json> <instance-id>...
  local params=$1; shift
  local cid st
  cid=$(aws ssm send-command --instance-ids "$@" --document-name AWS-RunShellScript \
          --parameters "file://$params" --query Command.CommandId --output text)
  for id in "$@"; do
    while :; do
      st=$(aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" \
             --query Status --output text 2>/dev/null || echo Pending)
      case "$st" in Pending|InProgress|Delayed) sleep 5 ;; *) break ;; esac
    done
    echo "  $id: $st"
    if [ "$st" != Success ]; then
      aws ssm get-command-invocation --command-id "$cid" --instance-id "$id" \
        --query StandardErrorContent --output text | tail -20 >&2
      return 1
    fi
  done
}

# ── 1. IAM
say "1. 인스턴스 역할 $ROLE 에 CloudWatchAgentServerPolicy 추가"
aws iam attach-role-policy --role-name "$ROLE" \
  --policy-arn arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy

# ── 2. 시작 템플릿 새 버전 (UserData 만 바꾸고 나머지는 $Latest 그대로)
say "2. 시작 템플릿 $LT_NAME 새 버전 (CloudWatch Agent 포함)"
B64=$(sed "s/__REGION__/$AWS_REGION/" deploy/userdata.sh | base64 | tr -d '\n')
aws ec2 create-launch-template-version --launch-template-name "$LT_NAME" \
  --source-version '$Latest' --launch-template-data "{\"UserData\":\"$B64\"}" \
  --query 'LaunchTemplateVersion.VersionNumber' --output text

# ── 3. 떠 있는 인스턴스에 Agent 설치
ALL=($(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" \
         --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId' --output text))
# SSM 에이전트가 응답하는(Online) 인스턴스에만 보낸다. 먹통인 인스턴스에 보내면 끝나지 않고 기다린다.
# 그런 인스턴스는 아래 4번(헬스체크 ELB)으로 교체되고, 새 인스턴스는 새 템플릿으로 Agent 를 갖고 뜬다.
IDS=()
for id in "${ALL[@]}"; do
  ping=$(aws ssm describe-instance-information --filters Key=InstanceIds,Values="$id" \
           --query 'InstanceInformationList[0].PingStatus' --output text)
  # LastPing 이 2분 넘게 지났으면 Online 이라고 나와도 먹통으로 본다
  last=$(aws ssm describe-instance-information --filters Key=InstanceIds,Values="$id" \
           --query 'InstanceInformationList[0].LastPingDateTime' --output text)
  age=$(python3 -c "import datetime as d,sys; t=d.datetime.fromisoformat(sys.argv[1]); print(int((d.datetime.now(t.tzinfo)-t).total_seconds()))" "$last" 2>/dev/null || echo 9999)
  if [ "$ping" = Online ] && [ "$age" -lt 600 ]; then IDS+=("$id"); else echo "  $id: SSM 응답 없음(마지막 $age초 전) — 건너뜀"; fi
done
say "3. 실행 중인 인스턴스 ${#IDS[@]}대에 CloudWatch Agent 설치 (SSM)"
PARAMS=$(mktemp)
# userdata.sh 의 ">>> cwagent ~ <<< cwagent" 블록을 한 줄씩 SSM commands 배열로 넘긴다
sed -n '/^# >>> cwagent/,/^# <<< cwagent/p' deploy/userdata.sh \
  | python3 -c 'import json,sys; print(json.dumps({"commands": sys.stdin.read().splitlines()}))' > "$PARAMS"
[ ${#IDS[@]} -gt 0 ] && ssm_run "$PARAMS" "${IDS[@]}"
rm -f "$PARAMS"

# ── 4. ASG
say "4. ASG: 최대 ${MAX_SIZE}대 · 워밍업 ${WARMUP}s · 헬스체크 ELB"
# 헬스체크 ELB: 인스턴스는 살아 있는데 앱만 죽은 경우도 ALB /health 를 보고 교체한다.
# 이 앱의 /health(HealthController)는 DB 를 건드리지 않아서, 커넥션 풀이 말라도 "멀쩡한 앱이 교체되는" 일은 없다.
aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG_NAME" \
  --max-size "$MAX_SIZE" --default-instance-warmup "$WARMUP" \
  --health-check-type ELB --health-check-grace-period 180

# ── 5. CPU 정책
say "5. CPU 대상 추적 정책 (평균 ${CPU_TARGET}%)"
aws autoscaling put-scaling-policy --auto-scaling-group-name "$ASG_NAME" \
  --policy-name umc-cpu-tracking --policy-type TargetTrackingScaling \
  --target-tracking-configuration "{
    \"PredefinedMetricSpecification\": { \"PredefinedMetricType\": \"ASGAverageCPUUtilization\" },
    \"TargetValue\": $CPU_TARGET
  }" --query PolicyARN --output text

# ── 6. 메모리 정책 — 평소 사용률을 먼저 본다
say "6. 메모리 지표가 올라오기를 기다립니다 (최대 5분)"
mem_avg() {
  local t
  t=$(python3 -c 'import datetime as d; n=d.datetime.now(d.timezone.utc); print((n-d.timedelta(minutes=10)).strftime("%Y-%m-%dT%H:%M:%SZ"), n.strftime("%Y-%m-%dT%H:%M:%SZ"))')
  aws cloudwatch get-metric-statistics --namespace CWAgent --metric-name mem_used_percent \
    --dimensions Name=AutoScalingGroupName,Value="$ASG_NAME" \
    --start-time "${t% *}" --end-time "${t#* }" --period 60 --statistics Average \
    --query 'sort_by(Datapoints,&Timestamp)[-1].Average' --output text
}
MEM=None
for _ in $(seq 1 30); do
  MEM=$(mem_avg)
  [ "$MEM" != None ] && break
  sleep 10
done
if [ "$MEM" = None ]; then
  echo "  메모리 지표가 아직 없습니다. 몇 분 뒤 이 스크립트를 다시 실행하세요."
  echo "  확인: aws cloudwatch list-metrics --namespace CWAgent --metric-name mem_used_percent"
  exit 1
fi
printf '  현재 평균 mem_used_percent = %.1f%%  (목표 %s%%)\n' "$MEM" "$MEM_TARGET"

# 평소 사용률이 목표에 가까우면 부하가 없어도 최대 대수까지 늘어나고 다시 줄지 않는다.
# (JVM 은 한 번 늘린 힙을 OS 에 잘 돌려주지 않아서, 메모리는 부하가 끝나도 잘 안 내려간다)
if python3 -c "import sys; sys.exit(0 if float('$MEM') + 10 < $MEM_TARGET else 1)" || [ "$FORCE_MEM" = 1 ]; then
  aws autoscaling put-scaling-policy --auto-scaling-group-name "$ASG_NAME" \
    --policy-name umc-mem-tracking --policy-type TargetTrackingScaling \
    --target-tracking-configuration "{
      \"CustomizedMetricSpecification\": {
        \"Namespace\": \"CWAgent\", \"MetricName\": \"mem_used_percent\",
        \"Dimensions\": [{ \"Name\": \"AutoScalingGroupName\", \"Value\": \"$ASG_NAME\" }],
        \"Statistic\": \"Average\"
      },
      \"TargetValue\": $MEM_TARGET
    }" --query PolicyARN --output text
else
  echo "  ⚠️ 평소 사용률이 목표($MEM_TARGET%)와 10%p 안쪽이라 메모리 정책을 걸지 않았습니다."
  echo "     걸면 부하 없이도 ${MAX_SIZE}대까지 늘어난 채로 머뭅니다."
  echo "     목표를 올려 다시:  MEM_TARGET=85 bash deploy/04-autoscaling.sh"
  echo "     그래도 걸려면:     FORCE_MEM=1 bash deploy/04-autoscaling.sh"
fi

# ── 확인
say "확인 — 정책과 경보 (INSUFFICIENT_DATA 는 지표가 아직 안 들어온 것, 1~3분 뒤 OK/ALARM 이 정상)"
aws autoscaling describe-policies --auto-scaling-group-name "$ASG_NAME" \
  --query 'ScalingPolicies[].[PolicyName,TargetTrackingConfiguration.TargetValue]' --output table
aws cloudwatch describe-alarms --alarm-name-prefix "TargetTracking-$ASG_NAME" \
  --query 'MetricAlarms[].[AlarmName,StateValue]' --output table
aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" \
  --query 'AutoScalingGroups[0].[MinSize,MaxSize,DesiredCapacity,HealthCheckType,DefaultInstanceWarmup]' --output table
say "다음: bash scripts/week3-scaling-test.sh   (CPU 부하를 주고 스케일아웃 중 실패 0 인지 확인)"
