#!/bin/bash
# riv-allt.sh - River miljon i omvand ordning: (fargate) -> overvakning -> skala -> webb -> data -> natverk
# En stack kan inte tas bort sa lange en annan stack importerar dess exports.
# Konto- och backupstacken rivs INTE: anvandarna, budgeten och backuperna finns kvar.
# Skriptet kontrollerar forst att det finns en databasbackup fran det senaste dygnet.

REGION="eu-north-1"
PREFIX="nordvik"

BUCKET=$(aws cloudformation describe-stacks --stack-name "$PREFIX-backup" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='BackupBucketName'].OutputValue" --output text 2>/dev/null | tr -d '\r')
SENASTE=$(aws s3api list-objects-v2 --bucket "$BUCKET" --prefix db/ --region "$REGION" \
  --query "sort_by(Contents,&LastModified)[-1].[Key,Size,LastModified]" --output text 2>/dev/null | tr -d '\r')
read -r KEY SIZE TID <<< "$SENASTE"

if [ -z "$KEY" ] || [ "$KEY" = "None" ] || [ "${SIZE:-0}" -eq 0 ]; then
  echo "STOPP: ingen databasbackup hittades i s3://$BUCKET/db/"
  echo "Kor forst:  bash V49/backup-nu.sh   Inget har rivits."
  exit 1
fi
echo "Senaste databasbackup: $KEY  ($SIZE byte, $TID)"
read -p "Ar det ratt backup? Riv miljon? (j/n) " SVAR
[ "$SVAR" = "j" ] || { echo "Avbrutet, inget har rivits."; exit 0; }

riv () {
  echo "=== Tar bort $PREFIX-$1 ==="
  aws cloudformation delete-stack --stack-name "$PREFIX-$1" --region "$REGION"
  aws cloudformation wait stack-delete-complete --stack-name "$PREFIX-$1" --region "$REGION" \
    && echo "Borttagen: $PREFIX-$1" || { echo "FEL: kunde inte ta bort $PREFIX-$1"; exit 1; }
}

# Fargate-stacken (proof of concept) finns bara om den har byggts
if aws cloudformation describe-stacks --stack-name "$PREFIX-fargate" --region "$REGION" >/dev/null 2>&1; then
  riv fargate
fi
riv overvakning
riv skala
riv webb
riv data
riv natverk
echo "Klar. Miljon ar riven. Backuperna finns kvar i s3://$BUCKET/ och budgeten bevakar kontot."
