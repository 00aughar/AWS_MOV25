#!/bin/bash
# verifiera.sh - Samlar bevis som text for varje delmoment, for dokumentationen.
# Kor i Git Bash eller CloudShell:
#   bash V49/verifiera.sh          (alla delmoment)
#   bash V49/verifiera.sh 2        (bara delmoment 2, IAM)
# Utdatan sparas aven i V49/bevis/verifiera-<datum>.txt.
# Konto-ID och e-postadresser maskeras automatiskt.

export MSYS_NO_PATHCONV=1                     # Git Bash ska inte gora om /nordvik/... till Windows-sokvagar
export AWS_PAGER=""
REGION="eu-north-1"
PREFIX="nordvik"
VAL="${1:-alla}"
DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$DIR/bevis"
FIL="$DIR/bevis/verifiera-$(date +%Y%m%d-%H%M).txt"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r')

out () { aws cloudformation describe-stacks --stack-name "$PREFIX-$1" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text 2>/dev/null | tr -d '\r'; }
rubrik () { echo ""; echo "=================================================================="; echo "$*"; echo "=================================================================="; }
del () { echo ""; echo "--- $*"; }

# Simulerar en IAM-princip med MFA och Stockholm som region, som en riktig inloggning
sim () {   # sim <arn> <action> <resurs> [mfa=true] [region=eu-north-1]
  local R
  R=$(aws iam simulate-principal-policy --policy-source-arn "$1" --action-names "$2" --resource-arns "$3" \
    --context-entries "ContextKeyName=aws:MultiFactorAuthPresent,ContextKeyValues=${4:-true},ContextKeyType=boolean" \
                      "ContextKeyName=aws:RequestedRegion,ContextKeyValues=${5:-$REGION},ContextKeyType=string" \
    --query "EvaluationResults[0].EvalDecision" --output text 2>&1 | tr -d '\r')
  printf "  %-34s %-46s MFA=%-5s %-12s -> %s\n" "$2" "$(basename "$3")" "${4:-true}" "${5:-$REGION}" "$R"
}

dm1 () {
  rubrik "DELMOMENT 1 - COMPUTE: identiska servrar fran en launch template"
  del "Launch template, senaste version"
  aws ec2 describe-launch-template-versions --launch-template-name "$PREFIX-web-lt" --versions '$Latest' --region "$REGION" \
    --query "LaunchTemplateVersions[].{Version:VersionNumber,AMI:LaunchTemplateData.ImageId,Typ:LaunchTemplateData.InstanceType,IMDSv2:LaunchTemplateData.MetadataOptions.HttpTokens,Roll:LaunchTemplateData.IamInstanceProfile.Arn}" --output table
  del "Servrarna i gruppen, alla fran samma template"
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$PREFIX-web-asg" --region "$REGION" \
    --query "AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus,LaunchTemplate.Version]" --output table
  del "Portalen via lastbalanseraren (version, server och zon)"
  URL=$(out skala SiteUrl)
  echo "URL: $URL"
  for i in 1 2 3 4 5 6; do
    echo "  $(curl -s -m 5 -o /dev/null -w '%{http_code}' "$URL/wp-login.php")  $(curl -s -m 5 "$URL/version.html")"
  done
}

