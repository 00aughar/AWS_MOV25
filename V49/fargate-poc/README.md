# Proof of concept: WordPress på ECS Fargate

Steg 2 i cloud native-strategin (Delmoment 8), byggt i liten skala ovanpå grundlösningen.
Grundlösningen i `V49` ändras inte, förutom att `nordvik-skala.yaml` exporterar lyssnaren och target groupen.

| Fil | Gör |
|---|---|
| `nordvik-fargate.yaml` | ECS-kluster, task-definition (0,25 vCPU, 0,5 GB), service i två zoner, ny target group och viktad regel på samma ALB, Application Auto Scaling, två IAM-roller |
| `testa-fargate.sh` | Visar tjänsten, tasks, roller och den viktade regeln, och räknar vilka anrop som besvaras av Fargate och vilka av EC2 |
| `lasttest-fargate.sh` | Lasttest i tre steg (5, 15 och 30 samtidiga) från en EC2-server mot ALB:n |

## Kör

Bygg först grundlösningen med `bash V49/bygg-allt.sh`. Sedan, från repots rot:

```bash
# Bygg Fargate-stacken, 50/50 mellan EC2 och Fargate
aws cloudformation deploy --stack-name nordvik-fargate --template-file V49/fargate-poc/nordvik-fargate.yaml \
  --region eu-north-1 --capabilities CAPABILITY_NAMED_IAM

bash V49/fargate-poc/testa-fargate.sh

# All trafik till Fargate (sista steget i flyttplanen)
aws cloudformation deploy --stack-name nordvik-fargate --template-file V49/fargate-poc/nordvik-fargate.yaml \
  --region eu-north-1 --capabilities CAPABILITY_NAMED_IAM --parameter-overrides Ec2Weight=0 FargateWeight=100

bash V49/fargate-poc/lasttest-fargate.sh
```

`bash V49/riv-allt.sh` river Fargate-stacken först om den finns, och sedan resten.
