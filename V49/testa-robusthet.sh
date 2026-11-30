#!/bin/bash
# testa-robusthet.sh - Visar att portalen svarar nar en server, en zon eller databasens zon faller bort.
# Kor i Git Bash pa din dator:
#   bash V49/testa-robusthet.sh server     (avslutar en webbserver, gruppen ersatter den)
#   bash V49/testa-robusthet.sh zon        (tar bort zon a fran gruppen i 10 min, sedan tillbaka)
#   bash V49/testa-robusthet.sh databas    (RDS failover till standby i andra zonen, kraver Multi-AZ)
# Under testet fragas portalen var 10:e sekund. Utdatan ar beviset.

REGION="eu-north-1"
PREFIX="nordvik"
ASG="$PREFIX-web-asg"
URL=$(aws cloudformation describe-stacks --stack-name "$PREFIX-skala" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='SiteUrl'].OutputValue" --output text | tr -d '\r')
exp () { aws cloudformation list-exports --region "$REGION" --query "Exports[?Name=='$PREFIX-$1'].Value" --output text | tr -d '\r'; }

overvaka () {   # overvaka <minuter>
  for i in $(seq 1 $(( $1 * 6 ))); do
    KOD=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "$URL/wp-login.php")
    VER=$(curl -s -m 5 "$URL/version.html" | cut -c1-60)
    ANTAL=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --region "$REGION" \
      --query "length(AutoScalingGroups[0].Instances[?LifecycleState=='InService'])" --output text | tr -d '\r')
    printf "%s  wp-login %s  i drift %s  |  %s\n" "$(date +%H:%M:%S)" "$KOD" "$ANTAL" "${VER:-INGET SVAR}"
    sleep 10
  done
}

case "$1" in
  server)
    ID=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --region "$REGION" \
      --query "AutoScalingGroups[0].Instances[?LifecycleState=='InService']|[0].InstanceId" --output text | tr -d '\r')
    echo "$(date +%H:%M:%S)  Avslutar $ID"
    aws ec2 terminate-instances --instance-ids "$ID" --region "$REGION" --query "TerminatingInstances[0].CurrentState.Name" --output text
    overvaka 12
    aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" --region "$REGION" --max-items 3 \
      --query "Activities[].[StartTime,StatusCode,Description]" --output table ;;
  zon)
    A=$(exp PublicSubnetAId); B=$(exp PublicSubnetBId)
    echo "$(date +%H:%M:%S)  Zon a 'faller bort': gruppen far bara anvanda subnatet i zon b"
    aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --vpc-zone-identifier "$B" --region "$REGION"
    overvaka 10
    aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --region "$REGION" \
      --query "AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState]" --output table
    echo "$(date +%H:%M:%S)  Zon a tillbaka"
    aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --vpc-zone-identifier "$A,$B" --region "$REGION"
    overvaka 3 ;;
  databas)
    aws rds describe-db-instances --db-instance-identifier "$PREFIX-db" --region "$REGION" \
      --query "DBInstances[0].[MultiAZ,AvailabilityZone,SecondaryAvailabilityZone]" --output table
    echo "$(date +%H:%M:%S)  Failover: standby i andra zonen tar over"
    aws rds reboot-db-instance --db-instance-identifier "$PREFIX-db" --force-failover --region "$REGION" \
      --query "DBInstance.DBInstanceStatus" --output text || exit 1
    overvaka 6
    aws rds describe-db-instances --db-instance-identifier "$PREFIX-db" --region "$REGION" \
      --query "DBInstances[0].[MultiAZ,AvailabilityZone,SecondaryAvailabilityZone]" --output table ;;
  *) echo "Anvandning: bash V49/testa-robusthet.sh <server|zon|databas>"; exit 1 ;;
esac
