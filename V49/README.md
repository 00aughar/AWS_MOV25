# V49 – Examination: Nordvik Fastigheter AB, hyresgästportal

Hela miljön för Nordviks hyresgästportal (WordPress) som CloudFormation, i Stockholm (eu-north-1).

## Stackar

| Ordning | Stack | Innehåll |
|---|---|---|
| 1 | `nordvik-konto` | IAM-grupper och användare för IT-drift och konsult, MFA-krav, regionspärr till Sverige, budget 120 USD med larm |
| 2 | `nordvik-backup` | S3-bucket för backup, versionshantering, 30 dagars lagring, bara TLS |
| 3 | `nordvik-natverk` | VPC i två zoner, publika och privata subnät, NACL, security groups, S3-endpoint, flow logs |
| 4 | `nordvik-data` | RDS MariaDB Multi-AZ med TLS-krav, EFS, hemligheter i Secrets Manager |
| 5 | `nordvik-webb` | Webbserverns IAM-roll, CloudWatch-agentens konfiguration, log groups, bastion |
| 6 | `nordvik-skala` | ALB, launch template, Auto Scaling 2–6 med target tracking och schemalagd skalning vid månadsskiftet, nattlig backup |
| 7 | `nordvik-overvakning` | SNS till driftmejlen, tio larm, dashboard, sparade loggfrågor, Lambda-sajtkoll |

Konto- och backupstacken finns kvar när miljön rivs.

## Kör

```bash
bash V49/bygg-allt.sh $(curl -s https://checkip.amazonaws.com) <driftmejl>   # bygger allt
bash V49/backup-nu.sh                                                        # första backupen
bash V49/verifiera.sh                                                        # bevis per delmoment
bash V49/andring.sh natverk AdminCidr=198.51.100.0/24                        # driftsättning: kontorsnätet
bash V49/riv-allt.sh                                                         # river miljön
```

## Övriga skript

| Skript | Gör |
|---|---|
| `anslut.sh` | SSH till webbservrarna via bastion, eller ett kommando på alla |
| `lasttest.sh` | Simulerar månadsskiftets last |
| `testa-larm.sh` | Testar larmkedjan till driftmejlen |
| `testa-robusthet.sh` | Server, zon eller databaszon faller bort medan portalen fortsätter svara |
| `logs-insights.txt` | Frågorna till Logs Insights |

Inga lösenord, nycklar eller e-postadresser finns i repot. Lösenorden genereras av Secrets Manager och e-postadressen anges vid körning.
