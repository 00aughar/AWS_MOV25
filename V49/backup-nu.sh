#!/bin/bash
# backup-nu.sh - Tar en backup direkt i stallet for att vanta pa natten (cron kl 02:15 UTC).
# Kor i Git Bash pa din dator:  bash V49/backup-nu.sh
# Skriptet loggar in pa en webbserver via bastion och kor nordvik-backup.sh --force.
# Resultatet hamnar i S3, i loggen /nordvik/backup och som matvardet Nordvik/Backup BackupOk.

DIR="$(cd "$(dirname "$0")" && pwd)"
REGION="eu-north-1"
PREFIX="nordvik"
IP_FORSTA=$(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=tag:Name,Values=$PREFIX-web" "Name=instance-state-name,Values=running" \
  --query "sort_by(Reservations[].Instances[],&InstanceId)[0].PrivateIpAddress" --output text | tr -d '\r')
echo "Tar backup fran webbservern $IP_FORSTA..."
bash "$DIR/anslut.sh" alla "[ \"\$(hostname -I | awk '{print \$1}')\" = \"$IP_FORSTA\" ] && sudo bash -c '/usr/local/bin/nordvik-backup.sh --force 2>&1 | tee -a /var/log/nordvik-backup.log' || echo 'Hoppar over denna server'"

BUCKET=$(aws cloudformation describe-stacks --stack-name "$PREFIX-backup" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='BackupBucketName'].OutputValue" --output text | tr -d '\r')
echo ""
echo "=== Databasdumpar i s3://$BUCKET/db/ ==="
aws s3 ls "s3://$BUCKET/db/" --region "$REGION" | tail -5
echo "=== Filspegeln ==="
aws s3 ls "s3://$BUCKET/files/" --recursive --summarize --region "$REGION" | tail -2
