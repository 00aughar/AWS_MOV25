#!/bin/bash
# testa-radera.sh - Visar i praktiken att webbservrarna inte kan radera backuper.
# Kor i Git Bash:  bash V49/testa-radera.sh
# Fran en webbserver, med serverns IAM-roll: forst en lasning (ska fungera), sedan en
# radering av den aldsta dumpen (ska nekas med AccessDenied).

DIR="$(cd "$(dirname "$0")" && pwd)"
REGION="eu-north-1"
BUCKET=$(aws cloudformation describe-stacks --stack-name nordvik-backup --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='BackupBucketName'].OutputValue" --output text | tr -d '\r')
AELDST=$(aws s3 ls "s3://$BUCKET/db/" --region "$REGION" | sort | head -1 | awk '{print $4}')
echo "Bucket: $BUCKET   Testfil: db/$AELDST"
bash "$DIR/anslut.sh" alla "echo '--- Lasa (ska fungera):'; aws s3 cp s3://$BUCKET/db/$AELDST /tmp/test.gz --region $REGION && ls -l /tmp/test.gz && rm /tmp/test.gz; echo '--- Radera (ska nekas):'; aws s3 rm s3://$BUCKET/db/$AELDST --region $REGION; echo \"Slutkod: \$?\"; echo '--- Nycklar pa servern (ska saknas):'; ls ~/.aws/credentials /root/.aws/credentials 2>&1 | head -2; env | grep -c AWS_SECRET_ACCESS_KEY"
echo ""
echo "=== Filen finns kvar i S3 ==="
aws s3 ls "s3://$BUCKET/db/$AELDST" --region "$REGION"