dm2 () {
  rubrik "DELMOMENT 2 - IAM: least privilege for manniskor och tjanster"
  for G in "$PREFIX-it-drift" "$PREFIX-konsult-las"; do
    del "Grupp $G: policyer och anvandare"
    aws iam list-attached-group-policies --group-name "$G" --query "AttachedPolicies[].PolicyName" --output table
    aws iam list-group-policies --group-name "$G" --query "PolicyNames" --output table
    aws iam get-group --group-name "$G" --query "Users[].UserName" --output table
  done
  del "Inga atkomstnycklar pa anvandarna"
  for U in $PREFIX-drift-1 $PREFIX-drift-2 $PREFIX-drift-3 $PREFIX-konsult; do
    echo "  $U: $(aws iam list-access-keys --user-name "$U" --query 'length(AccessKeyMetadata)' --output text | tr -d '\r') nycklar"
  done
  del "Roller for tjansterna"
  aws iam list-roles --query "Roles[?starts_with(RoleName,'$PREFIX')].[RoleName,Description]" --output table
  aws iam list-attached-role-policies --role-name "$PREFIX-web-role" --query "AttachedPolicies[].PolicyName" --output table
  aws iam list-role-policies --role-name "$PREFIX-web-role" --query "PolicyNames" --output table
  del "Webbservrarna har rollen via instance profile, inga nycklar lagrade pa servrarna"
  aws ec2 describe-instances --region "$REGION" --filters "Name=tag:Name,Values=$PREFIX-web" "Name=instance-state-name,Values=running" \
    --query "Reservations[].Instances[].[InstanceId,IamInstanceProfile.Arn]" --output table

  BUCKET=$(out backup BackupBucketName)
  B="arn:aws:s3:::$BUCKET"
  WEBROLE="arn:aws:iam::$ACCOUNT:role/$PREFIX-web-role"
  KONSULT="arn:aws:iam::$ACCOUNT:user/$PREFIX-konsult"
  DRIFT="arn:aws:iam::$ACCOUNT:user/$PREFIX-drift-1"
  DBSECRET=$(out data DbSecretArn)
  del "Simulering: webbserverns roll (backup utan att radera)"
  sim "$WEBROLE" s3:PutObject "$B/db/test.sql.gz"
  sim "$WEBROLE" s3:GetObject "$B/files/uploads/test.pdf"
  sim "$WEBROLE" s3:DeleteObject "$B/db/test.sql.gz"
  sim "$WEBROLE" s3:PutLifecycleConfiguration "$B"
  sim "$WEBROLE" secretsmanager:GetSecretValue "$DBSECRET"
  sim "$WEBROLE" ec2:TerminateInstances "*"
  del "Simulering: extern konsult (bara lasa, inte data eller hemligheter)"
  sim "$KONSULT" ec2:DescribeInstances "*"
  sim "$KONSULT" cloudwatch:DescribeAlarms "*"
  sim "$KONSULT" logs:FilterLogEvents "arn:aws:logs:$REGION:$ACCOUNT:log-group:/$PREFIX/httpd/access"
  sim "$KONSULT" ec2:TerminateInstances "*"
  sim "$KONSULT" s3:GetObject "$B/db/test.sql.gz"
  sim "$KONSULT" secretsmanager:GetSecretValue "$DBSECRET"
  sim "$KONSULT" ec2:DescribeInstances "*" false
  del "Simulering: IT-drift (allt i Stockholm med MFA, inget utanfor Sverige)"
  sim "$DRIFT" ec2:RunInstances "*"
  sim "$DRIFT" ec2:RunInstances "*" true eu-west-1
  sim "$DRIFT" s3:CreateBucket "*" true us-east-1
  sim "$DRIFT" ec2:RunInstances "*" false
}

