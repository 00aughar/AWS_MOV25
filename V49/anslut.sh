#!/bin/bash
# anslut.sh - SSH till webbservrarna via bastion (enda vagen in).
# Kor i Git Bash pa din dator, med nyckeln aws_webserver.pem:
#   bash V49/anslut.sh                 (interaktivt till forsta webbservern)
#   bash V49/anslut.sh bastion         (till bastion)
#   bash V49/anslut.sh alla "uptime"   (kor ett kommando pa alla webbservrar)
# Annan nyckel:  KEY=~/sokvag/nyckel.pem bash V49/anslut.sh

REGION="eu-north-1"
PREFIX="nordvik"
KEY="${KEY:-$HOME/.ssh/aws_webserver.pem}"
[ -f "$KEY" ] || { echo "FEL: hittar inte nyckeln $KEY. Ange KEY=<sokvag>"; exit 1; }

BASTION=$(aws cloudformation describe-stacks --stack-name "$PREFIX-webb" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='BastionPublicIp'].OutputValue" --output text | tr -d '\r')
WEBB=$(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=tag:Name,Values=$PREFIX-web" "Name=instance-state-name,Values=running" \
  --query "sort_by(Reservations[].Instances[],&InstanceId)[].PrivateIpAddress" --output text | tr -d '\r')
OPT=(-i "$KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10)
HOPP="ssh -i $KEY -o StrictHostKeyChecking=accept-new -W %h:%p ec2-user@$BASTION"

case "$1" in
  bastion) ssh "${OPT[@]}" "ec2-user@$BASTION" ;;
  alla)
    for IP in $WEBB; do
      echo "=== $IP ==="
      ssh "${OPT[@]}" -o ProxyCommand="$HOPP" "ec2-user@$IP" "$2"
    done ;;
  *)
    IP=$(echo "$WEBB" | awk '{print $1}')
    echo "Bastion $BASTION -> webbserver $IP"
    ssh "${OPT[@]}" -o ProxyCommand="$HOPP" "ec2-user@$IP" ;;
esac
