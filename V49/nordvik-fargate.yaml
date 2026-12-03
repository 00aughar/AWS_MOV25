#!/bin/bash
# testa-fargate.sh - Bevis for proof of concept: WordPress pa Fargate bakom samma ALB som EC2.
# Kor i Git Bash efter att nordvik-fargate ar byggd:
#   bash V49/fargate-poc/testa-fargate.sh          (status och 20 anrop)
#   bash V49/fargate-poc/testa-fargate.sh 40       (40 anrop)
# Fargate-svaren har headern X-Nordvik-Kalla. Svar utan headern kommer fran EC2-servrarna.

export MSYS_NO_PATHCONV=1
export AWS_PAGER=""
REGION="eu-north-1"
PREFIX="nordvik"
N="${1:-20}"
CLUSTER="$PREFIX-fargate"
SERVICE="$PREFIX-wordpress"
URL=$(aws cloudformation describe-stacks --stack-name "$PREFIX-skala" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='SiteUrl'].OutputValue" --output text | tr -d '\r')

echo "=== Tjansten ==="
aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICE" --region "$REGION" \
  --query "services[0].{Status:status,Startlage:launchType,Onskat:desiredCount,Kor:runningCount,TaskDef:taskDefinition}" --output table

echo "=== Tasks, en per zon ==="
TASKS=$(aws ecs list-tasks --cluster "$CLUSTER" --service-name "$SERVICE" --region "$REGION" --query "taskArns" --output text | tr -d '\r')
[ -n "$TASKS" ] && aws ecs describe-tasks --cluster "$CLUSTER" --tasks $TASKS --region "$REGION" \
  --query "tasks[].[taskArn,availabilityZone,lastStatus,healthStatus,cpu,memory]" --output table | sed 's#arn:aws:ecs:[^/]*/[^/]*/##'

echo "=== Storlek och roller i task-definitionen ==="
aws ecs describe-task-definition --task-definition "$PREFIX-wordpress" --region "$REGION" \
  --query "taskDefinition.{CPU:cpu,Minne:memory,Avbild:containerDefinitions[0].image,ExecutionRole:executionRoleArn,TaskRole:taskRoleArn,Hemligheter:join(', ',containerDefinitions[0].secrets[].name)}" --output table

echo "=== Mal i Fargates target group ==="
TG=$(aws elbv2 describe-target-groups --names "$PREFIX-fargate-tg" --region "$REGION" --query "TargetGroups[0].TargetGroupArn" --output text | tr -d '\r')
aws elbv2 describe-target-health --target-group-arn "$TG" --region "$REGION" \
  --query "TargetHealthDescriptions[].[Target.Id,Target.AvailabilityZone,TargetHealth.State]" --output table

echo "=== Viktad regel i lyssnaren ==="
LISTENER=$(aws cloudformation list-exports --region "$REGION" --query "Exports[?Name=='$PREFIX-ListenerArn'].Value" --output text | tr -d '\r')
aws elbv2 describe-rules --listener-arn "$LISTENER" --region "$REGION" \
  --query "Rules[?Priority=='10'].Actions[0].ForwardConfig.TargetGroups[].[TargetGroupArn,Weight]" --output table | sed 's#arn:aws:elasticloadbalancing:[^/]*/##'

echo "=== $N anrop till $URL/wp-login.php ==="
F=0; E=0
for i in $(seq 1 "$N"); do
  SVAR=$(curl -s -m 10 -o /dev/null -D - "$URL/wp-login.php")
  KOD=$(echo "$SVAR" | head -1 | awk '{print $2}')
  KALLA=$(echo "$SVAR" | grep -i '^X-Nordvik-Kalla:' | cut -d' ' -f2- | tr -d '\r')
  if [ -n "$KALLA" ]; then F=$((F+1)); echo "  $KOD  $KALLA"; else E=$((E+1)); echo "  $KOD  ec2"; fi
done
echo "Fargate: $F   EC2: $E   av $N"

echo "=== Containerns senaste loggrader ==="
aws logs tail "/$PREFIX/fargate" --region "$REGION" --since 30m --format short 2>/dev/null | grep -v "ELB-HealthChecker" | tail -8
