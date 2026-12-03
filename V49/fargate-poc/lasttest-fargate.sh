#!/bin/bash
# lasttest-fargate.sh - Hur mycket klarar en Fargate-task pa 0,25 vCPU?
# Skickar HTTP-anrop i tre steg (5, 15 och 30 samtidiga) fran en EC2-server mot ALB:n.
# Kor med vikten 0/100, sa att all trafik gar till Fargate:
#   bash V49/fargate-poc/lasttest-fargate.sh          (60 s per steg)
#   bash V49/fargate-poc/lasttest-fargate.sh 120      (120 s per steg)
# Resultat: anrop per sekund och svarstid per steg, Fargates CPU och om tjansten skalade ut.

DIR="$(cd "$(dirname "$0")" && pwd)"
export AWS_PAGER=""
REGION="eu-north-1"
PREFIX="nordvik"
SEK="${1:-60}"
URL=$(aws cloudformation describe-stacks --stack-name "$PREFIX-skala" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='SiteUrl'].OutputValue" --output text | tr -d '\r')
FORST=$(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=tag:Name,Values=$PREFIX-web" "Name=instance-state-name,Values=running" \
  --query "sort_by(Reservations[].Instances[],&InstanceId)[0].PrivateIpAddress" --output text | tr -d '\r')
START=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "Start $(date +%H:%M:%S). Last fran $FORST mot $URL/ i 3 steg a $SEK s"

bash "$DIR/../anslut.sh" alla "[ \"\$(hostname -I | awk '{print \$1}')\" = \"$FORST\" ] || exit 0
  sudo dnf install -y -q httpd-tools >/dev/null 2>&1
  for C in 5 15 30; do
    echo \"--- \$C samtidiga, \$(date +%H:%M:%S)\"
    ab -q -c \$C -t $SEK -s 30 \"$URL/\" 2>&1 | grep -E 'Complete requests|Failed requests|Non-2xx|Requests per second|Time per request:.*\\(mean\\)|  95%'
  done"

echo ""
echo "=== Fargates CPU per minut under testet (procent av 0,25 vCPU) ==="
aws cloudwatch get-metric-statistics --region "$REGION" --namespace AWS/ECS --metric-name CPUUtilization \
  --dimensions Name=ClusterName,Value="$PREFIX-fargate" Name=ServiceName,Value="$PREFIX-wordpress" \
  --start-time "$START" --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --period 60 --statistics Average Maximum \
  --query "sort_by(Datapoints,&Timestamp)[].[Timestamp,Average,Maximum]" --output table

echo "=== Skalningsaktiviteter for Fargate-tjansten ==="
aws application-autoscaling describe-scaling-activities --service-namespace ecs --region "$REGION" \
  --resource-id "service/$PREFIX-fargate/$PREFIX-wordpress" --max-items 6 \
  --query "ScalingActivities[].[StartTime,StatusCode,Description]" --output table

echo "=== Tasks nu ==="
aws ecs describe-services --cluster "$PREFIX-fargate" --services "$PREFIX-wordpress" --region "$REGION" \
  --query "services[0].{Onskat:desiredCount,Kor:runningCount}" --output table
