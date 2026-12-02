#!/bin/bash
# aterstall.sh - Aterstaller portalen fran backupen i S3 till en nybyggd miljo.
# Visar att backuperna gar att anvanda: databasen och de uppladdade filerna kommer tillbaka.
# Kor i Git Bash pa din dator, efter bygg-allt.sh:
#   bash V49/aterstall.sh                 (senaste dumpen)
#   bash V49/aterstall.sh <filnamn>       (en viss dump, t.ex. nordvik-db-20261130-102704.sql.gz)
# Skriptet loggar in pa en webbserver via bastion och kor aterstallningen dar, med serverns
# IAM-roll. Inga nycklar eller losenord skickas fran din dator.

REGION="eu-north-1"
PREFIX="nordvik"
KEY="${KEY:-$HOME/.ssh/aws_webserver.pem}"
DUMP="$1"
[ -f "$KEY" ] || { echo "FEL: hittar inte nyckeln $KEY. Ange KEY=<sokvag>"; exit 1; }

out () { aws cloudformation describe-stacks --stack-name "$PREFIX-$1" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text | tr -d '\r'; }
BUCKET=$(out backup BackupBucketName)
DBHOST=$(out data DbEndpoint)
DBSECRET=$(out data DbSecretArn)
ADMINSECRET=$(out data WpAdminSecretArn)
SITE=$(out skala SiteUrl)
BASTION=$(out webb BastionPublicIp)
WEBB=$(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=tag:Name,Values=$PREFIX-web" "Name=instance-state-name,Values=running" \
  --query "sort_by(Reservations[].Instances[],&InstanceId)[0].PrivateIpAddress" --output text | tr -d '\r')

echo "Aterstaller fran s3://$BUCKET till $SITE via webbservern $WEBB"
ssh -i "$KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 \
  -o ProxyCommand="ssh -i $KEY -o StrictHostKeyChecking=accept-new -W %h:%p ec2-user@$BASTION" \
  "ec2-user@$WEBB" \
  "sudo REGION=$REGION BUCKET=$BUCKET DBHOST=$DBHOST DBSECRET=$DBSECRET ADMINSECRET=$ADMINSECRET SITE=$SITE DUMP=$DUMP bash -s" <<'FJARR'
set -e -o pipefail
export HOME=/root
logg () { echo "$(date -u +%H:%M:%S)  $*"; }
falt () { python3 -c "import sys, json; print(json.load(sys.stdin)['$1'])"; }
cd /var/www/html

# 1. Valj dump: angiven eller den senaste i db/
[ -n "$DUMP" ] || DUMP=$(aws s3 ls "s3://$BUCKET/db/" --region "$REGION" | sort | tail -1 | awk '{print $4}')
logg "Dump: s3://$BUCKET/db/$DUMP"
aws s3 cp "s3://$BUCKET/db/$DUMP" /tmp/aterstall.sql.gz --region "$REGION" --only-show-errors

# 2. Las in databasen over TLS, med inloggningen fran Secrets Manager
S=$(aws secretsmanager get-secret-value --secret-id "$DBSECRET" --region "$REGION" --query SecretString --output text)
U=$(echo "$S" | falt username)
export MYSQL_PWD=$(echo "$S" | falt password)
logg "Innan: $(wp post list --post_type=post --format=count --allow-root) inlagg"
gunzip -c /tmp/aterstall.sql.gz | mysql -h "$DBHOST" -u "$U" --ssl wordpress
rm -f /tmp/aterstall.sql.gz
logg "Databasen inlast"

# 3. Den gamla miljon hade en annan ALB-adress. Byt den i innehallet, t.ex. bildlankar.
GAMMAL=$(mysql -h "$DBHOST" -u "$U" --ssl -N -e "SELECT option_value FROM wp_options WHERE option_name='home'" wordpress)
unset MYSQL_PWD
if [ -n "$GAMMAL" ] && [ "$GAMMAL" != "$SITE" ]; then
  logg "Byter $GAMMAL -> $SITE"
  wp search-replace "$GAMMAL" "$SITE" --all-tables --report-changed-only --allow-root
fi

# 4. Administratoren far den nya miljons losenord fran Secrets Manager
A=$(aws secretsmanager get-secret-value --secret-id "$ADMINSECRET" --region "$REGION" --query SecretString --output text)
wp user update "$(echo "$A" | falt username)" --user_pass="$(echo "$A" | falt password)" --allow-root --skip-email >/dev/null
logg "Administratorens losenord satt fran Secrets Manager"

# 5. Filerna fran filspegeln tillbaka till EFS
aws s3 sync "s3://$BUCKET/files/uploads/" /var/www/html/wp-content/uploads/ --region "$REGION" --only-show-errors
chown -R apache:apache /var/www/html/wp-content/uploads
logg "Filer aterstallda: $(find /var/www/html/wp-content/uploads -type f | wc -l) st"

# 6. Resultat
logg "Efter: $(wp post list --post_type=post --format=count --allow-root) inlagg"
wp post list --post_type=post --fields=ID,post_title,post_date --allow-root
FJARR

echo ""
echo "Klart. Oppna $SITE i webblasaren, inlagget och bilden ska synas igen."