dm3 () {
  rubrik "DELMOMENT 3 - NATVERK OCH SAKERHET: defense in depth"
  VPC=$(aws ec2 describe-vpcs --region "$REGION" --filters "Name=tag:Name,Values=$PREFIX-vpc" --query "Vpcs[0].VpcId" --output text | tr -d '\r')
  del "Subnat per zon"
  aws ec2 describe-subnets --region "$REGION" --filters "Name=vpc-id,Values=$VPC" \
    --query "sort_by(Subnets,&CidrBlock)[].[Tags[?Key=='Name']|[0].Value,CidrBlock,AvailabilityZone,MapPublicIpOnLaunch]" --output table
  del "Routing: de privata subnaten har ingen vag till internet"
  aws ec2 describe-route-tables --region "$REGION" --filters "Name=vpc-id,Values=$VPC" \
    --query "RouteTables[].{Tabell:Tags[?Key=='Name']|[0].Value,Rutter:join(' | ',Routes[].join(' -> ',[DestinationCidrBlock||DestinationPrefixListId,GatewayId]))}" --output table
  del "Security groups: regler med grupp som kalla (sg-id ersatt med namn)"
  MAP=$(aws ec2 describe-security-groups --region "$REGION" --filters "Name=vpc-id,Values=$VPC" \
    --query "SecurityGroups[].[GroupId,Tags[?Key=='Name']|[0].Value]" --output text | tr -d '\r' | awk '$2!="None"{printf "s/%s/%s/g;", $1, $2}')
  aws ec2 describe-security-group-rules --region "$REGION" --filters "Name=group-id,Values=$(aws ec2 describe-security-groups --region "$REGION" \
      --filters "Name=vpc-id,Values=$VPC" "Name=tag:Name,Values=$PREFIX-*" --query "SecurityGroups[].GroupId" --output text | tr -d '\r' | tr '\t' ',')" \
    --query "sort_by(SecurityGroupRules,&GroupId)[].[GroupId,IsEgress,IpProtocol,FromPort,ToPort,CidrIpv4||ReferencedGroupInfo.GroupId,Description]" --output table | sed "$MAP"
  del "NACL: tillatna regler per subnattyp"
  for N in public private; do
    echo "  $PREFIX-$N-nacl"
    aws ec2 describe-network-acls --region "$REGION" --filters "Name=tag:Name,Values=$PREFIX-$N-nacl" \
      --query "NetworkAcls[0].Entries[?RuleNumber<\`32767\`]|sort_by(@,&RuleNumber)[].[Egress,RuleNumber,RuleAction,Protocol,CidrBlock,PortRange.From,PortRange.To]" --output table
  done
  del "Databasen: ingen publik adress"
  aws rds describe-db-instances --db-instance-identifier "$PREFIX-db" --region "$REGION" \
    --query "DBInstances[0].{Publik:PubliclyAccessible,Endpoint:Endpoint.Address,Subnatgrupp:DBSubnetGroup.DBSubnetGroupName}" --output table
  DBHOST=$(aws rds describe-db-instances --db-instance-identifier "$PREFIX-db" --region "$REGION" --query "DBInstances[0].Endpoint.Address" --output text | tr -d '\r')
  echo "Forsok att na databasen fran internet (ska misslyckas):"
  curl -sv -m 5 "telnet://$DBHOST:3306" 2>&1 </dev/null | grep -E "Trying|timed out|Failed|refused" | head -3
  del "Flow logs for nekad trafik och S3-endpoint"
  aws ec2 describe-flow-logs --region "$REGION" --filter "Name=resource-id,Values=$VPC" \
    --query "FlowLogs[].[FlowLogStatus,TrafficType,LogGroupName]" --output table
  aws ec2 describe-vpc-endpoints --region "$REGION" --filters "Name=vpc-id,Values=$VPC" \
    --query "VpcEndpoints[].[ServiceName,VpcEndpointType,State]" --output table
}

