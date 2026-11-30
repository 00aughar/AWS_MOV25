#!/bin/bash
# andring.sh - Visar vad en andring kommer att gora innan den kors (change set).
# Anvandning:  bash V49/andring.sh <konto|backup|natverk|data|webb|skala|overvakning> [Param=Varde ...]
# Exempel, driftsattning fran kontorsnatet:
#              bash V49/andring.sh natverk AdminCidr=198.51.100.0/24
# Parametrar som inte anges behaller sitt nuvarande varde.

STACK_DEL="$1"; shift
REGION="eu-north-1"
PREFIX="nordvik"
STACK="$PREFIX-$STACK_DEL"
TEMPLATE="$PREFIX-$STACK_DEL.yaml"
CHANGESET="andring-$(date +%Y%m%d-%H%M%S)"
[ "$STACK_DEL" = "konto" ] && REGION="us-east-1"   # kontostacken ligger i us-east-1 (globala tjanster)

DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR" || exit 1
[ -f "$TEMPLATE" ] || { echo "Anvandning: bash V49/andring.sh <konto|backup|natverk|data|webb|skala|overvakning> [Param=Varde ...]"; exit 1; }

PARAMS=""
for p in "Prefix=$PREFIX" "$@"; do
  PARAMS="$PARAMS ParameterKey=${p%%=*},ParameterValue=${p#*=}"
done
for key in $(aws cloudformation describe-stacks --stack-name "$STACK" --region "$REGION" \
    --query "Stacks[0].Parameters[].ParameterKey" --output text | tr -d '\r'); do
  case " $PARAMS " in *"ParameterKey=$key,"*) ;; *) PARAMS="$PARAMS ParameterKey=$key,UsePreviousValue=true";; esac
done

echo "=== Skapar change set $CHANGESET for $STACK ==="
aws cloudformation create-change-set --stack-name "$STACK" --change-set-name "$CHANGESET" \
  --template-body "file://$TEMPLATE" --parameters $PARAMS --capabilities CAPABILITY_NAMED_IAM \
  --region "$REGION" >/dev/null || exit 1
aws cloudformation wait change-set-create-complete --stack-name "$STACK" --change-set-name "$CHANGESET" --region "$REGION" 2>/dev/null

echo ""
echo "=== Planerade andringar ==="
aws cloudformation describe-change-set --stack-name "$STACK" --change-set-name "$CHANGESET" --region "$REGION" \
  --query "Changes[].ResourceChange.[Action,LogicalResourceId,ResourceType,Replacement]" --output table
STATUS=$(aws cloudformation describe-change-set --stack-name "$STACK" --change-set-name "$CHANGESET" --region "$REGION" \
  --query "StatusReason" --output text | tr -d '\r')
[ "$STATUS" != "None" ] && echo "$STATUS"

read -p "Kor andringen? (j/n) " SVAR
if [ "$SVAR" = "j" ]; then
  aws cloudformation execute-change-set --stack-name "$STACK" --change-set-name "$CHANGESET" --region "$REGION"
  aws cloudformation wait stack-update-complete --stack-name "$STACK" --region "$REGION" && echo "Klar: $STACK uppdaterad."
else
  aws cloudformation delete-change-set --stack-name "$STACK" --change-set-name "$CHANGESET" --region "$REGION"
  echo "Avbruten, inget andrades."
fi
