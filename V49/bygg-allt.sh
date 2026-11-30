#!/bin/bash
# bygg-allt.sh - Bygger Nordviks hyresgastportal fran repot:
#   konto -> backup -> natverk -> data -> webb -> skala -> overvakning
# Konto- och backupstacken skapas forsta gangen och finns sedan kvar mellan rivningarna.
# Kor i Git Bash eller CloudShell:
#   bash V49/bygg-allt.sh $(curl -s https://checkip.amazonaws.com) din@epost.se
# Argument:
#   1  din publika IP (blir AdminCidr /32). I drift: andring.sh natverk AdminCidr=198.51.100.0/24
#   2  e-post for larm och budget (Nordviks driftmejl i drift). Ligger inte i repot.
#   3  valfritt: prod (standard, Multi-AZ och 30 dagars RDS-backup) eller test (Free plan)

MYIP="$(echo "$1" | tr -d '[:space:]')"
EMAIL="$2"
ENV="${3:-prod}"
REGION="eu-north-1"
GLOBAL_REGION="us-east-1"   # kontostacken: IAM och Budgets ar globala, och AWS::Budgets::Budget finns bara dar
PREFIX="nordvik"

DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR" || exit 1

if [ -z "$MYIP" ] || [ -z "$EMAIL" ]; then
  echo "FEL: ange din publika IP och e-postadress, t.ex.:"
  echo "  bash V49/bygg-allt.sh \$(curl -s https://checkip.amazonaws.com) din@epost.se"
  exit 1
fi
echo "AdminCidr: $MYIP/32   Larm och budget till: $EMAIL   Miljo: $ENV   Region: $REGION"

echo "=== Validerar mallarna ==="
for t in nordvik-konto nordvik-backup nordvik-natverk nordvik-data nordvik-webb nordvik-skala nordvik-overvakning; do
  R="$REGION"; [ "$t" = "nordvik-konto" ] && R="$GLOBAL_REGION"
  aws cloudformation validate-template --template-body "file://$t.yaml" --region "$R" >/dev/null \
    && echo "OK  $t.yaml" || { echo "FEL i $t.yaml"; exit 1; }
done

deploy () {
  echo ""
  echo "=== $PREFIX-$1 ==="
  R="$REGION"; [ "$1" = "konto" ] && R="$GLOBAL_REGION"
  aws cloudformation deploy --region "$R" --stack-name "$PREFIX-$1" --template-file "$PREFIX-$1.yaml" \
    --no-fail-on-empty-changeset --tags Projekt=nordvik-portal "${@:2}" \
    || { echo "FEL: $PREFIX-$1 misslyckades. Se Events i CloudFormation-konsolen."; exit 1; }
}

deploy konto       --parameter-overrides Prefix="$PREFIX" BudgetEmail="$EMAIL" --capabilities CAPABILITY_NAMED_IAM
deploy backup      --parameter-overrides Prefix="$PREFIX"
deploy natverk     --parameter-overrides Prefix="$PREFIX" AdminCidr="$MYIP/32" --capabilities CAPABILITY_NAMED_IAM
echo "Databasen skapas, med Multi-AZ tar det 15-25 minuter."
deploy data        --parameter-overrides Prefix="$PREFIX" Environment="$ENV"
deploy webb        --parameter-overrides Prefix="$PREFIX" --capabilities CAPABILITY_NAMED_IAM
echo "Skalstacken vantar tills bada servrarna har installerat WordPress, 5-10 minuter."
deploy skala       --parameter-overrides Prefix="$PREFIX"
deploy overvakning --parameter-overrides Prefix="$PREFIX" AlarmEmail="$EMAIL" --capabilities CAPABILITY_IAM

echo ""
echo "=== Klar ==="
aws cloudformation describe-stacks --stack-name "$PREFIX-skala" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='SiteUrl'].[OutputKey,OutputValue]" --output table
aws cloudformation describe-stacks --stack-name "$PREFIX-webb" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='BastionPublicIp'].[OutputKey,OutputValue]" --output table
echo "WordPress ar installerat. Admin-inloggningen finns i Secrets Manager: $PREFIX-wp-admin"
echo ""
echo "Nasta steg:"
echo "  1. Bekrafta prenumerationen i mailet fran 'Nordvik driftlarm', annars kommer inga larm fram."
echo "  2. Ta forsta backupen direkt:   bash V49/backup-nu.sh"
echo "     (larmet $PREFIX-backup star i ALARM tills forsta backupen ar gjord)"
echo "  3. Samla bevisen:               bash V49/verifiera.sh"