dm4 () {
  rubrik "DELMOMENT 4 - STORAGE OCH DATABAS: data utanfor servrarna, backup i S3"
  del "RDS"
  aws rds describe-db-instances --db-instance-identifier "$PREFIX-db" --region "$REGION" \
    --query "DBInstances[0].{Motor:join(' ',[Engine,EngineVersion]),Klass:DBInstanceClass,MultiAZ:MultiAZ,Zon:AvailabilityZone,Standby:SecondaryAvailabilityZone,Krypterad:StorageEncrypted,GB:AllocatedStorage,MaxGB:MaxAllocatedStorage,BackupDagar:BackupRetentionPeriod}" --output table
  del "EFS"
  aws efs describe-file-systems --region "$REGION" --query "FileSystems[?Name=='$PREFIX-efs'].{Id:FileSystemId,Krypterad:Encrypted,Lage:ThroughputMode,Byte:SizeInBytes.Value}" --output table
  EFS=$(out data EfsId)
  aws efs describe-mount-targets --file-system-id "$EFS" --region "$REGION" --query "MountTargets[].[AvailabilityZoneName,SubnetId,LifeCycleState]" --output table
  aws efs describe-lifecycle-configuration --file-system-id "$EFS" --region "$REGION" --output table
  BUCKET=$(out backup BackupBucketName)
  del "Backup-bucketen s3://$BUCKET"
  aws s3api get-bucket-versioning --bucket "$BUCKET" --output table
  aws s3api get-public-access-block --bucket "$BUCKET" --output table
  aws s3api get-bucket-lifecycle-configuration --bucket "$BUCKET" \
    --query "Rules[].[ID,Filter.Prefix||Prefix,Expiration.Days,NoncurrentVersionExpiration.NoncurrentDays]" --output table
  del "Senaste databasdumparna"
  aws s3api list-objects-v2 --bucket "$BUCKET" --prefix db/ --query "reverse(sort_by(Contents,&LastModified))[:5].[Key,Size,LastModified]" --output table
  del "Filspegeln"
  aws s3 ls "s3://$BUCKET/files/" --recursive --summarize | tail -2
}

dm5 () {
  rubrik "DELMOMENT 5 - IAC: hela miljon som CloudFormation-stackar"
  aws cloudformation describe-stacks --region "$REGION" \
    --query "Stacks[?starts_with(StackName,'$PREFIX-')].[StackName,StackStatus,LastUpdatedTime||CreationTime]" --output table
  aws cloudformation describe-stacks --stack-name "$PREFIX-konto" --region us-east-1 \
    --query "Stacks[0].[StackName,StackStatus,'us-east-1 (IAM och budget, globala)']" --output table
  echo "Exports mellan stackarna: $(aws cloudformation list-exports --region "$REGION" --query "length(Exports[?starts_with(Name,'$PREFIX-')])" --output text | tr -d '\r')"
  del "Parametrar i natverksstacken (AdminCidr styr administrativ atkomst)"
  aws cloudformation describe-stacks --stack-name "$PREFIX-natverk" --region "$REGION" \
    --query "Stacks[0].Parameters[].[ParameterKey,ParameterValue]" --output table
  if git -C "$DIR" rev-parse >/dev/null 2>&1; then
    del "Senaste commits"
    git -C "$DIR" log --oneline -5
  fi
}

dm6 () {
  rubrik "DELMOMENT 6 - SKALBARHET OCH TILLGANGLIGHET"
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$PREFIX-web-asg" --region "$REGION" \
    --query "AutoScalingGroups[0].{Min:MinSize,Max:MaxSize,Desired:DesiredCapacity,Zoner:join(', ',AvailabilityZones),Halsokontroll:HealthCheckType,Grace:HealthCheckGracePeriod}" --output table
  del "Target tracking"
  aws autoscaling describe-policies --auto-scaling-group-name "$PREFIX-web-asg" --region "$REGION" \
    --query "ScalingPolicies[].[PolicyName,PolicyType,TargetTrackingConfiguration.PredefinedMetricSpecification.PredefinedMetricType,TargetTrackingConfiguration.TargetValue]" --output table
  del "Schemalagd skalning infor manadsskiftet"
  aws autoscaling describe-scheduled-actions --auto-scaling-group-name "$PREFIX-web-asg" --region "$REGION" \
    --query "ScheduledUpdateGroupActions[].[ScheduledActionName,Recurrence,TimeZone,MinSize,StartTime]" --output table
  del "Mal i target groupen"
  TG=$(aws elbv2 describe-target-groups --names "$PREFIX-web-tg" --region "$REGION" --query "TargetGroups[0].TargetGroupArn" --output text | tr -d '\r')
  aws elbv2 describe-target-health --target-group-arn "$TG" --region "$REGION" \
    --query "TargetHealthDescriptions[].[Target.Id,Target.AvailabilityZone,TargetHealth.State]" --output table
  del "Lastbalanserarens zoner"
  aws elbv2 describe-load-balancers --names "$PREFIX-alb" --region "$REGION" \
    --query "LoadBalancers[0].AvailabilityZones[].[ZoneName,SubnetId]" --output table
}

