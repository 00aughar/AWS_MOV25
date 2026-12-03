#!/bin/bash
# testa-larm.sh - Testar larmkedjan larm -> SNS -> driftmejl, utan att rora servrarna.
#   bash V49/testa-larm.sh              (nordvik-cpu-hog)
#   bash V49/testa-larm.sh minne        (nordvik-minne)
# Larmet tvingas till ALARM och gar tillbaka vid nasta utvardering. Tva mail kommer.

REGION="eu-north-1"
LARM="nordvik-${1:-cpu-hog}"
aws cloudwatch set-alarm-state --alarm-name "$LARM" --state-value ALARM \
  --state-reason "Test av larmkedjan till Nordviks driftmejl, inget fel i miljon" --region "$REGION" || exit 1
echo "$LARM ar satt till ALARM. Ett mail fran 'Nordvik driftlarm' kommer inom nagon minut."
sleep 5
aws cloudwatch describe-alarm-history --alarm-name "$LARM" --region "$REGION" --history-item-type StateUpdate \
  --max-items 4 --query "AlarmHistoryItems[].[Timestamp,HistorySummary]" --output table