dm7 () {
  rubrik "DELMOMENT 7 - CENTRAL MONITORERING"
  del "Larm"
  aws cloudwatch describe-alarms --alarm-name-prefix "$PREFIX-" --region "$REGION" \
    --query "MetricAlarms[].[AlarmName,StateValue,MetricName,Statistic,ComparisonOperator,Threshold]" --output table
  del "Prenumeration pa driftlarmen (ska vara bekraftad)"
  TOPIC=$(aws sns list-topics --region "$REGION" --query "Topics[?ends_with(TopicArn,':$PREFIX-driftlarm')].TopicArn" --output text | tr -d '\r')
  aws sns list-subscriptions-by-topic --topic-arn "$TOPIC" --region "$REGION" --query "Subscriptions[].[Protocol,Endpoint,SubscriptionArn]" --output table
  del "Matvarden fran CloudWatch-agenten for hela gruppen"
  aws cloudwatch list-metrics --namespace CWAgent --region "$REGION" --recently-active PT3H \
    --dimensions Name=AutoScalingGroupName,Value="$PREFIX-web-asg" \
    --query "Metrics[?length(Dimensions)==\`1\`].[MetricName,Dimensions[0].Value]" --output table
  del "Log groups med lagringstid"
  aws logs describe-log-groups --region "$REGION" \
    --query "logGroups[?contains(logGroupName,'$PREFIX')].[logGroupName,retentionInDays,storedBytes]" --output table
  del "Log streams i access-loggen, en per server"
  aws logs describe-log-streams --log-group-name "/$PREFIX/httpd/access" --region "$REGION" \
    --order-by LastEventTime --descending --max-items 6 --query "logStreams[].[logStreamName]" --output table
  del "Sajtkollen (Lambda), kord nu"
  aws lambda invoke --function-name "$PREFIX-sajtkoll" --region "$REGION" "$DIR/bevis/sajtkoll.json" >/dev/null && cat "$DIR/bevis/sajtkoll.json"; echo ""
  del "Budget"
  aws budgets describe-budgets --account-id "$ACCOUNT" --region "$REGION" \
    --query "Budgets[?starts_with(BudgetName,'$PREFIX')].[BudgetName,BudgetLimit.Amount,BudgetLimit.Unit,TimeUnit,CalculatedSpend.ActualSpend.Amount]" --output table
  aws budgets describe-notifications-for-budget --account-id "$ACCOUNT" --budget-name "$PREFIX-manadsbudget" --region "$REGION" \
    --query "Notifications[].[NotificationType,ComparisonOperator,Threshold,ThresholdType]" --output table
}

main () {
  echo "Nordvik Fastigheter AB - verifiering $(date '+%Y-%m-%d %H:%M')  region $REGION"
  case "$VAL" in
    1) dm1;; 2) dm2;; 3) dm3;; 4) dm4;; 5) dm5;; 6) dm6;; 7) dm7;;
    *) dm1; dm2; dm3; dm4; dm5; dm6; dm7;;
  esac
}

main 2>&1 | sed -e "s/$ACCOUNT/xxxxxxxxxxxx/g" \
  -e 's/[A-Za-z0-9._%+-]\{1,\}@[A-Za-z0-9.-]\{1,\}\.[A-Za-z]\{2,\}/<e-post>/g' | tee "$FIL"
echo ""
echo "Sparat i $FIL"
