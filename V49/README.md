# V.49 AWS Uppgift 8, Examination: Nordvik Fastigheter AB

**Repo: https://github.com/00aughar/AWS_MOV25**

**August Hartwig**
**MOV25**
**4/12**

Nordvik Fastigheter AB vill driftsätta en hyresgästportal byggd på WordPress. Portalen ska vara skalbar, robust och säker, byggas som kod och övervakas centralt, och driften får kosta högst 120 USD i månaden. Lösningen bygger på kursens tekniker, men designen utgår från Nordviks underlag: trafiken och månadsskiftets topp styr skalningen, kravet på att en zon får falla bort styr databasen, behörighetskraven styr IAM och budgeten styr flera avvägningar.

![Arkitektur Nordvik](arkitektur-nordvik.png)

## Från underlag till design

| Underlag | Beslut i lösningen |
|---|---|
| En t3.micro klarar cirka 30 samtidiga besökare innan CPU passerar 70 % | Target tracking på 50 % ger cirka 21 besökare per server och marginal medan nya servrar startar |
| Toppen är upp mot 120 samtidiga besökare | 120 / 21 ≈ 6, alltså **max 6 servrar** |
| Normalt 10–20 besökare, nästan inga på natten | **Min 2**, en per zon. En ensam server klarar 20 besökare om den andra zonen faller. |
| Toppen kommer den 25:e till den 2:a | **Schemalagd skalning**: minst 4 servrar från den 25:e kl 06:00 till den 3:e kl 01:00 |
| Portalen ska svara även om en zon faller bort | Två zoner för ALB, servrar, EFS och **RDS Multi-AZ** |
| Databasen 2 GB (+100 MB/mån), filerna 20 GB (+500 MB/mån) | RDS 20 GB gp3 som växer automatiskt till 50 GB. EFS för filerna, med Infrequent Access för gamla filer. |
| Backup i 30 dagar, utanför servrarna | S3 med livscykelregler på 30 dagar. Automatisk nattlig backup och ett larm om den uteblir. |
| IT-drift (3) administrerar, konsulten får bara läsa | Två IAM-grupper. MFA krävs. Konsulten får EC2 och CloudWatch, men inte data. |
| Servrarna ska läsa och skriva backup men inte radera, utan nycklar | IAM-roll via instance profile, med uttryckligt nej till radering |
| Databasen aldrig nåbar från internet, admin bara från 198.51.100.0/24 | Privata subnät utan rutt och parametern `AdminCidr` |
| Larm vid CPU > 70 % i 5 min, minne > 80 %, disk > 80 % | Exakt de trösklarna, på hela gruppen |
| Högst 120 USD och en budget med larm | Kostnadsberäkning 118,60 USD och budgeten som kod |
| All data i Sverige | Allt i eu-north-1, och en IAM-spärr mot andra regioner |
| Mindre tid på serverunderhåll på sikt | Cloud native-strategi mot containrar på Fargate (Delmoment 8) |

# Del A, Dokumentation

## Centrala AWS-tjänster i lösningen

### Compute

| Tjänst | Vad den är | Roll för Nordvik |
|---|---|---|
| **Amazon EC2** | Virtuella servrar som hyrs per sekund. t3-typerna är *burstable*: de har en låg baskapacitet och sparar CPU-krediter till toppar. | Webbservrarna med Apache, PHP och WordPress, och bastion. t3.micro valdes utifrån Nordviks egen mätning. |
| **Launch template** | Ritningen för en server: AMI, instanstyp, roll, säkerhetsgrupp och user data | Varje ny server startas identiskt och installerar sig själv |
| **EC2 Auto Scaling** | Håller rätt antal friska servrar, ersätter sjuka och skalar efter mätvärden eller schema | 2–6 servrar i två zoner, target tracking och månadsskiftets schema |
| **Elastic Load Balancing (ALB)** | Lastbalanserare på lager 7 som fördelar HTTP-trafik och skickar den bara till friska servrar | Portalens enda ingång från internet |
| **AWS Lambda** | Kod som körs vid en händelse, utan server. Man betalar per anrop. | Sajtkollen som frågar portalen utifrån var femte minut |
| **Amazon ECS med Fargate** | Tjänst för att köra containrar. Med Fargate sköter AWS servrarna under containrarna, och man betalar per sekund för den CPU och det minne som tilldelas varje task. | WordPress som container i proof of concept för steg 2 i strategin: två tasks bakom samma ALB, med viktad routing mot EC2 (Delmoment 8) |
| **Application Auto Scaling** | Skalar andra tjänster än EC2 efter mätvärden eller schema, till exempel antalet tasks i en ECS-tjänst | Fargate-tjänsten skalar på samma sätt som EC2-gruppen: 2–6 tasks, CPU 50 % och schemat för månadsskiftet |

### Network

| Tjänst | Vad den är | Roll för Nordvik |
|---|---|---|
| **Amazon VPC** | Ett eget, isolerat nät i AWS | `nordvik-vpc` 10.20.0.0/16 |
| **Subnät** | En del av VPC:t i en zon. Publikt om route tabellen har en rutt till en internet gateway. | Två publika för ALB, servrar och bastion. Två privata för databasen och EFS. |
| **Internet Gateway och route tables** | Vägen till och från internet, och reglerna för vart trafiken får gå | Bara de publika subnäten har en rutt till internet |
| **Network ACL** | Brandvägg per subnät, *stateless*: svarstrafik måste tillåtas separat | Andra lagret. Det privata subnätet tar bara emot MySQL och NFS från de publika. |
| **Security groups** | Brandvägg per resurs, *stateful*. Kan ha en annan säkerhetsgrupp som källa. | Tredje lagret. Kedjan internet → ALB → webb → databas och EFS. |
| **VPC gateway endpoint** | Privat väg till S3 utan internet. Gratis. | Backuptrafiken stannar i AWS nät |
| **VPC Flow Logs** | Logg över trafik i VPC:t | Nekad trafik loggas, så att intrångsförsök syns |

### Storage

| Tjänst | Typ | Roll för Nordvik |
|---|---|---|
| **Amazon EBS** | Blocklagring, en disk per server | Serverns systemdisk, krypterad. Den försvinner med servern, och därför ligger inga data där. |
| **Amazon EFS** | Fillagring (NFS) som flera servrar delar, i flera zoner | `wp-content`, alltså hyresgästernas uppladdade bilder och dokument |
| **Amazon S3** | Objektlagring, i praktiken obegränsad och mycket hållbar | Backup av databasen och filerna i 30 dagar |
| **Amazon RDS** | Hanterad databas där AWS sköter installation, patchning, backup och failover | MariaDB med portalens innehåll, Multi-AZ |
| **Secrets Manager** | Lagring av hemligheter, hämtas med IAM | Databasens lösenord och WordPress-nycklarna. Inget lösenord finns i koden. |

## Virtualiseringsnivåerna

| | Virtuell maskin (VM) | Container | Serverless |
|---|---|---|---|
| **Vad som virtualiseras** | Hela datorn. Hypervisorn (Nitro i EC2) delar den fysiska servern i flera VM:ar med eget operativsystem. | Operativsystemet. Containrarna delar värdens kärna men har egna processer, filer och nätverk. | Själva körningen. Man lämnar bara över kod. |
| **Vad man sköter själv** | Operativsystem, patchning, paket, agenter | Avbilden (Dockerfile) och appen | Bara koden |
| **Starttid** | Minuter (Nordviks servrar cirka 5 minuter med installation) | Sekunder | Millisekunder till sekunder |
| **Betalning** | Per sekund medan servern är igång | Per sekund för tilldelad CPU och minne (Fargate) | Per anrop och körtid |
| **AWS-tjänst** | EC2 | ECS med Fargate, ECR | Lambda |
| **Passar** | Befintliga appar som behöver full kontroll | Appar som körs hela tiden och ska skala snabbt | Korta jobb som körs vid en händelse |
| **Hos Nordvik** | Webbservrarna idag | Nästa steg för webbservrarna, provat i proof of concept | Sajtkollen redan idag |

Nivåerna är en skala av ansvar: ju längre till höger, desto mer sköter AWS och desto mindre kontroll har man. WordPress körs hela dagen och är en befintlig PHP-app, så det passar som VM eller container. Sajtkollen körs i under en sekund var femte minut, och för den skulle en server som står och väntar vara slöseri.

## Varför central monitorering är väsentlig för Nordvik

**Servrarna är tillfälliga.** Nordviks portal har mellan 2 och 6 servrar som Auto Scaling startar och avslutar själv: vid månadsskiftet, när en server blir sjuk och när en zon faller bort. Allt som bara finns på en server, till exempel Apaches loggar, försvinner när servern avslutas. Därför skickar CloudWatch-agenten loggarna till CloudWatch Logs, där de finns kvar i 30 dagar oavsett vilka servrar som körs.

**CPU, minne och disk måste mätas var för sig.** AWS ser bara CPU utifrån. Minne och disk syns bara inifrån servern, med agenten. En server kan få slut på minne utan att CPU är hög. Health checken säger bara att servern svarar, inte att den mår bra. Mätvärdena varnar innan hyresgästerna märker något.

**Larmen måste peka på gruppen.** Ett larm på en enskild server blir tyst när servern byts ut. Agenten räknar därför ihop minne och disk per Auto Scaling-grupp, och larmen använder Maximum så att den sämsta servern syns.

**Tre personer kan inte titta hela tiden.** Nordviks IT-drift är tre personer. Larmen skickas till driftmejlen med en beskrivning av vad mottagaren ska göra, så att ingen behöver bevaka en dashboard. Larmet för kapacitet säger till när gruppen står på max och automatiken inte räcker längre, till exempel om månadsskiftet blir större än beräknat.

**Det som är tyst kan också vara fel.** En nattlig backup som slutar fungera märks inte förrän den behövs. Därför skickar backupen ett mätvärde, och ett larm går om det uteblir.

**Felsökning i efterhand och för konsulten.** Central loggning gör att ett fel klockan tre kan undersökas klockan åtta, även om servern är borta. Den externa konsulten kan läsa loggar och larm utan att logga in på någon server.

**Skalningen bygger på samma mätvärden.** Target tracking styrs av CPU-mätvärdet i CloudWatch. Utan monitorering finns ingen automatisk skalning.

# Del B, Praktisk lösning

Hela lösningen byggs med:

```
bash V49/bygg-allt.sh $(curl -s https://checkip.amazonaws.com) <driftmejl>
```

Bevisen i varje delmoment kommer från `bash V49/verifiera.sh`, som skriver ut miljöns faktiska inställningar som text och maskerar konto-ID och e-postadresser.

## Delmoment 1, Compute

**Best practice:** inga servrar konfigureras för hand. Launch templaten `nordvik-web-lt` (skapad i nordvik-skala.yaml) beskriver varje server, och user data installerar allt vid start:

1. Apache, PHP, MariaDB-klienten, EFS-verktygen, CloudWatch-agenten, cron och rsyslog
2. CloudWatch-agenten startas med konfigurationen från Parameter Store
3. EFS monteras på `wp-content` med TLS
4. WordPress kopieras in, utan att skriva över det som redan finns på EFS
5. Hemligheterna hämtas från Secrets Manager med serverns IAM-roll
6. `wp-config.php` skrivs med databasen över TLS och `DISALLOW_FILE_EDIT`
7. Samma salts på alla servrar, så att hyresgästerna förblir inloggade oavsett server
8. WordPress installeras av första servern med WP-CLI
9. Backupskriptet och cron-jobbet läggs in
10. Servern signalerar CloudFormation först när `/wp-login.php` svarar 200

| Val | Motivering |
|---|---|
| t3.micro | Nordviks egen mätning: cirka 30 besökare vid 70 % CPU. Antalet servrar skalar i stället för storleken. |
| Amazon Linux 2023, senaste AMI via SSM-parameter | Varje ny server får den senaste patchade avbilden |
| IMDSv2 krävs | Skyddar mot att en sårbarhet i WordPress läser rollens nycklar via metadata |
| Krypterad EBS på 8 GB | Inga data på servern, bara system och loggar som skickas vidare |
| Detaljerad övervakning | CPU varje minut, så att target tracking reagerar snabbare vid månadsskiftet |

**Bevis:**

```text
--- Launch template, senaste version
-------------------------------------------------------------------------------
|                       DescribeLaunchTemplateVersions                        |
+---------+-------------------------------------------------------------------+
|  AMI    |  ami-07fc49651f62c2488                                            |
|  IMDSv2 |  required                                                         |
|  Roll   |  arn:aws:iam::xxxxxxxxxxxx:instance-profile/nordvik-web-profile   |
|  Typ    |  t3.micro                                                         |
|  Version|  1                                                                |
+---------+-------------------------------------------------------------------+

--- Servrarna i gruppen, alla fran samma template
---------------------------------------------------------------------
|                     DescribeAutoScalingGroups                     |
+----------------------+--------------+------------+----------+-----+
|  i-060e057aae963187b |  eu-north-1b |  InService |  Healthy |  1  |
|  i-0bbf19e012c6f464d |  eu-north-1a |  InService |  Healthy |  1  |
+----------------------+--------------+------------+----------+-----+

--- Portalen via lastbalanseraren (version, server och zon)
URL: http://nordvik-alb-275511447.eu-north-1.elb.amazonaws.com
  200  Nordvik v1 - i-060e057aae963187b - eu-north-1b
  200  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
  200  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
  200  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
  200  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
  200  Nordvik v1 - i-060e057aae963187b - eu-north-1b
```

Portalen fungerar via lastbalanseraren. WordPress installerades av den första servern, och ett testinlägg med en uppladdad bild publicerades som `nordvikadmin` (inloggningen från Secrets Manager):

![alt text](<WP inlägg admin.png>)

Webbläsaren visar "Inte säker", eftersom portalen än så länge bara har HTTP. Se Avgränsningar.

## Delmoment 2, IAM

| Identitet | Behörighet | Varför |
|---|---|---|
| Grupp `nordvik-it-drift` (användarna `nordvik-drift-1..3`) | `AdministratorAccess` + `nordvik-krav-mfa` + `nordvik-endast-sverige` | De administrerar hela miljön. MFA krävs för allt, och regionala tjänster nekas utanför Sverige. |
| Grupp `nordvik-konsult-las` (användaren `nordvik-konsult`) | `AmazonEC2ReadOnlyAccess` + `CloudWatchReadOnlyAccess` + uttryckligt nej till S3-objekt, hemligheter, databasinloggning och sessioner | Läsa instanser, larm och loggar enligt underlaget. `ReadOnlyAccess` valdes bort eftersom den kan läsa databasdumparna i backup-bucketen. |
| Roll `nordvik-web-role` (webbservrarna) | Läsa tre hemligheter, skriva och läsa `db/` och `files/` i backup-bucketen, uttryckligt nej till radering, CloudWatch-agenten, signalera CloudFormation | Det servrarna behöver och inget mer. Rollen nås via instance profile, så inga nycklar ligger på servrarna. |
| Roll `nordvik-flowlog-role` | Skriva till sin egen log group | VPC Flow Logs |
| Roll för `nordvik-sajtkoll` | Skriva sin logg och mätvärden, bara i namespacet `Nordvik/SiteCheck` | Lambda |
| Bastion | Ingen roll | Vidarebefordrar bara SSH |

**Uttryckligt nej (Deny) i stället för att bara utelämna.** Webbrollen och konsultgruppen har Deny-satser för det som absolut inte får hända. En Deny vinner alltid. Om någon senare lägger till en bredare policy kan servrarna ändå inte radera backuper, och konsulten kan ändå inte läsa hyresgästernas data.

**Lösenord och MFA.** Användarna skapas utan lösenord i koden. IT-drift sätter konsolinloggning, och policyn `nordvik-krav-mfa` nekar allt utom att aktivera MFA och byta lösenord tills användaren loggat in med MFA.

**Bevis:** simuleringen med `aws iam simulate-principal-policy` visar vad varje identitet får göra, med och utan MFA:

```text
--- Grupp nordvik-it-drift: policyer och anvandare
----------------------------
| ListAttachedGroupPolicies|
+--------------------------+
|  AdministratorAccess     |
|  nordvik-krav-mfa        |
|  nordvik-endast-sverige  |
+--------------------------+
---------------------
|     GetGroup      |
+-------------------+
|  nordvik-drift-1  |
|  nordvik-drift-3  |
|  nordvik-drift-2  |
+-------------------+

--- Grupp nordvik-konsult-las: policyer och anvandare
------------------------------
|  ListAttachedGroupPolicies |
+----------------------------+
|  AmazonEC2ReadOnlyAccess   |
|  CloudWatchReadOnlyAccess  |
|  nordvik-krav-mfa          |
|  nordvik-endast-sverige    |
+----------------------------+
----------------------------
|     ListGroupPolicies    |
+--------------------------+
|  NekaDataOchHemligheter  |
+--------------------------+
---------------------
|     GetGroup      |
+-------------------+
|  nordvik-konsult  |
+-------------------+

--- Inga atkomstnycklar pa anvandarna
  nordvik-drift-1: 0 nycklar
  nordvik-drift-2: 0 nycklar
  nordvik-drift-3: 0 nycklar
  nordvik-konsult: 0 nycklar

--- Roller for tjansterna
--------------------------------------------------------------------------------------------------------------------------------------------------------------------------
|                                                                                ListRoles                                                                               |
+-------------------------------------------------+----------------------------------------------------------------------------------------------------------------------+
|  nordvik-flowlog-role                           |  Later VPC Flow Logs skriva till sin egen log group, inget annat                                                     |
|  nordvik-overvakning-SiteCheckRole-clcWR7YGSqSA |                                                                                                                      |
|  nordvik-web-role                               |  Webbservrarna lasar sina hemligheter, skriver och laser backup utan att kunna radera, skickar matvarden och loggar  |
+-------------------------------------------------+----------------------------------------------------------------------------------------------------------------------+
---------------------------------
|   ListAttachedRolePolicies    |
+-------------------------------+
|  CloudWatchAgentServerPolicy  |
+-------------------------------+
---------------------------------
|       ListRolePolicies        |
+-------------------------------+
|  BackupLasOchSkrivInteRadera  |
|  LasHemligheter               |
|  SignaleraKlar                |
|  ValjBackupServer             |
+-------------------------------+

--- Webbservrarna har rollen via instance profile, inga nycklar lagrade pa servrarna
-------------------------------------------------------------------------------------------
|                                    DescribeInstances                                    |
+----------------------+------------------------------------------------------------------+
|  i-0bbf19e012c6f464d |  arn:aws:iam::xxxxxxxxxxxx:instance-profile/nordvik-web-profile  |
|  i-060e057aae963187b |  arn:aws:iam::xxxxxxxxxxxx:instance-profile/nordvik-web-profile  |
+----------------------+------------------------------------------------------------------+

--- Simulering: webbserverns roll (backup utan att radera)
  s3:PutObject                       test.sql.gz                                    MFA=true  eu-north-1   -> allowed
  s3:GetObject                       test.pdf                                       MFA=true  eu-north-1   -> allowed
  s3:DeleteObject                    test.sql.gz                                    MFA=true  eu-north-1   -> explicitDeny
  s3:PutLifecycleConfiguration       arn:aws:s3:::nordvik-backup-00aughar-01        MFA=true  eu-north-1   -> explicitDeny
  secretsmanager:GetSecretValue      arn:aws:secretsmanager:eu-north-1:xxxxxxxxxxxx:secret:nordvik-db-secret-Sw8UED MFA=true  eu-north-1   -> allowed
  ec2:TerminateInstances             *                                              MFA=true  eu-north-1   -> implicitDeny

--- Simulering: extern konsult (bara lasa, inte data eller hemligheter)
  ec2:DescribeInstances              *                                              MFA=true  eu-north-1   -> allowed
  cloudwatch:DescribeAlarms          *                                              MFA=true  eu-north-1   -> allowed
  logs:FilterLogEvents               access                                         MFA=true  eu-north-1   -> allowed
  ec2:TerminateInstances             *                                              MFA=true  eu-north-1   -> implicitDeny
  s3:GetObject                       test.sql.gz                                    MFA=true  eu-north-1   -> explicitDeny
  secretsmanager:GetSecretValue      arn:aws:secretsmanager:eu-north-1:xxxxxxxxxxxx:secret:nordvik-db-secret-Sw8UED MFA=true  eu-north-1   -> explicitDeny
  ec2:DescribeInstances              *                                              MFA=false eu-north-1   -> explicitDeny

--- Simulering: IT-drift (allt i Stockholm med MFA, inget utanfor Sverige)
  ec2:RunInstances                   *                                              MFA=true  eu-north-1   -> allowed
  ec2:RunInstances                   *                                              MFA=true  eu-west-1    -> explicitDeny
  s3:CreateBucket                    *                                              MFA=true  us-east-1    -> explicitDeny
  ec2:RunInstances                   *                                              MFA=false eu-north-1   -> explicitDeny
```

Praktiskt test från webbservrarna (bash V49/testa-radera.sh), i den återskapade miljön 2/12:

```
Bucket: nordvik-backup-00aughar-01   Testfil: db/nordvik-db-20261130-100531.sql.gz
=== 10.20.1.71 ===
--- Lasa (ska fungera):
download: s3://nordvik-backup-00aughar-01/db/nordvik-db-20261130-100531.sql.gz to ../../tmp/test.gz
-rw-rw-r--. 1 ec2-user ec2-user 20646 Nov 30 10:05 /tmp/test.gz
--- Radera (ska nekas):
delete failed: s3://nordvik-backup-00aughar-01/db/nordvik-db-20261130-100531.sql.gz An error occurred (AccessDenied)
when calling the DeleteObject operation: User: arn:aws:sts::xxxxxxxxxxxx:assumed-role/nordvik-web-role/i-0c414f5e67dd065e3
is not authorized to perform: s3:DeleteObject on resource: "arn:aws:s3:::nordvik-backup-00aughar-01/db/nordvik-db-20261130-100531.sql.gz"
with an explicit deny in an identity-based policy
Slutkod: 1
--- Nycklar pa servern (ska saknas):
ls: cannot access '/home/ec2-user/.aws/credentials': No such file or directory
0
=== 10.20.2.168 ===
(samma resultat: läsning fungerar, radering AccessDenied med explicit deny, inga nycklar)

=== Filen finns kvar i S3 ===
2026-11-30 11:05:33      20646 nordvik-db-20261130-100531.sql.gz
```

Testet bekräftar simuleringen i praktiken. Servern läser backupen med rollen `nordvik-web-role` (`assumed-role` i felmeddelandet), men raderingen nekas av den uttryckliga Deny-satsen i rollen. Det finns ingen nyckelfil, och `AWS_SECRET_ACCESS_KEY` saknas i miljön (0). Behörigheten kommer bara från instance profile, som underlaget kräver.

**Praktiskt test: inloggning som den externa konsulten** (2/12, i den återskapade miljön)

Användaren `nordvik-konsult` fick ett tillfälligt lösenord som måste bytas vid första inloggningen. Lösenordet sattes med CLI och finns inte i koden. Efter testet togs lösenordet och MFA-enheten bort igen.

| # | Test | Resultat | Varför |
|---|---|---|---|
| 1 | Första inloggningen | Lösenordet måste bytas | `--password-reset-required` |
| 2 | EC2 → Instances **utan MFA** | **Nekad**: *explicit deny in an identity-based policy: …policy/nordvik-krav-mfa* | MFA-policyn nekar allt utom att sätta upp MFA |
| 3 | EC2 → Instances **med MFA** | Bastion och båda webbservrarna visas | `AmazonEC2ReadOnlyAccess` |
| 4 | CloudWatch → dashboarden `nordvik-drift` | Visas, med alla tio larm | `CloudWatchReadOnlyAccess` |
| 5 | Avsluta en webbserver | **Nekad**: *no identity-based policy allows the ec2:TerminateInstances action* | Konsulten har bara läsrättigheter |
| 6 | S3, backup-bucketen | **Nekad**: *You don't have permissions to list buckets* | Ingen S3-behörighet alls |
| 7 | Secrets Manager | **Nekad**: *You don't have permission to view or select from existing secrets* | Ingen behörighet, plus Deny på `GetSecretValue` |
| 8 | EC2 i Europe (Ireland) | **Nekad**: *explicit deny in an identity-based policy: …policy/nordvik-endast-sverige* | Regionspärren |

![alt text](<Konsult första inlogg.png>)
![alt text](<Konsult nekas åtkomst instans utan MFA.png>)
![alt text](<Konsult visas instans MFA aktiverad.png>)
![alt text](<Konsult åtkomst dashboard.png>)
![alt text](<Konsult nekas terminering av instans.png>)
![alt text](<Konsult nekas S3 bucket.png>)
![alt text](<Konsult nekas secret manager.png>)
![alt text](<Konsult nekas åtkomst instans annan region.png>)

Testet bekräftar simuleringen ovan i praktiken, och felmeddelandena visar vilket lager som stoppade varje försök:
- **MFA-kravet** och **regionspärren** nekar med *explicit deny* och namnger våra egna policyer `nordvik-krav-mfa` och `nordvik-endast-sverige`.
- **Att avsluta en server** nekas eftersom ingen policy tillåter det. Konsulten har bara fått läsrättigheter.
- **Backuperna och hemligheterna** är skyddade i två lager. Konsulten har inga S3- eller Secrets Manager-behörigheter, så hen ser inte ens bucketen eller hemligheterna. Deny-satsen `NekaDataOchHemligheter` stoppar dessutom `s3:GetObject` och `secretsmanager:GetSecretValue`, om någon senare skulle ge konsulten bredare läsrättigheter.

Konsulten kan alltså göra exakt det underlaget säger, läsa instanser, larm och loggar, och inget mer.

## Delmoment 3, Nätverk och säkerhet

**Defense in depth, lager för lager:**

| Lager | Skydd |
|---|---|
| 1. Identitet | IAM med least privilege, MFA, regionspärr och roller i stället för nycklar |
| 2. Subnät | Privata subnät för databas och EFS, med route table som bara har `local` |
| 3. NACL | Publikt: 80, SSH från `AdminCidr` och svarstrafik. Privat: bara 3306 och 2049 från de publika subnäten. |
| 4. Security groups | Grupp som källa: `alb-sg` → `web-sg` → `db-sg` och `efs-sg`. **Även utgående trafik är begränsad.** Databasen och EFS får inte initiera någon trafik alls. |
| 5. Tjänsterna | RDS utan publik adress och med TLS-krav, EFS med bara TLS, S3 med bara TLS och blockerad publik åtkomst |
| 6. Kryptering i vila | RDS, EFS, EBS och S3 |
| 7. Servern | IMDSv2, ingen filredigering i wp-admin, SSH bara via bastion |
| 8. Upptäckt | Flow logs för nekad trafik, SSH-inloggningar i `/nordvik/secure`, ALB:n släpper inte ogiltiga headers |

**Administrativ åtkomst.** SSH är bara tillåtet till bastion och bara från `AdminCidr`. Webbservrarna tar bara emot SSH från bastions säkerhetsgrupp. Under arbetet är `AdminCidr` min egen IP. Vid driftsättning ändras den till Nordviks kontorsnät med ett change set, som visar exakt vad som ändras innan det körs:

```
bash V49/andring.sh natverk AdminCidr=198.51.100.0/24
```

Ändringen uppdaterar regeln i `bastion-sg` och NACL-regeln för SSH. Ingen resurs ersätts.

Change setet för driftsättningen, skapat under arbetet och avbrutet med `n` så att min egen IP låg kvar:

```text
$ bash V49/andring.sh natverk AdminCidr=198.51.100.0/24
=== Skapar change set andring-20261130-123932 for nordvik-natverk ===

=== Planerade andringar ===
-------------------------------------------------------------------
|                        DescribeChangeSet                        |
+--------+-----------------+-----------------------------+--------+
|  Modify|  BastionSg      |  AWS::EC2::SecurityGroup    |  False |
|  Modify|  PubInSshAdmin  |  AWS::EC2::NetworkAclEntry  |  False |
+--------+-----------------+-----------------------------+--------+

Kor andringen? (j/n) n
Avbruten, inget andrades.
```

Två resurser ändras: säkerhetsgruppen för bastion och NACL-regeln för SSH. Sista kolumnen, Replacement, är `False`, så ingenting ersätts. Bastion, webbservrarna och databasen påverkas inte, och portalen svarar under ändringen. Vid driftsättning svarar IT-drift `j`, och därefter kan administrativ åtkomst bara ske från 198.51.100.0/24.

**Upptäckt: administrativ åtkomst och nekad trafik loggas centralt.**

`nordvik/ssh-inloggningar`, senaste 3 timmarna:

![alt text](<Logs ssh inloggningar.png>)

```text
@timestamp               @logStream            @message
2026-11-30T11:27:07.838  i-0bbf19e012c6f464d   ip-10-20-1-110 sshd-session[34156]: Accepted publickey for ec2-user from 10.20.1.98 port 59316
2026-11-30T11:27:03.523  i-060e057aae963187b   ip-10-20-2-232 sshd-session[34205]: Accepted publickey for ec2-user from 10.20.1.98 port 40982
2026-11-30T11:05:35.080  i-0bbf19e012c6f464d   ip-10-20-1-110 sshd-session[30411]: Accepted publickey for ec2-user from 10.20.1.98 port 39364
2026-11-30T11:05:30.885  i-060e057aae963187b   ip-10-20-2-232 sshd-session[30380]: Accepted publickey for ec2-user from 10.20.1.98 port 57474
```

Alla inloggningar på webbservrarna kommer från 10.20.1.98, som är bastions privata adress. Det bekräftar att SSH bara går via bastion. Inloggningarna gjordes av `backup-nu.sh`. Båda servrarna är avslutade nu, men loggen finns kvar.

`nordvik/nekad-trafik` (VPC Flow Logs), senaste timmen, de 20 vanligaste:

![alt text](<Logs nekad trafik.png>)

```text
stats count(*) as forsok by srcAddr, dstPort | sort forsok desc | limit 20

srcAddr            dstPort   forsok
(tomt)                        246    <- poster utan adress (NODATA/SKIPDATA)
10.20.1.122        123         96
10.20.2.31         123         88
10.20.2.217        123         65
138.197.147.76     23          46    <- telnet
10.20.1.98         123         32
10.20.1.110        123         15
216.180.246.52     98          13
112.140.187.102    23          12
216.180.246.230    98           9
13.214.173.166     0            9
94.247.172.164     443          8
216.180.246.x      97           8
172.110.223.179    5060         8    <- SIP
116.205.102.239    23           8
216.180.246.x      99           7
95.214.53.157      4145         6
46.29.26.163       1723         6    <- PPTP-VPN
103.131.61.163     23           6
18.190.15.50       3702         6
```

Tabellen visar två saker:

- **Skanningar från internet stoppas.** Under en enda timme försökte okända adresser nå portalen på telnet (23), SIP (5060), PPTP (1723), 443 och andra portar. Allt nekades, eftersom NACL:en och säkerhetsgrupperna bara släpper in port 80 till ALB:n och SSH från `AdminCidr`.
- **Begränsningen av utgående trafik syns.** Adresser i VPC:t (10.20.x.x), bland annat bastion (10.20.1.98) och webbservrarna, försöker nå tidsservrar på internet (NTP, port 123). Säkerhetsgrupperna tillåter bara 443 och 80 ut, så försöken nekas.

**Bevis:**

```text
--- Subnat per zon
----------------------------------------------------------------
|                        DescribeSubnets                       |
+--------------------+-----------------+--------------+--------+
|  nordvik-public-a  |  10.20.1.0/24   |  eu-north-1a |  True  |
|  nordvik-private-a |  10.20.11.0/24  |  eu-north-1a |  False |
|  nordvik-private-b |  10.20.12.0/24  |  eu-north-1b |  False |
|  nordvik-public-b  |  10.20.2.0/24   |  eu-north-1b |  True  |
+--------------------+-----------------+--------------+--------+

--- Routing: de privata subnaten har ingen vag till internet
------------------------------------------------------------------------------------------------------------------------------
|                                                     DescribeRouteTables                                                    |
+------------------------------------------------------------------------------------------------------+---------------------+
|                                                Rutter                                                |       Tabell        |
+------------------------------------------------------------------------------------------------------+---------------------+
|  10.20.0.0/16 -> local                                                                               |  nordvik-private-rt |
|  10.20.0.0/16 -> local | 0.0.0.0/0 -> igw-0869eb9282960098a | pl-c3aa4faa -> vpce-0facb57261dc067cb  |  nordvik-public-rt  |
+------------------------------------------------------------------------------------------------------+---------------------+

--- Security groups: regler med grupp som kalla (sg-id ersatt med namn)
-------------------------------------------------------------------------------------------------------------------
|                                           DescribeSecurityGroupRules                                            |
+----------------------+--------+------+-------+-------+-----------------------+----------------------------------+
|  nordvik-alb-sg|  True  |  tcp |  80   |  80   |  nordvik-web-sg |  Till webbservrarna              |
|  nordvik-alb-sg|  False |  tcp |  80   |  80   |  0.0.0.0/0            |  HTTP fran besokare              |
|  nordvik-web-sg|  True  |  tcp |  80   |  80   |  0.0.0.0/0            |  Paketforrad                     |
|  nordvik-web-sg|  True  |  tcp |  3306 |  3306 |  nordvik-db-sg |  Till databasen                  |
|  nordvik-web-sg|  True  |  tcp |  2049 |  2049 |  nordvik-efs-sg |  Till EFS                        |
|  nordvik-web-sg|  True  |  tcp |  443  |  443  |  0.0.0.0/0            |  Paket och AWS API:er            |
|  nordvik-web-sg|  False |  tcp |  22   |  22   |  nordvik-bastion-sg |  SSH bara via bastion            |
|  nordvik-web-sg|  False |  tcp |  80   |  80   |  nordvik-alb-sg |  HTTP bara fran ALB              |
|  nordvik-bastion-sg|  True  |  tcp |  443  |  443  |  0.0.0.0/0            |  Sakerhetsuppdateringar          |
|  nordvik-bastion-sg|  True  |  tcp |  22   |  22   |  nordvik-web-sg |  SSH vidare till webbservrarna   |
|  nordvik-bastion-sg|  False |  tcp |  22   |  22   |  <min-ip>/32     |  SSH fran admin                  |
|  nordvik-db-sg|  False |  tcp |  3306 |  3306 |  nordvik-web-sg |  MySQL bara fran web-sg          |
|  nordvik-db-sg|  True  |  -1  |  -1   |  -1   |  127.0.0.1/32         |  Ingen utgaende trafik           |
|  nordvik-efs-sg|  False |  tcp |  2049 |  2049 |  nordvik-web-sg |  NFS bara fran web-sg            |
|  nordvik-efs-sg|  True  |  -1  |  -1   |  -1   |  127.0.0.1/32         |  Ingen utgaende trafik           |
+----------------------+--------+------+-------+-------+-----------------------+----------------------------------+

--- NACL: tillatna regler per subnattyp
  nordvik-public-nacl
---------------------------------------------------------------------
|                        DescribeNetworkAcls                        |
+-------+------+--------+----+--------------------+-------+---------+
|  True |  100 |  allow |  6 |  0.0.0.0/0         |  80   |  80     |
|  False|  100 |  allow |  6 |  0.0.0.0/0         |  80   |  80     |
|  True |  110 |  allow |  6 |  0.0.0.0/0         |  443  |  443    |
|  False|  110 |  allow |  6 |  <min-ip>/32       |  22   |  22     |
|  True |  120 |  allow |  6 |  0.0.0.0/0         |  1024 |  65535  |
|  False|  120 |  allow |  6 |  10.20.1.0/24      |  22   |  22     |
|  True |  130 |  allow |  6 |  10.20.11.0/24     |  3306 |  3306   |
|  False|  130 |  allow |  6 |  0.0.0.0/0         |  1024 |  65535  |
|  True |  140 |  allow |  6 |  10.20.12.0/24     |  3306 |  3306   |
|  True |  150 |  allow |  6 |  10.20.11.0/24     |  2049 |  2049   |
|  True |  160 |  allow |  6 |  10.20.12.0/24     |  2049 |  2049   |
|  True |  170 |  allow |  6 |  10.20.2.0/24      |  22   |  22     |
+-------+------+--------+----+--------------------+-------+---------+
  nordvik-private-nacl
-------------------------------------------------------------------
|                       DescribeNetworkAcls                       |
+-------+------+--------+-----+-----------------+-------+---------+
|  True |  100 |  allow |  6  |  10.20.1.0/24   |  1024 |  65535  |
|  False|  100 |  allow |  6  |  10.20.1.0/24   |  3306 |  3306   |
|  True |  110 |  allow |  6  |  10.20.2.0/24   |  1024 |  65535  |
|  False|  110 |  allow |  6  |  10.20.2.0/24   |  3306 |  3306   |
|  True |  120 |  allow |  -1 |  10.20.11.0/24  |  None |  None   |
|  False|  120 |  allow |  6  |  10.20.1.0/24   |  2049 |  2049   |
|  True |  130 |  allow |  -1 |  10.20.12.0/24  |  None |  None   |
|  False|  130 |  allow |  6  |  10.20.2.0/24   |  2049 |  2049   |
|  False|  140 |  allow |  -1 |  10.20.11.0/24  |  None |  None   |
|  False|  150 |  allow |  -1 |  10.20.12.0/24  |  None |  None   |
+-------+------+--------+-----+-----------------+-------+---------+

--- Databasen: ingen publik adress
-------------------------------------------------------------------------
|                          DescribeDBInstances                          |
+-------------+---------------------------------------------------------+
|  Endpoint   |  nordvik-db.cvaykw2e4q13.eu-north-1.rds.amazonaws.com   |
|  Publik     |  False                                                  |
|  Subnatgrupp|  nordvik-db-subnets                                     |
+-------------+---------------------------------------------------------+
Forsok att na databasen fran internet (ska misslyckas):
*   Trying 10.20.12.130:3306...
* Connection timed out after 5004 milliseconds

--- Flow logs for nekad trafik och S3-endpoint
-----------------------------------------------
|              DescribeFlowLogs               |
+--------+---------+--------------------------+
|  ACTIVE|  REJECT |  /nordvik/vpc-flowlogs   |
+--------+---------+--------------------------+
---------------------------------------------------------
|                 DescribeVpcEndpoints                  |
+------------------------------+----------+-------------+
|  com.amazonaws.eu-north-1.s3 |  Gateway |  available  |
+------------------------------+----------+-------------+
```

## Delmoment 4, Storage och databas

| Data | Var | Varför |
|---|---|---|
| Portalens innehåll | RDS MariaDB 10.11, db.t4g.micro, Multi-AZ | Hanterad databas med standby i den andra zonen. Graviton (t4g) är billigare än t3. |
| Uppladdade filer | EFS, mount target i båda zonerna | Alla servrar ser samma filer. Gamla filer flyttas till Infrequent Access efter 30 dagar, vilket passar dokument som sällan öppnas igen. |
| Hemligheter | Secrets Manager | Genererade av AWS och aldrig i koden |
| Backup | S3 `nordvik-backup-00aughar-01` | Utanför servrarna, i en egen stack som inte rivs |

**Backup i 30 dagar:**

| Vad | Hur | Lagring |
|---|---|---|
| Databasen | `mysqldump` över TLS, komprimerad, till `db/` varje natt kl 02:15 UTC | Livscykelregeln raderar varje dump efter 30 dagar |
| Filerna | `aws s3 sync` till `files/uploads/`, bara nya och ändrade filer | Aktuella filer ligger kvar. En överskriven fil finns kvar som tidigare version i 30 dagar. |
| RDS egna backuper | Automatiska snapshots och loggar | 30 dagar i drift (`prod`), återställning till valfri tidpunkt. 1 dag i labbkontot, se Avgränsningar. |

Filerna synkas i stället för att kopieras i sin helhet varje natt. Med 20 GB filer hade 30 fullständiga kopior blivit 600 GB. Med synk blir det cirka 20 GB plus ändringarna.

Servrarna kan skriva och läsa backup men inte radera. Det är livscykelregeln i bucketen som raderar, inte servrarna. Om en server skulle tas över kan backuperna inte förstöras därifrån.

Jobbet körs av cron på alla servrar, men bara den med lägst instans-ID i gruppen tar backupen. Då blir det exakt en backup per natt oavsett hur många servrar som körs. Resultatet loggas i `/nordvik/backup` och skickas som mätvärdet `Nordvik/Backup BackupOk`.

**Bevis:**

```text
--- RDS
-------------------------------------
|        DescribeDBInstances        |
+--------------+--------------------+
|  BackupDagar |  1                 |
|  GB          |  20                |
|  Klass       |  db.t4g.micro      |
|  Krypterad   |  True              |
|  MaxGB       |  50                |
|  Motor       |  mariadb 10.11.19  |
|  MultiAZ     |  True              |
|  Standby     |  eu-north-1a       |
|  Zon         |  eu-north-1b       |
+--------------+--------------------+

--- EFS
--------------------------------------------------------------
|                     DescribeFileSystems                    |
+----------+------------------------+------------+-----------+
|   Byte   |          Id            | Krypterad  |   Lage    |
+----------+------------------------+------------+-----------+
|  17199104|  fs-09fd9bea32719f7f3  |  True      |  elastic  |
+----------+------------------------+------------+-----------+
----------------------------------------------------------
|                  DescribeMountTargets                  |
+--------------+----------------------------+------------+
|  eu-north-1a |  subnet-015db7ab584846fa8  |  available |
|  eu-north-1b |  subnet-00773bac5fdaa2a6b  |  available |
+--------------+----------------------------+------------+
---------------------------------------------------------
|            DescribeLifecycleConfiguration             |
+-------------------------------------------------------+
||                  LifecyclePolicies                  ||
|+-----------------+-----------------------------------+|
|| TransitionToIA  |  TransitionToPrimaryStorageClass  ||
|+-----------------+-----------------------------------+|
||  AFTER_30_DAYS  |                                   ||
||                 |  AFTER_1_ACCESS                   ||
|+-----------------+-----------------------------------+|

--- Backup-bucketen s3://nordvik-backup-00aughar-01
-----------------------
| GetBucketVersioning |
+---------+-----------+
|  Status |  Enabled  |
+---------+-----------+
-------------------------------------
|       GetPublicAccessBlock        |
+-----------------------------------+
|| PublicAccessBlockConfiguration  ||
|+-------------------------+-------+|
||  BlockPublicAcls        |  True ||
||  BlockPublicPolicy      |  True ||
||  IgnorePublicAcls       |  True ||
||  RestrictPublicBuckets  |  True ||
|+-------------------------+-------+|
-----------------------------------------------------------------
|                GetBucketLifecycleConfiguration                |
+------------------------------------+---------+-------+--------+
|  databas-30-dagar                  |  db/    |  30   |  1     |
|  filer-tidigare-versioner-30-dagar |  files/ |  None |  30    |
|  avbrutna-uppladdningar            |  None   |  None |  None  |
+------------------------------------+---------+-------+--------+

--- Senaste databasdumparna
--------------------------------------------------------------------------------
|                                 ListObjectsV2                                |
+---------------------------------------+--------+-----------------------------+
|  db/nordvik-db-20261130-100531.sql.gz |  20646 |  2026-11-30T10:05:33+00:00  |
+---------------------------------------+--------+-----------------------------+

--- Filspegeln
Total Objects: 0
   Total Size: 0
```

Utdata från `bash V49/backup-nu.sh` (efter att en bild laddats upp i portalen):

```text
Tar backup fran webbservern 10.20.2.232...
=== 10.20.2.232 ===
2026-11-30T10:27:03Z Backup startar pa i-060e057aae963187b
2026-11-30T10:27:05Z Databas klar: 171107 byte till s3://nordvik-backup-00aughar-01/db/
2026-11-30T10:27:05Z Filer klara: s3://nordvik-backup-00aughar-01/files/uploads/
2026-11-30T10:27:06Z Backup klar
=== 10.20.1.110 ===
Hoppar over denna server

=== Databasdumpar i s3://nordvik-backup-00aughar-01/db/ ===
2026-11-30 11:05:33      20646 nordvik-db-20261130-100531.sql.gz
2026-11-30 11:27:05     171107 nordvik-db-20261130-102704.sql.gz
=== Filspegeln ===
Total Objects: 3
   Total Size: 40630
```

Bara en av de två servrarna tog backupen, den med lägst instans-ID. Den andra hoppade över. Bilden blev tre objekt i filspegeln, eftersom WordPress sparar originalet och förminskade versioner. Databasdumpen växte från 20 kB till 171 kB när innehåll lades till.

**Återställning från backup efter riv och res**

Den 30/11 revs hela miljön med `riv-allt.sh`. Den 2/12 byggdes den upp igen från repot med `bygg-allt.sh`, med ny databas, ny EFS och ny lastbalanserare. Därefter återställdes portalen från backupen i S3 med bash `V49/aterstall.sh`:

```
Aterstaller fran s3://nordvik-backup-00aughar-01 till http://nordvik-alb-275263320.eu-north-1.elb.amazonaws.com via webbservern 10.20.1.71
07:48:03  Dump: s3://nordvik-backup-00aughar-01/db/nordvik-db-20261130-102704.sql.gz
07:48:05  Innan: 1 inlagg
07:48:07  Databasen inlast
07:48:07  Byter http://nordvik-alb-275511447.eu-north-1.elb.amazonaws.com -> http://nordvik-alb-275263320.eu-north-1.elb.amazonaws.com
Table   Column  Replacements    Type
wp_options      option_value    2       PHP
wp_posts        post_content    4       SQL
wp_posts        guid    9       SQL
wp_users        user_url        1       SQL
Success: Made 16 replacements.
07:48:09  Administratorens losenord satt fran Secrets Manager
07:48:10  Filer aterstallda: 3 st
07:48:11  Efter: 2 inlagg
ID      post_title      post_date
6       Test inlägg Nordvik Fastigheter 2026-11-30 10:26:18
1       Hello world!    2026-11-30 09:46:07
```
![alt text](<WP inlägg uppe från backup.png>)

Testinlägget från 30/11 och dess bild finns tillbaka i en helt ny miljö. Backupen överlevde att databasen, EFS och servrarna revs, eftersom den ligger i en egen stack som inte rivs. Skriptet gör tre saker som en återställning kräver:

- **Byter lastbalanserarens adress**. Den nya miljön har en ny ALB-adress, och WordPress sparar adressen i innehållet, till exempel i bildlänkar. 16 förekomster byttes.
- **Sätter administratörens lösenord från den nya miljöns Secrets Manager**, eftersom det gamla lösenordet försvann med datastacken.
- **Kör allt på webbservern med dess IAM-roll**. Inga lösenord eller nycklar skickas från min dator.

Återställningen tog åtta sekunder. Det visar att backupen inte bara finns, utan också går att använda, vilket är det som räknas om databasen eller filerna skulle gå förlorade.


## Delmoment 5, IaC

Grundlösningen består av sju CloudFormation-stackar: sex i eu-north-1 och kontostacken i us-east-1. Till det kommer `nordvik-fargate`, en fristående PoC-stack i `V49/fargate-poc` som inte behövs för att lösningen ska fungera (se Delmoment 8). Allt ligger i V49 och versionshanteras i GitHub:

| Stack | Innehåll | Rivs med riv-allt.sh |
|---|---|---|
| `nordvik-konto` | IAM-grupper, användare, MFA- och regionpolicy, budget. Ligger i us-east-1, se nedan. | Nej, gäller kontot |
| `nordvik-backup` | Backup-bucketen | Nej, backuperna ska finnas kvar |
| `nordvik-natverk` | VPC, subnät, routing, NACL, säkerhetsgrupper, endpoint, flow logs | Ja |
| `nordvik-data` | RDS, EFS, hemligheter | Ja |
| `nordvik-webb` | Webbrollen, agentens konfiguration, log groups, bastion | Ja |
| `nordvik-skala` | ALB, launch template, Auto Scaling, schemaläggning, backupjobbet | Ja |
| `nordvik-overvakning` | SNS, larm, dashboard, loggfrågor, sajtkoll | Ja |
| `nordvik-fargate` | Proof of concept: WordPress på ECS Fargate bakom samma ALB, med viktad routing (se Delmoment 8) | Ja, först |

Kontostacken deployas i us-east-1, eftersom resurstypen `AWS::Budgets::Budget` inte finns i CloudFormation i eu-north-1. Det påverkar inte kravet att all data ska ligga i Sverige: IAM och Budgets är globala tjänster för hela kontot och lagrar inga hyresgästdata. Alla resurser med Nordviks data ligger i eu-north-1.

Stackarna hänger ihop med `Export` och `ImportValue`. De byggs i ordning med `bygg-allt.sh` och rivs i omvänd ordning med `riv-allt.sh`, som först kontrollerar att det finns en databasbackup. Ändringar görs med `andring.sh`, som visar ett change set innan något körs.

Allt som skiljer sig mellan miljöer är parametrar: prefix, `AdminCidr`, miljö (`prod` eller `test`), instanstyp, min och max, CPU-mål, golvet vid månadsskiftet, larmtrösklar, budgetbelopp och e-postadress. E-postadressen anges vid körning och finns inte i repot.

**Bevis:**

```text
--------------------------------------------------------------------------------
|                                DescribeStacks                                |
+----------------------+------------------+------------------------------------+
|  nordvik-overvakning |  CREATE_COMPLETE |  2026-11-30T09:46:52.683000+00:00  |
|  nordvik-skala       |  CREATE_COMPLETE |  2026-11-30T09:42:14.339000+00:00  |
|  nordvik-webb        |  CREATE_COMPLETE |  2026-11-30T09:39:06.828000+00:00  |
|  nordvik-data        |  CREATE_COMPLETE |  2026-11-30T09:23:56.045000+00:00  |
|  nordvik-natverk     |  CREATE_COMPLETE |  2026-11-30T09:07:17.183000+00:00  |
|  nordvik-backup      |  CREATE_COMPLETE |  2026-11-30T09:06:35.049000+00:00  |
+----------------------+------------------+------------------------------------+
-----------------------------------------
|            DescribeStacks             |
+---------------------------------------+
|  nordvik-konto                        |
|  CREATE_COMPLETE                      |
|  us-east-1 (IAM och budget, globala)  |
+---------------------------------------+
Exports mellan stackarna: 31

--- Parametrar i natverksstacken (AdminCidr styr administrativ atkomst)
----------------------------------------------
|               DescribeStacks               |
+-----------------------+--------------------+
|  PublicACidr          |  10.20.1.0/24      |
|  AdminCidr            |  <min-ip>/32       |
|  VpcCidr              |  10.20.0.0/16      |
|  PrivateBCidr         |  10.20.12.0/24     |
|  PublicBCidr          |  10.20.2.0/24      |
|  PrivateACidr         |  10.20.11.0/24     |
|  FlowLogRetentionDays |  14                |
|  Prefix               |  nordvik           |
+-----------------------+--------------------+
```

## Delmoment 6, Skalbarhet och tillgänglighet

| Inställning | Värde | Motivering |
|---|---|---|
| Zoner | eu-north-1a och 1b | ALB, servrar, EFS och RDS finns i båda |
| Min | 2 | En server per zon. Normaltrafiken på 10–20 klarar en server ensam, så portalen svarar även om en zon faller. |
| Max | 6 | 120 besökare / cirka 21 per server vid 50 % CPU |
| Target tracking | Medel-CPU 50 % | Marginal till 70 %, där en t3.micro enligt Nordviks mätning börjar bli överbelastad, medan nya servrar startar på cirka 5 minuter |
| Schemalagd skalning | Min 4 från den 25:e kl 06:00 till den 3:e kl 01:00 | Toppen är känd i förväg. Servrarna är igång innan hyresgästerna kommer, i stället för att target tracking reagerar när CPU redan har stigit. |
| Health check | ELB, `/wp-login.php`, var 15:e sekund | En server som lever men inte kan nå databasen räknas som sjuk och ersätts |
| Rullande utrullning | En server i taget, väntar på cfn-signal | En ny version av launch templaten rullas ut utan avbrott |

**Robusthetstest.** `testa-robusthet.sh` frågar portalen var 10:e sekund medan:
- en server avslutas och gruppen ersätter den
- zon a tas bort från gruppen och servrarna flyttas till zon b
- databasen gör failover till standby i den andra zonen

**Bevis:**

```text
-----------------------------------------------
|          DescribeAutoScalingGroups          |
+----------------+----------------------------+
|  Desired       |  2                         |
|  Grace         |  600                       |
|  Halsokontroll |  ELB                       |
|  Max           |  6                         |
|  Min           |  2                         |
|  Zoner         |  eu-north-1b, eu-north-1a  |
+----------------+----------------------------+

--- Target tracking
--------------------------------------------------------------------------------------------------------------
|                                              DescribePolicies                                              |
+----------------------------------------------+------------------------+----------------------------+-------+
|  nordvik-skala-CpuScalingPolicy-qExoacHIiq56 |  TargetTrackingScaling |  ASGAverageCPUUtilization  |  50.0 |
+----------------------------------------------+------------------------+----------------------------+-------+

--- Schemalagd skalning infor manadsskiftet
---------------------------------------------------------------------------------------------------
|                                    DescribeScheduledActions                                     |
+----------------------------+-------------+-------------------+----+-----------------------------+
|  nordvi-PeakE-KW0EW84PGEVF |  0 1 3 * *  |  Europe/Stockholm |  2 |  2026-12-03T00:00:00+00:00  |
|  nordvi-PeakS-VRDLXGT2V1KC |  0 6 25 * * |  Europe/Stockholm |  4 |  2026-12-25T05:00:00+00:00  |
+----------------------------+-------------+-------------------+----+-----------------------------+

--- Mal i target groupen
--------------------------------------------
|           DescribeTargetHealth           |
+----------------------+-------+-----------+
|  i-0bbf19e012c6f464d |  None |  healthy  |
|  i-060e057aae963187b |  None |  healthy  |
+----------------------+-------+-----------+

--- Lastbalanserarens zoner
---------------------------------------------
|           DescribeLoadBalancers           |
+--------------+----------------------------+
|  eu-north-1b |  subnet-0091c69d72681e0e9  |
|  eu-north-1a |  subnet-041f5e3634268221b  |
+--------------+----------------------------+
```

**Test: en server avslutas** (`bash V49/testa-robusthet.sh server`)

| Tid | Händelse |
|---|---|
| 11:41:30 | `i-060e057aae963187b` i zon b avslutas utan förvarning |
| 11:41:33–11:41:49 | Två enstaka anrop till versionssidan misslyckas (502 och timeout), eftersom lastbalanseraren fortfarande skickar trafik till den avslutade servern tills health checken märker felet. `wp-login.php` svarar 200 i båda kontrollerna. |
| 11:42:00 | All trafik går till `i-0bbf...` i zon a |
| 11:42:38 | Auto Scaling registrerar att servern är borta och startar en ersättare, `i-0390649de590f3a45`, i samma zon |
| 11:44:50 | Ersättaren är installerad, healthy och tar emot trafik. Cirka 3 minuter och 20 sekunder från avslut till två servrar igen. |
| 11:45–11:55 | Trafiken fördelas på båda servrarna och båda zonerna, och portalen svarar 200 i varje kontroll |

```text
11:41:30  Avslutar i-060e057aae963187b
shutting-down

11:41:33  wp-login 200  i drift 2  |  502 Bad Gateway
11:41:49  wp-login 200  i drift 2  |  INGET SVAR
11:42:00  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:42:11  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:42:23  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:42:34  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:42:45  wp-login 200  i drift 1  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:42:56  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:43:08  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:43:19  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:43:30  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:43:42  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:43:53  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:44:05  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:44:16  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:44:28  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:44:39  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:44:50  wp-login 200  i drift 2  |  Nordvik v1 - i-0390649de590f3a45 - eu-north-1b
11:45:02  wp-login 200  i drift 2  |  Nordvik v1 - i-0390649de590f3a45 - eu-north-1b
...           (portalen svarar 200 hela tiden, trafiken fordelas pa i-0bbf... och i-0390...)
11:54:39  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:54:51  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
11:55:02  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
---------------------------------------------------------------------------------------------------------
|                                       DescribeScalingActivities                                       |
+-----------------------------------+-------------+-----------------------------------------------------+
|  2026-11-30T10:42:40.621000+00:00 |  Successful |  Launching a new EC2 instance: i-0390649de590f3a45  |
|  2026-11-30T10:42:38.864000+00:00 |  Successful |  Terminating EC2 instance: i-060e057aae963187b      |
|  2026-11-30T09:44:34.293000+00:00 |  Successful |  Launching a new EC2 instance: i-060e057aae963187b  |
+-----------------------------------+-------------+-----------------------------------------------------+
```

Portalen fortsatte att svara under hela testet. De två misslyckade anropen i början beror på att servern avslutades direkt via EC2, som vid ett hårdvarufel. Lastbalanseraren märker det först när health checken har misslyckats. Vid en vanlig inskalning avregistrerar Auto Scaling servern från target groupen först och väntar 30 sekunder (deregistration delay), så att pågående anrop hinner klart. Gruppen ersatte servern i rätt zon, så att portalen åter fanns i båda zonerna.

**Test: databasens zon faller bort** (`bash V49/testa-robusthet.sh databas`)

Före testet låg primären i eu-north-1b och standby i eu-north-1a. `reboot-db-instance --force-failover` gör samma sak som när primärens zon slutar fungera: standby tar över.

```text
12:00:47  Failover: standby i andra zonen tar over
rebooting
12:00:49  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
12:01:01  wp-login 500  i drift 2  |  Nordvik v1 - i-0390649de590f3a45 - eu-north-1b
12:01:12  wp-login 200  i drift 2  |  Nordvik v1 - i-0390649de590f3a45 - eu-north-1b
12:01:23  wp-login 200  i drift 2  |  Nordvik v1 - i-0390649de590f3a45 - eu-north-1b
...       (200 i varje kontroll fram till 12:07:26)
```

RDS händelselogg (UTC, svensk tid +1):

```text
|  2026-11-30T11:00:53.659000+00:00 |  Multi-AZ instance failover started.                |
|  2026-11-30T11:01:06.283000+00:00 |  DB instance restarted                              |
|  2026-11-30T11:01:17.408000+00:00 |  Multi-AZ instance failover completed               |
|  2026-11-30T11:01:17.408000+00:00 |  The user requested a failover of the DB instance.  |
```

Efter testet:

```text
|DescribeDBInstances|
+-------------------+
|  available        |
|  eu-north-1a      |   <- primär, var standby
|  eu-north-1b      |   <- ny standby
+-------------------+
```

Failovern tog 24 sekunder (12:00:53 till 12:01:17). Under den tiden svarade portalen 500 i en kontroll, eftersom WordPress inte nådde databasen. Därefter svarade den 200 igen utan att något ändrades på webbservrarna. Endpointen `nordvik-db...rds.amazonaws.com` är densamma och pekar nu på den nya primären i zon a. Primären och standby har bytt zon, så databasen klarar att en zon faller bort. Ett fel som bara varar 24 sekunder ger inget larm. `nordvik-5xx` kräver 10 fel på 5 minuter och `nordvik-sajtkoll` två missade kontroller i rad, så tillfälliga avbrott väcker inte driften i onödan.

**Test: en hel zon faller bort för webbservrarna** (`bash V49/testa-robusthet.sh zon`)

Gruppen fick bara använda subnätet i zon b, som om zon a hade slutat fungera. Efter tio minuter lades zon a tillbaka.

| Tid | Händelse |
|---|---|
| 12:16:43 | Zon a tas bort från gruppen |
| 12:16:57 | Tre servrar i drift: gruppen startar ersättaren i zon b innan servern i zon a avslutas |
| 12:17:08 | All trafik går till zon b. Servern i zon a är borta. |
| 12:19:58 | Den nya servern `i-0bbc31b3f48273560` i zon b tar emot trafik. Två servrar, båda i zon b. |
| 12:28:03 | Zon a läggs tillbaka |
| 12:29:59 | Gruppen sprider sig igen: en ny server `i-07b13f88ff22f80e3` i zon a tar emot trafik |

```text
12:16:43  Zon a 'faller bort': gruppen far bara anvanda subnatet i zon b
12:16:46  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
12:16:57  wp-login 200  i drift 3  |  Nordvik v1 - i-0bbf19e012c6f464d - eu-north-1a
12:17:08  wp-login 200  i drift 2  |  Nordvik v1 - i-0390649de590f3a45 - eu-north-1b
...
12:19:58  wp-login 200  i drift 2  |  Nordvik v1 - i-0bbc31b3f48273560 - eu-north-1b
12:20:09  wp-login 200  i drift 2  |  Nordvik v1 - i-0390649de590f3a45 - eu-north-1b
...       (200 i varje kontroll, bara zon b)
12:27:52  wp-login 200  i drift 2  |  Nordvik v1 - i-0390649de590f3a45 - eu-north-1b
+---------------------+---------------+-------------+
|  i-0390649de590f3a45|  eu-north-1b  |  InService  |
|  i-0bbc31b3f48273560|  eu-north-1b  |  InService  |
+---------------------+---------------+-------------+
12:28:03  Zon a tillbaka
...
12:29:59  wp-login 200  i drift 2  |  Nordvik v1 - i-07b13f88ff22f80e3 - eu-north-1a
```

Portalen svarade 200 i alla 85 kontroller, utan ett enda misslyckat anrop. Skillnaden mot servertestet är att Auto Scaling själv tog bort servern i zon a, och då avregistreras den från target groupen först. När zonen kom tillbaka spred gruppen automatiskt ut sig över båda zonerna igen (AZ rebalancing). Lastbalanseraren behöll sin nod i båda zonerna och skickade trafiken vidare till servrarna i zon b under hela testet.


**Lasttest: månadsskiftet simuleras** (`bash V49/lasttest.sh 15`)

`lasttest.sh` belastar CPU:n på webbservrarna med `yes` i 15 minuter, ungefär som när 120 hyresgäster loggar in samtidigt.

| Tid | Händelse |
|---|---|
| ca 12:57 | Lasttestet startar på båda servrarna |
| 13:00:14 | Target trackings larm `AlarmHigh` går, och medel-CPU ligger över målet 50 % |
| 13:00:19 | Gruppen startar två nya servrar: **2 → 4** |
| 13:01:14 | `nordvik-cpu-hog` går till ALARM (CPU över 70 % i 5 min), och mail skickas till driften |
| 13:06:22 | CPU är fortfarande hög, och gruppen startar två till: **4 → 6**, alltså max |
| 13:09:14 | `nordvik-cpu-hog` tillbaka till OK |
| 13:13:14 | `AlarmHigh` tillbaka till OK, lasten är borta |
| 13:21:22 | `nordvik-kapacitet` går till ALARM: gruppen har stått på max 6 i 15 minuter, och mail skickas |
| 13:27:27 | Target trackings `AlarmLow` går, och gruppen börjar skala in: **6 → 5** |
| 13:28:22 | `nordvik-kapacitet` tillbaka till OK |
| 13:32–13:42 | En server i taget avslutas var 5:e minut: **5 → 4 → 3 → 2** |

```text
Larmhistorik
|  2026-11-30T13:28:22  |  nordvik-kapacitet                       |  Alarm updated from ALARM to OK  |
|  2026-11-30T13:27:27  |  TargetTracking-nordvik-web-asg-AlarmLow |  Alarm updated from OK to ALARM  |
|  2026-11-30T13:21:22  |  nordvik-kapacitet                       |  Alarm updated from OK to ALARM  |
|  2026-11-30T13:13:14  |  TargetTracking-nordvik-web-asg-AlarmHigh|  Alarm updated from ALARM to OK  |
|  2026-11-30T13:09:14  |  nordvik-cpu-hog                         |  Alarm updated from ALARM to OK  |
|  2026-11-30T13:01:14  |  nordvik-cpu-hog                         |  Alarm updated from OK to ALARM  |
|  2026-11-30T13:00:14  |  TargetTracking-nordvik-web-asg-AlarmHigh|  Alarm updated from OK to ALARM  |
|  2026-11-30T12:58:56  |  TargetTracking-nordvik-web-asg-AlarmLow |  Alarm updated from ALARM to OK  |

Skalningsaktiviteter (UTC, svensk tid +1)
|  2026-11-30T12:42:48  |  Terminating EC2 instance: i-0390649de590f3a45      |
|  2026-11-30T12:37:57  |  Terminating EC2 instance: i-008c87e436fdec2a4      |
|  2026-11-30T12:32:35  |  Terminating EC2 instance: i-028578ceeb4dfad11      |
|  2026-11-30T12:27:34  |  Terminating EC2 instance: i-06e45d22ebac082de      |
|  2026-11-30T12:06:22  |  Launching a new EC2 instance: i-0be51a1487cea642c  |
|  2026-11-30T12:06:22  |  Launching a new EC2 instance: i-06e45d22ebac082de  |
|  2026-11-30T12:00:19  |  Launching a new EC2 instance: i-008c87e436fdec2a4  |
|  2026-11-30T12:00:19  |  Launching a new EC2 instance: i-028578ceeb4dfad11  |
```

![alt text](<lasttest resultat dashboard.png>)

**Vad testet visar:**
- **Gruppen skalar ut och stannar vid taket.** Den gick från 2 till 6 servrar inom 6 minuter och aldrig över 6, så kostnaden har ett tak även vid en topp.
- **Båda sorternas larm fungerar.** Target trackings larm ändrade antalet servrar, och våra larm skickade mail till driften. `nordvik-kapacitet` gick på riktigt, utan test: gruppen stod på max och kunde inte skala mer. Det är signalen till Nordvik att höja MaxSize eller byta till t3.small om månadsskiftet växer.
- **Inskalningen är försiktig.** En server i taget var 5:e minut, så gruppen inte krymper för tidigt om lasten kommer tillbaka.
- **Minnet låg stilla** när CPU låg nära 100 %. Varje resurs måste mätas för sig.

Testet belastade bara de två ursprungliga servrarna, eftersom `yes` körs lokalt och inte via lastbalanseraren. Nya servrar räknas inte in i medelvärdet förrän de har värmts upp (`EstimatedInstanceWarmup` 300 s), så gruppen såg fortfarande hög CPU och fortsatte till max. Med riktiga besökare fördelar ALB:n trafiken på alla servrar, så att medel-CPU sjunker när nya servrar kommer in, och gruppen stannar troligen på 4–5. Med golvet på 4 vid månadsskiftet är de redan igång.

## Delmoment 7, Central monitorering

**CloudWatch-agenten** installeras av user data på varje server. Konfigurationen ligger i Parameter Store (`AmazonCloudWatch-nordvik`) och samlar minne och disk per grupp och skickar fem loggar från servrarna. Tillsammans med flow logs och sajtkollen finns sju log groups:

| Log group | Innehåll |
|---|---|
| `/nordvik/httpd/access` | Alla besök |
| `/nordvik/httpd/error` | Apaches och PHP:s fel |
| `/nordvik/cloud-init` | Hur servern installerade sig, finns kvar när servern är borta |
| `/nordvik/backup` | Varje backup |
| `/nordvik/secure` | SSH-inloggningar |
| `/nordvik/vpc-flowlogs` | Nekad trafik i VPC:t |
| `/aws/lambda/nordvik-sajtkoll` | Sajtkollen |

Alla log groups skapas i stackarna med lagringstid, så att loggarna inte sparas för alltid.

**Larmen** skickas till SNS-topicet `nordvik-driftlarm` och vidare till Nordviks driftmejl:

| Larm | Villkor | Typ | Varför |
|---|---|---|---|
| `nordvik-cpu-hog` | Medel-CPU i gruppen > 70 % i 5 min | Orsak | Nordviks krav. Skalningen hänger inte med eller gruppen står på max. |
| `nordvik-minne` | Minne > 80 %, värsta servern | Orsak | Nordviks krav |
| `nordvik-disk` | Disk > 80 %, värsta servern | Orsak | Nordviks krav |
| `nordvik-unhealthy` | Minst en sjuk server i 3 min | Symptom | Om det återkommer är felet i templaten eller databasen |
| `nordvik-5xx` | ≥ 10 serverfel på 5 min | Symptom | Hyresgästerna får fel. Inget OK-mail, eftersom fel som kommer och går annars ger brus. |
| `nordvik-sajtkoll` | Portalen svarar inte utifrån två gånger i rad | Symptom | Det hyresgästerna faktiskt ser |
| `nordvik-kapacitet` | Gruppen på max 6 servrar i 15 min | Orsak | Automatiken räcker inte, och en människa behöver ta ställning |
| `nordvik-backup` | Ingen lyckad backup på ett dygn | Drift | Kravet på backup i 30 dagar. Saknad data räknas som fel. |
| `nordvik-db-cpu` | Databasens CPU > 80 % i 15 min | Orsak | Webbservrarna skalar, databasen gör det inte |
| `nordvik-db-lagring` | Under 2 GB ledigt | Orsak | Databasen växer med 100 MB i månaden |

Varje larm har en beskrivning som säger vad mottagaren ska göra.

**Dashboarden `nordvik-drift`** har larmen överst, och under dem CPU, minne och disk, friska servrar, förfrågningar och 5xx, svarstid, antal servrar mot max, databasen, backup och svar per statuskod.

**Bevis:**

```text
--- Larm
-----------------------------------------------------------------------------------------------------------------------
|                                                   DescribeAlarms                                                    |
+--------------------+-----+----------------------------+----------+---------------------------------+----------------+
|  nordvik-5xx       |  OK |  HTTPCode_Target_5XX_Count |  Sum     |  GreaterThanOrEqualToThreshold  |  10.0          |
|  nordvik-backup    |  OK |  BackupOk                  |  Maximum |  LessThanThreshold              |  1.0           |
|  nordvik-cpu-hog   |  OK |  CPUUtilization            |  Average |  GreaterThanThreshold           |  70.0          |
|  nordvik-db-cpu    |  OK |  CPUUtilization            |  Average |  GreaterThanThreshold           |  80.0          |
|  nordvik-db-lagring|  OK |  FreeStorageSpace          |  Minimum |  LessThanThreshold              |  2147483648.0  |
|  nordvik-disk      |  OK |  disk_used_percent         |  Maximum |  GreaterThanThreshold           |  80.0          |
|  nordvik-kapacitet |  OK |  GroupInServiceInstances   |  Minimum |  GreaterThanOrEqualToThreshold  |  6.0           |
|  nordvik-minne     |  OK |  mem_used_percent          |  Maximum |  GreaterThanThreshold           |  80.0          |
|  nordvik-sajtkoll  |  OK |  Available                 |  Minimum |  LessThanThreshold              |  1.0           |
|  nordvik-unhealthy |  OK |  UnHealthyHostCount        |  Maximum |  GreaterThanOrEqualToThreshold  |  1.0           |
+--------------------+-----+----------------------------+----------+---------------------------------+----------------+

--- Prenumeration pa driftlarmen (ska vara bekraftad)
-------------------------------------------------------------------------------------------------------------------------------------
|                                                     ListSubscriptionsByTopic                                                      |
+-------+---------------------------+-----------------------------------------------------------------------------------------------+
|  email|  <e-post> |  arn:aws:sns:eu-north-1:xxxxxxxxxxxx:nordvik-driftlarm:d4362216-6567-4c27-b75f-ef5c7a8d5d93   |
+-------+---------------------------+-----------------------------------------------------------------------------------------------+

--- Matvarden fran CloudWatch-agenten for hela gruppen
------------------------------------------
|               ListMetrics              |
+--------------------+-------------------+
|  disk_used_percent |  nordvik-web-asg  |
|  mem_used_percent  |  nordvik-web-asg  |
+--------------------+-------------------+

--- Log groups med lagringstid
---------------------------------------------
|             DescribeLogGroups             |
+-------------------------------+-----+-----+
|  /aws/lambda/nordvik-sajtkoll |  30 |  0  |
|  /nordvik/backup              |  30 |  0  |
|  /nordvik/cloud-init          |  30 |  0  |
|  /nordvik/httpd/access        |  30 |  0  |
|  /nordvik/httpd/error         |  30 |  0  |
|  /nordvik/secure              |  30 |  0  |
|  /nordvik/vpc-flowlogs        |  14 |  0  |
+-------------------------------+-----+-----+

--- Log streams i access-loggen, en per server
-------------------------
|  DescribeLogStreams   |
+-----------------------+
|  i-060e057aae963187b  |
|  i-0bbf19e012c6f464d  |
+-----------------------+

--- Sajtkollen (Lambda), kord nu
{"ok": 1, "ms": 49, "url": "http://nordvik-alb-275511447.eu-north-1.elb.amazonaws.com/wp-login.php"}

--- Budget
------------------------------------------------------------
|                      DescribeBudgets                     |
+-----------------------+--------+------+----------+-------+
|  nordvik-manadsbudget |  120.0 |  USD |  MONTHLY |  0.0  |
+-----------------------+--------+------+----------+-------+
-------------------------------------------------
|        DescribeNotificationsForBudget         |
+-------------+----------------+--------+-------+
|  ACTUAL     |  GREATER_THAN  |  80.0  |  None |
|  FORECASTED |  GREATER_THAN  |  100.0 |  None |
+-------------+----------------+--------+-------+
```

Utdata från `bash V49/testa-larm.sh`:

```
nordvik-cpu-hog ar satt till ALARM. Ett mail fran 'Nordvik driftlarm' kommer inom nagon minut.
------------------------------------------------------------------------------------
|                               DescribeAlarmHistory                               |
+-----------------------------------+----------------------------------------------+
|  2026-11-30T11:33:37.118000+01:00 |  Alarm updated from OK to ALARM              |
|  2026-11-30T10:48:00.284000+01:00 |  Alarm updated from INSUFFICIENT_DATA to OK  |
+-----------------------------------+----------------------------------------------+
```

Larmmailet från testet:

![Larmmail nordvik-cpu-hog](<Test av larm.png>)

```text
Ämne: ALARM: "nordvik-cpu-hog" in EU (Stockholm)
Från: Nordvik driftlarm <no-reply@sns.amazonaws.com>
Alarm Name: nordvik-cpu-hog
Description: Medel-CPU i gruppen over 70 procent i 5 minuter. Skalningen hanger inte med eller
             gruppen star pa max 6. Titta pa gruppens Activity och larmet nordvik-kapacitet.
State Change: OK -> ALARM
Reason for State Change: Test av larmkedjan till Nordviks driftmejl, inget fel i miljon
Timestamp: Monday 30 November, 2026 10:33:37 UTC (11:33:37 svensk tid)
AWS Account: xxxxxxxxxxxx
Threshold: GreaterThanThreshold 70.0 for at least 1 of the last 1 period(s) of 300 seconds
Monitored Metric: AWS/EC2 CPUUtilization, [AutoScalingGroupName = nordvik-web-asg], 300 seconds, Average
State Change Actions: OK och ALARM -> nordvik-driftlarm
```

Mailet visar hela kedjan: larmet på gruppen, SNS-topicet `nordvik-driftlarm` och prenumerationen. Tröskeln är Nordviks krav (70 % i 5 minuter), och beskrivningen säger vad driften ska göra.

**Sökbara loggar.** Frågorna är sparade som kod (`AWS::Logs::QueryDefinition`) och ligger under **Saved queries → nordvik** i Log Analytics.

`nordvik/forfragningar-per-server`, senaste timmen:

![alt text](<Logs förfrågningar per server.png>)

```text
filter @message not like /ELB-HealthChecker/ | stats count(*) as antal by @logStream | sort antal desc

@logStream            antal
i-0390649de590f3a45   204
i-0bbf19e012c6f464d   100     <- avslutad i zontestet 12:16
i-0bbc31b3f48273560    56     <- startad och avslutad under zontestet
i-07b13f88ff22f80e3    16     <- startad 12:29 när zon a kom tillbaka
```

Två av de fyra servrarna finns inte längre, men deras loggar går fortfarande att söka i. Det är kärnan i varför loggningen måste vara central i en miljö där Auto Scaling byter servrar.

**Dashboarden `nordvik-drift`** efter alla tester (senaste timmen):

![alt text](Dashboard.png)

Alla tio larm står i OK. Testerna syns i graferna:
- **Friska och sjuka servrar:** två dippar i friska servrar och två toppar i sjuka, kring 12:17 och 12:28. Det är zontestet, när servern i zon a togs bort och när gruppen sedan bytte ut en server för att sprida sig över båda zonerna igen.
- **Förfrågningar och 5xx:** en enda punkt med 5xx kl. 12:00, alltså databasens failover.
- **Svar per statuskod:** 421 svar med 200 och ett enda 500, samma failover.
- **Antal servrar** låg på 2 hela tiden, långt under max 6, och CPU låg kring 2 %, långt under larmgränsen på 70 %.
- **Backup:** värdet 1, alltså lyckad backup.

## Delmoment 8, Cloud native

**Det Nordvik redan har lämnat över till AWS:**

| Del | Tjänst | Vad Nordvik slipper |
|---|---|---|
| Databasen | RDS Multi-AZ | Installation, patchning, backup och failover |
| Filerna | EFS | Diskar som blir fulla, och att synka mellan servrar |
| Hemligheterna | Secrets Manager | Lösenord i filer |
| Lastbalansering och skalning | ALB och Auto Scaling | Att starta och byta servrar för hand |
| Backup | S3 med livscykelregler | Att städa bort gamla backuper |
| Sajtkollen | Lambda | En server för ett jobb på under en sekund |

Det som återstår att sköta på servernivå är webbservrarna: operativsystem, paket, agent och AMI. Det är precis det Nordvik vill minska.

**Strategi i steg:**

| Steg | Vad | Tjänster | Status |
|---|---|---|---|
| 0 | Data, filer, hemligheter, lastbalansering och skalning hanteras av AWS | RDS, EFS, Secrets Manager, ALB, Auto Scaling, S3 | Klart |
| 1 | Små jobb körs serverless | Lambda, EventBridge | Klart: sajtkollen |
| 2 | WordPress körs som container | ECR, ECS, Fargate | Rekommenderat nästa steg. Proof of concept genomfört, se nedan. |
| 3 | Fler händelsestyrda jobb, till exempel att förminska bilder när en hyresgäst laddar upp | Lambda, S3 | Kräver att uppladdningar hamnar i S3 |

Varje steg tas först när det föregående har mätvärden, loggar och larm.

**Valet: webbservrarna till containrar på ECS Fargate.** Webbservrarna är den enda del som fortfarande kräver serverunderhåll. WordPress körs hela dagen och kan packas i en container som den är. Lambda hade krävt att portalen skrevs om.

**Flytten:**
1. En Dockerfile från den officiella avbilden `wordpress`, lagrad i ECR som `nordvik-wordpress`.
2. En task definition med samma EFS för `wp-content`, samma hemligheter via `secrets` och loggar med `awslogs`, så att agenten inte behövs.
3. En ECS-service med två tasks i två zoner och en ny target group med target type `ip` på samma ALB.
4. Application Auto Scaling med samma princip: 2–6 tasks, CPU 50 % och schemalagd skalning vid månadsskiftet.
5. Övergång utan avbrott med viktad routing i listenern, först 90/10 och sedan 0/100. Därefter tas Auto Scaling-gruppen, launch templaten och bastion bort, och ECS Exec ersätter SSH.

RDS, EFS, S3, larmen på ALB:n och sajtkollen påverkas inte.

| | Bättre | Sämre eller svårare |
|---|---|---|
| **Skalbarhet** | En task startar på sekunder i stället för cirka 5 minuter. Månadsskiftet hanteras snabbare. | Fast CPU och minne per task. Fel storlek märks först under last. |
| **Kostnad** | Bastion behövs inte, och en publik IPv4-adress försvinner | Fargate tar betalt för tilldelad kapacitet. Med 0,5 vCPU och 1 GB per task blir webbdelen cirka 50 USD med månadsskiftet, och totalen cirka 135 USD, över Nordviks tak. Med 0,25 vCPU och 0,5 GB blir totalen cirka 110 USD. |
| **Drift** | Inget operativsystem att patcha och ingen agent. Samma avbild i test och drift. | Nytt att lära: Dockerfile, ECR och en bygg- och utrullningskedja |

Beräkningen bakom siffrorna:

```text
Fargate i Stockholm: 0,0445 USD per vCPU-timme och 0,0049 USD per GB-timme
0,25 vCPU + 0,5 GB = 0,0136 USD per timme och task
2 tasks × 730 h = 19,82 · månadsskiftet, 2 extra tasks × 192 h = 5,21 · totalt 25,03
Bort: webbservrar 15,77 + EBS 1,34 + månadsskiftet 4,50 + bastion 8,55 + en IPv4-adress 3,65 = 33,81
118,60 − 33,81 + 25,03 ≈ 110 USD per månad
(0,5 vCPU + 1 GB: 2 × 730 h × 0,0272 + 2 × 192 h × 0,0272 ≈ 50, totalt ≈ 135 USD)
```

**Rekommendation:** flytta webbservrarna till Fargate, eftersom det tar bort serverunderhållet, som är Nordviks uttalade mål. Gör det i två steg. Lasttestet i proof of concept-avsnittet nedan visade att 0,25 vCPU per task inte räcker för månadsskiftets topp utan sidcache. Därför läggs först en sidcache in framför WordPress och testas igen. Om små tasks då räcker blir kostnaden cirka 110 USD och ryms i budgeten. Om de inte räcker krävs 0,5 vCPU och cirka 135 USD, och då är det ett beslut för Nordvik om minskat underhåll är värt en högre budget.

### Proof of concept: steg 2 genomfört i liten skala

![alt text](arkitektur-fargate-poc.png)
 
För att pröva rekommendationen i praktiken byggdes steg 2 som en egen stack, `nordvik-fargate.yaml`, ovanpå den befintliga miljön den 3/12. Grundlösningen ändrades inte, förutom att skalstacken nu exporterar lyssnaren och target groupen. Testet kördes från en separat testmapp, V49-fargate, för att inte påverka grundlösningen. Filerna ligger nu i V49/fargate-poc, med en README som visar hur de körs.
 
| Steg i flyttplanen | Genomfört |
|---|---|
| Container från officiell avbild | `wordpress:php8.3-apache`, hämtad via ECR Public |
| Samma EFS och hemligheter | EFS på `wp-content` med TLS. Databasens användare och lösenord hämtas från Secrets Manager av ECS (`secrets`) och syns inte i task-definitionen. |
| Rekommenderad storlek | **0,25 vCPU och 0,5 GB** per task |
| Två tasks i två zoner | En i eu-north-1a och en i eu-north-1b, med samma `web-sg` |
| Samma ALB, target type `ip` | `nordvik-fargate-tg` och en viktad lyssnarregel |
| Application Auto Scaling | 2–6 tasks, CPU 50 % och samma schema för månadsskiftet |
| ECS Exec i stället för bastion | Task-rollen får bara ECS Exec |
| Loggar utan agent | `awslogs` till `/nordvik/fargate` |
 
Två nya roller med snävt avgränsad behörighet: en **execution role**, där ECS får hämta avbilden, skriva loggar och läsa *bara* databasens hemlighet, och en **task role**, där containern bara får ECS Exec, eftersom WordPress inte anropar några AWS-tjänster.
 
**Steg 5a, 50/50** (`bash V49-fargate/testa-fargate.sh`):
 
```text
=== Tjansten ===
|  Kor      |  2                                                                         |
|  Onskat   |  2                                                                         |
|  Startlage|  FARGATE                                                                   |
|  Status   |  ACTIVE                                                                    |
=== Tasks, en per zon ===
|  58cb56b59fe44df8870314d44120d0b5 |  eu-north-1b |  RUNNING |  256 |  512  |
|  a269f85d466644c891c6eac059ef048f |  eu-north-1a |  RUNNING |  256 |  512  |
=== Storlek och roller i task-definitionen ===
|  Avbild       |  public.ecr.aws/docker/library/wordpress:php8.3-apache           |
|  CPU          |  256                                                             |
|  ExecutionRole|  arn:aws:iam::xxxxxxxxxxxx:role/nordvik-fargate-execution-role   |
|  Hemligheter  |  WORDPRESS_DB_USER, WORDPRESS_DB_PASSWORD                        |
|  Minne        |  512                                                             |
|  TaskRole     |  arn:aws:iam::xxxxxxxxxxxx:role/nordvik-fargate-task-role        |
=== Mal i Fargates target group ===
|  10.20.1.19|  eu-north-1a  |  healthy  |
|  10.20.2.11|  eu-north-1b  |  healthy  |
=== Viktad regel i lyssnaren ===
|  nordvik-web-tg/6767dc77e00d893b      |  50 |
|  nordvik-fargate-tg/b1fb4cc40823d341  |  50 |
=== 20 anrop till http://nordvik-alb-1838745151.eu-north-1.elb.amazonaws.com/wp-login.php ===
  200  fargate ip-10-20-1-19.eu-north-1.compute.internal
  200  ec2
  200  ec2
  200  ec2
  200  fargate ip-10-20-2-11.eu-north-1.compute.internal
  ...
Fargate: 6   EC2: 14   av 20
```
 
**Steg 5b, all trafik till Fargate**, med ett change set:
 
```text
$ bash V49-fargate/andring.sh fargate Ec2Weight=0 FargateWeight=100
=== Planerade andringar ===
|  Modify|  WeightedRule |  AWS::ElasticLoadBalancingV2::ListenerRule  |  False  |
Kor andringen? (j/n) j
Klar: nordvik-fargate uppdaterad.
 
$ bash V49-fargate/testa-fargate.sh 20
=== Viktad regel i lyssnaren ===
|  nordvik-web-tg/6767dc77e00d893b      |  0   |
|  nordvik-fargate-tg/b1fb4cc40823d341  |  100 |
=== 20 anrop ===
  200  fargate ip-10-20-1-19.eu-north-1.compute.internal
  200  fargate ip-10-20-2-11.eu-north-1.compute.internal
  200  fargate ip-10-20-2-11.eu-north-1.compute.internal
  ...
Fargate: 20   EC2: 0   av 20
=== Containerns senaste loggrader ===
2026-12-03T07:54:35 <besokarens IP> - - [03/Dec/2026:07:54:35 +0000] "GET /wp-login.php HTTP/1.1" 200 6897 "-" "curl/8.21.0"
```

![alt text](<Target group fargate 100.png>)

**Vad testet visar:**
- **Flytten fungerar utan avbrott.** Alla 40 anrop svarade 200. Övergången från 50/50 till 0/100 var en enda ändring av lyssnarregeln (Replacement `False`), och EC2-servrarna stod kvar som reserv. Att gå tillbaka är samma ändring åt andra hållet.
- **0,25 vCPU och 0,5 GB räcker för att köra portalen,** med samma databas och filer som EC2. Lasttestet nedan visar hur mycket en task klarar.
- **Fördelningen styrs av vikten, inte av servrarna.** Med 50/50 svarade Fargate på 6 av 20 anrop, eftersom ALB:n väljer per anrop och 20 anrop är få. Med 0/100 svarade Fargate på alla.
- **Containern löser en känd begränsning.** Apache-konfigurationen i WordPress-avbilden läser `X-Forwarded-For`, så loggen visar besökarens riktiga IP-adress. På EC2 visas bara lastbalanserarens (se Kända begränsningar).
- **Ingen agent och ingen SSH behövs.** Loggarna går direkt till CloudWatch, och ECS Exec ersätter bastion.
 
**Lasttest på Fargate** (`bash V49-fargate/lasttest-fargate.sh`), 3/12, med vikten 0/100 så att all trafik gick till Fargate. Anropen skickades från en EC2-server mot ALB:n med Apache Bench, i tre steg på 60 sekunder mot portalens startsida utan cache.
 
```text
--- 5 samtidiga, 08:42:05 (UTC)
Complete requests:      256
Failed requests:        0
Requests per second:    4.25 [#/sec] (mean)
Time per request:       1175.558 [ms] (mean)
  95%   2496
--- 15 samtidiga, 08:43:06
Complete requests:      261
Failed requests:        0
Requests per second:    4.34 [#/sec] (mean)
Time per request:       3457.830 [ms] (mean)
  95%   8248
--- 30 samtidiga, 08:44:06
Complete requests:      1003
Failed requests:        801
Non-2xx responses:      801
Requests per second:    16.68 [#/sec] (mean)
Time per request:       1798.142 [ms] (mean)
  95%  11431
 
=== Fargates CPU per minut under testet (procent av 0,25 vCPU) ===
|  2026-12-03T09:41:00+01:00|  3.88   (medel)  |  4.80   (max)  |
|  2026-12-03T09:42:00+01:00|  60.84           |  100.21        |
|  2026-12-03T09:43:00+01:00|  75.26           |  99.95         |
 
=== Skalningsaktiviteter for Fargate-tjansten ===
|  2026-12-03T10:02:38+01:00 |  Successful |  Setting desired count to 2.  |
|  2026-12-03T09:47:43+01:00 |  Successful |  Setting desired count to 3.  |
```
 
![alt text](<Fargate metrics uppskalning lasttest.png>)
![alt text](<Lasttest fargate tasks.png>)
 
| Steg | Anrop/s | Svarstid, medel | 95 % under | Fel |
|---|---|---|---|---|
| 5 samtidiga | 4,25 | 1,2 s | 2,5 s | 0 |
| 15 samtidiga | 4,34 | 3,5 s | 8,2 s | 0 |
| 30 samtidiga | (16,7) | 1,8 s | 11,4 s | 801 av 1003 |
 
**Resultatet:**
- **CPU är flaskhalsen.** Redan vid 5 samtidiga anrop nådde de två tasks 100 % CPU. Två tasks på 0,25 vCPU klarade cirka 4 sidvisningar per sekund, alltså cirka 2 per task.
- **Taket nåddes vid 15 samtidiga.** Antalet anrop per sekund ökade inte, bara kön. Svarstiden steg till 3,5 sekunder i snitt.
- **Vid 30 samtidiga blev tjänsten överbelastad.** 801 av 1003 anrop fick felsvar. Siffran för anrop per sekund är missvisande, eftersom felsvaren går snabbt.
- **Minnet räckte.** Det steg bara till cirka 32 % av 0,5 GB.
- **Skalningen fungerade, men för långsamt för ett kort test.** Application Auto Scaling ökade till 3 tasks kl. 09:47, cirka fem minuter efter att lasten började och två minuter efter att den tog slut, och skalade in igen kl. 10:02. Target tracking behöver några minuters mätvärden innan den agerar. Vid en riktig topp som månadsskiftet är det schemat som ser till att tasks är igång i förväg, precis som för EC2.
 
ECS händelselogg under och efter testet:
 
```text
2026-12-03T09:45:28  has started 1 tasks: (task 2027c18d…). Amazon ECS replaced 1 tasks due to an unhealthy status.
2026-12-03T09:46:57  has stopped 1 running tasks: (task 2027c18d…).
2026-12-03T09:47:45  has started 1 tasks: (task 7a2d719f…).
2026-12-03T10:02:43  has stopped 1 running tasks: (task a269f85d…).
```

![alt text](<tasks lasstest fargate.png>)
 
Förloppet i ordning:
- **09:45, självläkning:** när CPU låg på 100 % slutade en task svara på ALB:ns health check i tid. ECS startade automatiskt en ersättare, precis som Auto Scaling-gruppen gör för EC2.
- **09:47, tillbaka till det normala:** lasten var slut och den ursprungliga tasken svarade igen, så ECS stoppade ersättaren.
- **09:47, utskalning:** Application Auto Scaling ökade till 3 tasks, för sent för det korta testet.
- **10:02, inskalning:** tillbaka till 2 tasks efter nedkylningstiden.
 
Felsvaren vid 30 samtidiga anrop kom alltså av att tasks var så överbelastade att health checken misslyckades. Det bekräftar att CPU var flaskhalsen.
 
 
Ett samtidigt anrop i testet är inte samma sak som en samtidig besökare, eftersom en besökare läser sidan i flera sekunder mellan klicken. Slutsatsen är ändå tydlig: **0,25 vCPU räcker för att köra portalen, men inte för månadsskiftets topp utan sidcache.**
 
**Vad EC2 fortfarande gör i proof of concept-läget.** Med vikten 0/100 får EC2-servrarna ingen trafik, men de kan inte tas bort än:
 
| Det EC2 gör idag | Lösning vid en riktig flytt |
|---|---|
| Reserv: tillbaka med en ändring av lyssnarregeln | Behövs tills Fargate har gått stabilt |
| Nattlig backup via cron | En schemalagd ECS-task (EventBridge) med samma skript och en egen roll som får skriva men inte radera |
| Larm på CPU, minne och disk via agenten | Larm på `AWS/ECS` `CPUUtilization` och `MemoryUtilization` för tjänsten |
| Felsökning via bastion | ECS Exec, som redan finns i task-rollen |
 
**Kvar innan en riktig flytt:**
- **Sidcache** framför WordPress, så att en sidvisning kräver mycket mindre CPU. Lasttesta sedan igen.
- **Samma salts** från Secrets Manager i task-definitionen, så att inloggningen fungerar oavsett om EC2 eller Fargate svarar.
- **En EFS access point** med containerns användare, så att uppladdningar fungerar från Fargate.
- **Backupen och larmen** flyttade från EC2, enligt tabellen ovan.
 
**Kostnad, med testets resultat**, beräknat i AWS Pricing Calculator med samma antaganden som EC2-lösningen (Stockholm, On-Demand, månadsskiftet i 8 dygn och 156 GB trafik ut):
 
| Del | Bara EC2 | Fargate 0,25 vCPU, 0,5 GB | Fargate 0,5 vCPU, 1 GB |
|---|---|---|---|
| Webbservrar, bas | 17,11 | 19,82 | 39,63 |
| Webbservrar, månadsskiftet | 4,50 | 5,21 | 10,42 |
| Bastion | 8,55 | – (ECS Exec) | – (ECS Exec) |
| Publika IPv4 | 18,25 (5 st) | 14,60 (4 st) | 14,60 (4 st) |
| Datatrafik ut, 156 GB | 14,04 | 14,04 | 14,04 |
| RDS, ALB, EFS, S3, Secrets Manager, CloudWatch, Lambda | 56,15 | 56,15 | 56,15 |
| **Totalt per månad** | **118,60** | **109,82** | **134,84** |
| Klarar lasten? | Ja: lasttestet gick till 6 servrar utan fel | Nej, inte utan sidcache | Troligen, men över Nordviks tak |
 
**Länkar till beräkningarna:**
- Bara EC2: https://calculator.aws/#/estimate?id=7f2c3ef38b1da147e2886044d82b8b97671e4c4d
- Fargate 0,25 vCPU: https://calculator.aws/#/estimate?id=f82dde95187796da1026dfeb8578a999e732d274
- Fargate 0,5 vCPU: https://calculator.aws/#/estimate?id=354e5fb2cdbb50661678d27b86509c9689ec0c41
 
Fargate blir inte billigare för samma kapacitet. En t3.micro kostar cirka 0,011 USD i timmen för 2 vCPU som kan bursta, medan Fargate kostar cirka 0,045 USD per tilldelad vCPU och timme. Det Fargate sparar är framför allt tid: inget operativsystem, ingen AMI, ingen agent och ingen bastion.


## Kostnad

Beräknat i AWS Pricing Calculator för Stockholm, On-Demand, med månadsskiftet (2 extra servrar i 8 dygn) och 156 GB trafik ut per månad (2 600 besök × 2 MB × 30).

| Del | Antagande | USD/mån |
|---|---|---|
| Webbservrar | 2 × t3.micro, 730 h, 2 × 8 GB gp3, 156 GB ut till internet | 31,15 |
| Webbservrar, månadsskiftet | 2 × t3.micro, 192 h (8 dygn) | 4,50 |
| Bastion | t3.micro, 730 h, 8 GB gp3 | 8,55 |
| RDS for MariaDB | db.t4g.micro Multi-AZ, 20 GB gp3 | 28,89 |
| Application Load Balancer | 1 st, 156 GB per månad | 20,44 |
| Publika IPv4 | 5 st (2 servrar, bastion, 2 ALB-noder), 730 h | 18,25 |
| EFS | 2 GB Standard | 0,50 |
| S3 backup | 35 GB Standard | 0,82 |
| Secrets Manager | 3 hemligheter | 1,25 |
| CloudWatch | 9 egna mätvärden, 10 larm, 1 dashboard, loggar | 4,25 |
| Lambda | 8 640 anrop, 200 ms, 128 MB | 0,00 |
| Budgets | 1 budget | 0,00 |
| **Totalt** | | **118,60** |

**Länk till beräkningen:** https://calculator.aws/#/estimate?id=7f2c3ef38b1da147e2886044d82b8b97671e4c4d

Lösningen ryms under Nordviks tak på 120 USD, men marginalen är bara 1,40 USD. Beräkningen är försiktig på två punkter:
- **Trafik ut:** kalkylatorn räknar alla 156 GB, men de första 100 GB per månad är gratis i AWS. Den posten blir i verkligheten cirka 5 USD i stället för 14, så den verkliga totalen hamnar närmare **110 USD**.
- **Månadsskiftet:** 4 servrar i 8 dygn är golvet. Lasttestet visade att gruppen kan gå till 6 servrar. Det kostar cirka 0,26 USD per extra server och dygn, så även en kraftigare topp ryms.

De största posterna är databasen med Multi-AZ, webbservrarna med trafiken, ALB:n och de publika IPv4-adresserna. Multi-AZ krävs för att klara att en zon faller bort, och IPv4-adresserna är priset för att slippa NAT gateway (cirka 40–80 USD). Om marginalen behövs kan bastion stoppas när ingen administrerar. Då försvinner både servern och dess IPv4-adress, cirka 12 USD per månad. Budgeten säger till vid 80 % av taket och när prognosen passerar 100 %.

# VG

## IAM i en komplex lösning med flera roller

Lösningen har tre tjänsteroller i grundmiljön och två till i proof of concept för Fargate, två grupper för människor och tre egna policyer, som var och en ger exakt det som behövs:

- **Webbservrarna** får läsa tre namngivna hemligheter, skriva och läsa två prefix i en bucket, och har ett uttryckligt nej till radering och till att ändra bucketens livscykel, versionshantering och policy.
- **Flow logs** får bara skriva till sin egen log group, och tillitspolicyn kräver att anropet kommer från det egna kontot (`aws:SourceAccount`).
- **Sajtkollen i Lambda** får bara skicka mätvärden till sitt eget namespace, med ett villkor på `cloudwatch:namespace`.
- **IT-drift** och **konsulten** delar MFA-kravet och regionspärren, men konsulten har dessutom en Deny för data och hemligheter som gäller även om någon senare lägger till mer.
- **Fargate** har två roller med olika ansvar: en **execution role**, där ECS får hämta avbilden, skriva loggar och läsa *bara* databasens hemlighet, och en **task role**, där containern bara får ECS Exec, eftersom WordPress inte anropar några AWS-tjänster. Båda kräver att anropet kommer från det egna kontot (`aws:SourceAccount`).

Behörigheterna är bevisade med `simulate-principal-policy` och i praktiken: en riktig inloggning som konsulten och ett raderingsförsök från webbservrarna (se Delmoment 2).

## Huvudsakligen IaC, parametriserad och återskapbar

Allt i miljön skapas av grundlösningens sju stackar (sex i eu-north-1 och kontostacken i us-east-1): nätverk, säkerhet, databas, lagring, servrar, skalning, backup, IAM, larm, dashboard, loggfrågor, sajtkoll och budget. Det enda manuella steget är att bekräfta prenumerationen i mailet. `riv-allt.sh` och `bygg-allt.sh` återskapar miljön från repot, och backuperna och kontots behörigheter finns kvar mellan gångerna.

Hela miljön byggdes från repot med bygg-allt.sh den 30/11. Under bygget nekade kontots Free plan 30 dagars RDS-backup, och det löstes med parametern Environment=free i stället för med en ändring i konsolen, så att lösningen fortfarande är helt kod. Samma kväll revs miljön med riv-allt.sh. Den 2/12 byggdes den upp igen från repot och återställdes från backupen i S3, med testinlägget och bilden tillbaka (se Delmoment 4). Det är hela kedjan: riva, återskapa från repot och återställa data.

Den slutliga versionen klonades från GitHub den 3/12 och byggdes i en tom mapp med `bygg-allt.sh`, utan ändringar: alla sju mallar validerades, sex stackar skapades i eu-north-1 med 33 exports mellan sig (31 i bygget 30/11 och två nya från skalstacken för Fargate, `ListenerArn` och `TargetGroupArn`), båda servrarna blev healthy och Fargate-stacken byggdes från `V49/fargate-poc` med två healthy tasks. Därefter revs allt med `riv-allt.sh`, med Fargate-stacken först.

## Defense in depth i väsentliga delar

Se tabellen i Delmoment 3. Varje lager skyddar även om ett annat fallerar. Om en säkerhetsgrupp av misstag öppnas mot databasen saknas fortfarande en rutt till internet och en publik adress, NACL:en släpper bara trafik från de publika subnäten och databasen kräver TLS och lösenord från Secrets Manager. Lösningen begränsar dessutom utgående trafik: en server som tas över kan inte nå databasen från andra portar, och databasen kan inte ringa ut alls.

## Automatisering av väsentliga delar

| Automatiserat | Hur |
|---|---|
| Nya servrar | User data installerar och konfigurerar allt, inklusive agent och backupjobb |
| Skalning | Target tracking och schemalagd skalning inför månadsskiftet |
| Självläkning | ELB health check ersätter sjuka servrar, RDS gör failover |
| Backup | Varje natt, en server väljs automatiskt, och ett larm om den uteblir |
| Städning | Livscykelregler i S3 och lagringstid på loggarna |
| Driftsättning | `bygg-allt.sh`, `riv-allt.sh` och `andring.sh` med change set |
| Verifiering | `verifiera.sh` samlar bevis för alla delmoment med maskerade uppgifter |
| Kostnadskontroll | Budgeten som kod med larm |

# Avgränsningar

| Avgränsning | Motivering |
|---|---|
| **Bara HTTP, inte HTTPS** | HTTPS kräver ett domännamn och ett certifikat i ACM, och Nordvik har inte angett någon domän. Vid driftsättning läggs en listener på 443 med certifikatet till på ALB:n, port 443 öppnas i `alb-sg` och i den publika NACL:en, och port 80 omdirigeras till 443. Trafiken mellan ALB:n och servrarna stannar i VPC:t. |
| **Webbservrarna i publika subnät** | Privata subnät för servrarna kräver NAT gateway för paket och AWS API:er, cirka 40–80 USD i månaden, vilket inte ryms i 120 USD. Servrarna nås ändå bara från ALB:n och bastion via säkerhetsgrupperna och NACL:en, och S3-trafiken går via endpointen. Med Fargate i steg 2 kan frågan tas upp igen. |
| **Bastion i stället för Session Manager** | Kravet säger att administration bara får ske från kontorsnätet, och det visas tydligast med en IP-regel |
| **Inga lösenord för användarna i koden** | Konsolinloggning och MFA sätts av IT-drift och användarna själva |
| **RDS-backup 1 dag i labbkontot** | Kontot har AWS Free plan, som inte tillåter mer än 1 dags automatisk RDS-backup. Miljön är därför byggd med `Environment=free`: Multi-AZ som i drift, men 1 dags RDS-backup. Kravet på 30 dagars backup uppfylls ändå av den nattliga dumpen till S3. I Nordviks konto byggs stacken med `prod`, som ger 30 dagar även i RDS. |

# Kända begränsningar

- Prenumerationen på larmen måste bekräftas efter varje ny byggning.
- Larmet `nordvik-backup` står i ALARM från bygget tills första backupen är gjord. `backup-nu.sh` löser det direkt.
- Access-loggen på EC2 visar lastbalanserarens IP-adress och inte hyresgästens, eftersom Apache inte loggar `X-Forwarded-For`. I Fargate-containern är det redan löst, eftersom WordPress-avbildens Apache-konfiguration läser headern (se Delmoment 8).
- Filspegeln i S3 behåller filer som raderats i portalen, eftersom servrarna inte får radera. Det är säkrare men kräver att IT-drift städar ibland.
- Vid en zonförlust mitt i månadsskiftet tar det cirka 5 minuter innan ersättningsservrarna är igång i den andra zonen.

# Kod

*nordvik-konto.yaml*
```yaml
AWSTemplateFormatVersion: "2010-09-09"
Description: >
  Nordvik Fastigheter AB - kontostacken. IAM-grupper och anvandare for IT-drift
  och den externa konsulten, MFA-krav, regionsparr till Sverige och en manadsbudget
  pa 120 USD med larm. Ligger i en egen stack eftersom den galler kontot och inte
  miljon, och den rivs inte med riv-allt.sh. Deployas i us-east-1: IAM och Budgets
  ar globala tjanster utan data, och AWS::Budgets::Budget finns inte i eu-north-1.

Parameters:
  Prefix:
    Type: String
    Default: nordvik
  BudgetEmail:
    Type: String
    Description: Mottagare av budgetlarmen (Nordviks driftmejl, under arbetet din egen)
    AllowedPattern: '^[^@\s]+@[^@\s]+\.[^@\s]+$'
  BudgetLimitUsd:
    Type: Number
    Default: 120
    Description: Nordviks tak for driften per manad
  AllowedRegion:
    Type: String
    Default: eu-north-1
    Description: All data ska ligga i Sverige

Resources:
  # ================= Gemensamma skydd for alla manskliga anvandare =================
  # Utan MFA far anvandaren bara satta upp sin MFA och byta sitt losenord, inget annat.
  RequireMfaPolicy:
    Type: AWS::IAM::ManagedPolicy
    Properties:
      ManagedPolicyName: !Sub "${Prefix}-krav-mfa"
      Description: Nekar allt utom MFA-installation och losenordsbyte tills anvandaren loggat in med MFA
      PolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Sid: SeKontotsInstallningar
            Effect: Allow
            Action: [iam:GetAccountPasswordPolicy, iam:ListVirtualMFADevices]
            Resource: "*"
          - Sid: HanteraEgetLosenordOchMfa
            Effect: Allow
            Action:
              - iam:ChangePassword
              - iam:GetUser
              - iam:CreateVirtualMFADevice
              - iam:EnableMFADevice
              - iam:ListMFADevices
              - iam:ResyncMFADevice
            Resource:
              - !Sub "arn:aws:iam::${AWS::AccountId}:user/${!aws:username}"
              - !Sub "arn:aws:iam::${AWS::AccountId}:mfa/*"
          - Sid: NekaAlltUtanMfa
            Effect: Deny
            NotAction:
              - iam:ChangePassword
              - iam:GetUser
              - iam:CreateVirtualMFADevice
              - iam:EnableMFADevice
              - iam:ListMFADevices
              - iam:ListVirtualMFADevices
              - iam:ResyncMFADevice
              - iam:GetAccountPasswordPolicy
              - sts:GetSessionToken
            Resource: "*"
            Condition:
              BoolIfExists: { "aws:MultiFactorAuthPresent": "false" }

  # All data ska ligga i Sverige: regionala tjanster nekas utanfor eu-north-1.
  # Globala tjanster (IAM, budget, support med flera) undantas, de har ingen region.
  OnlySwedenPolicy:
    Type: AWS::IAM::ManagedPolicy
    Properties:
      ManagedPolicyName: !Sub "${Prefix}-endast-sverige"
      Description: Nekar regionala tjanster utanfor Stockholm, sa att ingen data hamnar utanfor Sverige
      PolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Sid: NekaAndraRegioner
            Effect: Deny
            NotAction:
              - iam:*
              - sts:*
              - budgets:*
              - ce:*
              - cur:*
              - support:*
              - health:*
              - trustedadvisor:*
              - account:*
              - billing:*
              - aws-portal:*
              - pricing:*
              - freetier:*
              - organizations:*
              - cloudfront:*
              - route53:*
              - waf:*
              - s3:ListAllMyBuckets
              - s3:GetBucketLocation
              - notifications:*
            Resource: "*"
            Condition:
              StringNotEquals: { "aws:RequestedRegion": !Ref AllowedRegion }

  # ================= IT-drift: administrerar hela miljon =================
  DriftGroup:
    Type: AWS::IAM::Group
    Properties:
      GroupName: !Sub "${Prefix}-it-drift"
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/AdministratorAccess
        - !Ref RequireMfaPolicy
        - !Ref OnlySwedenPolicy

  # ================= Extern konsult: bara lasa instanser, larm och loggar =================
  # Inte ReadOnlyAccess: den later konsulten lasa objekt i backup-bucketen, alltsa
  # databasdumparna med hyresgasternas uppgifter. Har far konsulten bara EC2 och CloudWatch.
  KonsultGroup:
    Type: AWS::IAM::Group
    Properties:
      GroupName: !Sub "${Prefix}-konsult-las"
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/AmazonEC2ReadOnlyAccess     # instanser, ALB, Auto Scaling
        - arn:aws:iam::aws:policy/CloudWatchReadOnlyAccess    # matvarden, larm, dashboards och loggar
        - !Ref RequireMfaPolicy
        - !Ref OnlySwedenPolicy
      Policies:
        - PolicyName: NekaDataOchHemligheter      # galler aven om nagon senare lagger till en bredare policy
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Deny
                Action:
                  - s3:GetObject
                  - s3:GetObjectVersion
                  - secretsmanager:GetSecretValue
                  - rds-db:connect
                  - ssm:StartSession
                  - ec2-instance-connect:SendSSHPublicKey
                Resource: "*"

  # ================= Anvandarna =================
  # Losenord satts inte i koden. IT-drift skapar konsolinloggning och varje
  # anvandare aktiverar sin egen MFA vid forsta inloggningen.
  DriftUser1:
    Type: AWS::IAM::User
    Properties:
      UserName: !Sub "${Prefix}-drift-1"
      Groups: [!Ref DriftGroup]
  DriftUser2:
    Type: AWS::IAM::User
    Properties:
      UserName: !Sub "${Prefix}-drift-2"
      Groups: [!Ref DriftGroup]
  DriftUser3:
    Type: AWS::IAM::User
    Properties:
      UserName: !Sub "${Prefix}-drift-3"
      Groups: [!Ref DriftGroup]
  KonsultUser:
    Type: AWS::IAM::User
    Properties:
      UserName: !Sub "${Prefix}-konsult"
      Groups: [!Ref KonsultGroup]

  # ================= Budget med larm =================
  MonthlyBudget:
    Type: AWS::Budgets::Budget
    Properties:
      Budget:
        BudgetName: !Sub "${Prefix}-manadsbudget"
        BudgetType: COST
        TimeUnit: MONTHLY
        BudgetLimit: { Amount: !Ref BudgetLimitUsd, Unit: USD }
      NotificationsWithSubscribers:
        - Notification:                     # 80 % av taket har redan forbrukats
            NotificationType: ACTUAL
            ComparisonOperator: GREATER_THAN
            Threshold: 80
            ThresholdType: PERCENTAGE
          Subscribers: [{ SubscriptionType: EMAIL, Address: !Ref BudgetEmail }]
        - Notification:                     # prognosen sager att taket kommer att passeras
            NotificationType: FORECASTED
            ComparisonOperator: GREATER_THAN
            Threshold: 100
            ThresholdType: PERCENTAGE
          Subscribers: [{ SubscriptionType: EMAIL, Address: !Ref BudgetEmail }]

Outputs:
  DriftGroupName:
    Value: !Ref DriftGroup
  KonsultGroupName:
    Value: !Ref KonsultGroup
  KonsultUserArn:
    Value: !GetAtt KonsultUser.Arn
  BudgetName:
    Value: !Sub "${Prefix}-manadsbudget"
```

*nordvik-backup.yaml*
```yaml
AWSTemplateFormatVersion: "2010-09-09"
Description: >
  Nordvik Fastigheter AB - backupstacken. S3-bucket for backup av databasen och de
  uppladdade filerna, med 30 dagars lagring. Ligger i en egen stack eftersom
  backuperna ska finnas kvar nar miljon rivs. riv-allt.sh ror inte den har stacken.

Parameters:
  Prefix:
    Type: String
    Default: nordvik
  BackupBucketName:
    Type: String
    Default: nordvik-backup-00aughar-01
    Description: Globalt unikt bucketnamn, foretag-syfte-anvandare-lopnummer
  BackupRetentionDays:
    Type: Number
    Default: 30
    Description: Nordviks krav, backup ska sparas i 30 dagar

Resources:
  BackupBucket:
    Type: AWS::S3::Bucket
    DeletionPolicy: Retain                  # backuperna finns kvar aven om stacken tas bort
    UpdateReplacePolicy: Retain
    Properties:
      BucketName: !Ref BackupBucketName
      PublicAccessBlockConfiguration:
        BlockPublicAcls: true
        BlockPublicPolicy: true
        IgnorePublicAcls: true
        RestrictPublicBuckets: true
      OwnershipControls:
        Rules: [{ ObjectOwnership: BucketOwnerEnforced }]   # inga ACL:er, bara IAM
      BucketEncryption:
        ServerSideEncryptionConfiguration:
          - ServerSideEncryptionByDefault: { SSEAlgorithm: AES256 }
      VersioningConfiguration:
        Status: Enabled                     # en overskriven fil finns kvar som tidigare version
      LifecycleConfiguration:
        Rules:
          # Databasen: en dump per dygn, varje dump sparas i 30 dagar
          - Id: databas-30-dagar
            Status: Enabled
            Prefix: db/
            ExpirationInDays: !Ref BackupRetentionDays
            NoncurrentVersionExpiration: { NoncurrentDays: 1 }
          # Filerna: en spegel som synkas varje dygn. Aktuella filer ligger kvar,
          # och en fil som andrats eller skrivits over gar att hamta i 30 dagar.
          - Id: filer-tidigare-versioner-30-dagar
            Status: Enabled
            Prefix: files/
            NoncurrentVersionExpiration: { NoncurrentDays: !Ref BackupRetentionDays }
          - Id: avbrutna-uppladdningar
            Status: Enabled
            AbortIncompleteMultipartUpload: { DaysAfterInitiation: 2 }
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-backup" }]

  # Bara krypterade anslutningar, och ingen kan stanga av versionshanteringen utan att det syns
  BackupBucketPolicy:
    Type: AWS::S3::BucketPolicy
    Properties:
      Bucket: !Ref BackupBucket
      PolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Sid: BaraTls
            Effect: Deny
            Principal: "*"
            Action: s3:*
            Resource:
              - !GetAtt BackupBucket.Arn
              - !Sub "${BackupBucket.Arn}/*"
            Condition:
              Bool: { "aws:SecureTransport": "false" }

Outputs:
  BackupBucketName:
    Value: !Ref BackupBucket
    Export: { Name: !Sub "${Prefix}-BackupBucketName" }
  BackupBucketArn:
    Value: !GetAtt BackupBucket.Arn
    Export: { Name: !Sub "${Prefix}-BackupBucketArn" }
```

*nordvik-natverk.yaml*
```yaml
AWSTemplateFormatVersion: "2010-09-09"
Description: >
  Nordvik Fastigheter AB - natverksstacken. VPC i tva Availability Zones med
  publika och privata subnat, NACL:er, security groups med grupp som kalla och
  begransad utgaende trafik, S3-endpoint och flow logs for nekad trafik.
  Administrativ atkomst styrs av AdminCidr: din IP under arbetet,
  kontorsnatet 198.51.100.0/24 vid driftsattning.

Parameters:
  Prefix:
    Type: String
    Default: nordvik
  AdminCidr:
    Type: String
    Description: Varifran SSH till bastion far ske. Under arbetet din IP/32, i drift 198.51.100.0/24
    AllowedPattern: '^(\d{1,3}\.){3}\d{1,3}/(3[0-2]|[12]?\d)$'
  VpcCidr:
    Type: String
    Default: 10.20.0.0/16
  PublicACidr:
    Type: String
    Default: 10.20.1.0/24
  PublicBCidr:
    Type: String
    Default: 10.20.2.0/24
  PrivateACidr:
    Type: String
    Default: 10.20.11.0/24
  PrivateBCidr:
    Type: String
    Default: 10.20.12.0/24
  FlowLogRetentionDays:
    Type: Number
    Default: 14
    AllowedValues: [7, 14, 30]

Resources:
  # ================= Natet: tva zoner, publikt och privat i varje =================
  Vpc:
    Type: AWS::EC2::VPC
    Properties:
      CidrBlock: !Ref VpcCidr
      EnableDnsSupport: true
      EnableDnsHostnames: true                # EFS och RDS nas via DNS-namn
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-vpc" }]

  InternetGateway:
    Type: AWS::EC2::InternetGateway
    Properties:
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-igw" }]
  IgwAttachment:
    Type: AWS::EC2::VPCGatewayAttachment
    Properties: { VpcId: !Ref Vpc, InternetGatewayId: !Ref InternetGateway }

  PublicSubnetA:
    Type: AWS::EC2::Subnet
    Properties:
      VpcId: !Ref Vpc
      CidrBlock: !Ref PublicACidr
      AvailabilityZone: !Select [0, !GetAZs ""]   # eu-north-1a
      MapPublicIpOnLaunch: true
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-public-a" }]
  PublicSubnetB:
    Type: AWS::EC2::Subnet
    Properties:
      VpcId: !Ref Vpc
      CidrBlock: !Ref PublicBCidr
      AvailabilityZone: !Select [1, !GetAZs ""]   # eu-north-1b
      MapPublicIpOnLaunch: true
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-public-b" }]
  PrivateSubnetA:
    Type: AWS::EC2::Subnet
    Properties:
      VpcId: !Ref Vpc
      CidrBlock: !Ref PrivateACidr
      AvailabilityZone: !Select [0, !GetAZs ""]
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-private-a" }]
  PrivateSubnetB:
    Type: AWS::EC2::Subnet
    Properties:
      VpcId: !Ref Vpc
      CidrBlock: !Ref PrivateBCidr
      AvailabilityZone: !Select [1, !GetAZs ""]
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-private-b" }]

  # ---------- Routing ----------
  PublicRouteTable:
    Type: AWS::EC2::RouteTable
    Properties:
      VpcId: !Ref Vpc
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-public-rt" }]
  PublicDefaultRoute:
    Type: AWS::EC2::Route
    DependsOn: IgwAttachment
    Properties: { RouteTableId: !Ref PublicRouteTable, DestinationCidrBlock: 0.0.0.0/0, GatewayId: !Ref InternetGateway }
  PublicARta:
    Type: AWS::EC2::SubnetRouteTableAssociation
    Properties: { SubnetId: !Ref PublicSubnetA, RouteTableId: !Ref PublicRouteTable }
  PublicBRta:
    Type: AWS::EC2::SubnetRouteTableAssociation
    Properties: { SubnetId: !Ref PublicSubnetB, RouteTableId: !Ref PublicRouteTable }

  PrivateRouteTable:                          # bara local: ingen vag till eller fran internet
    Type: AWS::EC2::RouteTable
    Properties:
      VpcId: !Ref Vpc
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-private-rt" }]
  PrivateARta:
    Type: AWS::EC2::SubnetRouteTableAssociation
    Properties: { SubnetId: !Ref PrivateSubnetA, RouteTableId: !Ref PrivateRouteTable }
  PrivateBRta:
    Type: AWS::EC2::SubnetRouteTableAssociation
    Properties: { SubnetId: !Ref PrivateSubnetB, RouteTableId: !Ref PrivateRouteTable }

  # Backuptrafiken till S3 gar via AWS eget nat i stallet for internet. Gratis.
  S3Endpoint:
    Type: AWS::EC2::VPCEndpoint
    Properties:
      VpcId: !Ref Vpc
      ServiceName: !Sub "com.amazonaws.${AWS::Region}.s3"
      VpcEndpointType: Gateway
      RouteTableIds: [!Ref PublicRouteTable]

  # ================= Lager 2: NACL per subnattyp =================
  PublicNacl:
    Type: AWS::EC2::NetworkAcl
    Properties:
      VpcId: !Ref Vpc
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-public-nacl" }]
  # In
  PubInHttp:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 100, Protocol: 6, RuleAction: allow, Egress: false, CidrBlock: 0.0.0.0/0, PortRange: { From: 80, To: 80 } }
  PubInSshAdmin:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 110, Protocol: 6, RuleAction: allow, Egress: false, CidrBlock: !Ref AdminCidr, PortRange: { From: 22, To: 22 } }
  PubInSshBastionA:                           # bastion i public-a till webbservrar i public-b och tvartom
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 120, Protocol: 6, RuleAction: allow, Egress: false, CidrBlock: !Ref PublicACidr, PortRange: { From: 22, To: 22 } }
  PubInEphemeral:                             # svar pa utgaende trafik (paket, AWS API:er, databasen)
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 130, Protocol: 6, RuleAction: allow, Egress: false, CidrBlock: 0.0.0.0/0, PortRange: { From: 1024, To: 65535 } }
  # Ut
  PubOutHttp:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 100, Protocol: 6, RuleAction: allow, Egress: true, CidrBlock: 0.0.0.0/0, PortRange: { From: 80, To: 80 } }
  PubOutHttps:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 110, Protocol: 6, RuleAction: allow, Egress: true, CidrBlock: 0.0.0.0/0, PortRange: { From: 443, To: 443 } }
  PubOutEphemeral:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 120, Protocol: 6, RuleAction: allow, Egress: true, CidrBlock: 0.0.0.0/0, PortRange: { From: 1024, To: 65535 } }
  PubOutMysqlA:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 130, Protocol: 6, RuleAction: allow, Egress: true, CidrBlock: !Ref PrivateACidr, PortRange: { From: 3306, To: 3306 } }
  PubOutMysqlB:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 140, Protocol: 6, RuleAction: allow, Egress: true, CidrBlock: !Ref PrivateBCidr, PortRange: { From: 3306, To: 3306 } }
  PubOutNfsA:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 150, Protocol: 6, RuleAction: allow, Egress: true, CidrBlock: !Ref PrivateACidr, PortRange: { From: 2049, To: 2049 } }
  PubOutNfsB:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 160, Protocol: 6, RuleAction: allow, Egress: true, CidrBlock: !Ref PrivateBCidr, PortRange: { From: 2049, To: 2049 } }
  PubOutSshB:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PublicNacl, RuleNumber: 170, Protocol: 6, RuleAction: allow, Egress: true, CidrBlock: !Ref PublicBCidr, PortRange: { From: 22, To: 22 } }
  PubNaclA:
    Type: AWS::EC2::SubnetNetworkAclAssociation
    Properties: { SubnetId: !Ref PublicSubnetA, NetworkAclId: !Ref PublicNacl }
  PubNaclB:
    Type: AWS::EC2::SubnetNetworkAclAssociation
    Properties: { SubnetId: !Ref PublicSubnetB, NetworkAclId: !Ref PublicNacl }

  # Privat NACL: bara MySQL och NFS fran de publika subnaten, och trafik inom datalagret
  PrivateNacl:
    Type: AWS::EC2::NetworkAcl
    Properties:
      VpcId: !Ref Vpc
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-private-nacl" }]
  PrivInMysqlA:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PrivateNacl, RuleNumber: 100, Protocol: 6, RuleAction: allow, Egress: false, CidrBlock: !Ref PublicACidr, PortRange: { From: 3306, To: 3306 } }
  PrivInMysqlB:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PrivateNacl, RuleNumber: 110, Protocol: 6, RuleAction: allow, Egress: false, CidrBlock: !Ref PublicBCidr, PortRange: { From: 3306, To: 3306 } }
  PrivInNfsA:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PrivateNacl, RuleNumber: 120, Protocol: 6, RuleAction: allow, Egress: false, CidrBlock: !Ref PublicACidr, PortRange: { From: 2049, To: 2049 } }
  PrivInNfsB:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PrivateNacl, RuleNumber: 130, Protocol: 6, RuleAction: allow, Egress: false, CidrBlock: !Ref PublicBCidr, PortRange: { From: 2049, To: 2049 } }
  PrivInDataA:                                # RDS Multi-AZ: primar och standby i var sin zon
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PrivateNacl, RuleNumber: 140, Protocol: -1, RuleAction: allow, Egress: false, CidrBlock: !Ref PrivateACidr }
  PrivInDataB:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PrivateNacl, RuleNumber: 150, Protocol: -1, RuleAction: allow, Egress: false, CidrBlock: !Ref PrivateBCidr }
  PrivOutEphemeralA:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PrivateNacl, RuleNumber: 100, Protocol: 6, RuleAction: allow, Egress: true, CidrBlock: !Ref PublicACidr, PortRange: { From: 1024, To: 65535 } }
  PrivOutEphemeralB:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PrivateNacl, RuleNumber: 110, Protocol: 6, RuleAction: allow, Egress: true, CidrBlock: !Ref PublicBCidr, PortRange: { From: 1024, To: 65535 } }
  PrivOutDataA:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PrivateNacl, RuleNumber: 120, Protocol: -1, RuleAction: allow, Egress: true, CidrBlock: !Ref PrivateACidr }
  PrivOutDataB:
    Type: AWS::EC2::NetworkAclEntry
    Properties: { NetworkAclId: !Ref PrivateNacl, RuleNumber: 130, Protocol: -1, RuleAction: allow, Egress: true, CidrBlock: !Ref PrivateBCidr }
  PrivNaclA:
    Type: AWS::EC2::SubnetNetworkAclAssociation
    Properties: { SubnetId: !Ref PrivateSubnetA, NetworkAclId: !Ref PrivateNacl }
  PrivNaclB:
    Type: AWS::EC2::SubnetNetworkAclAssociation
    Properties: { SubnetId: !Ref PrivateSubnetB, NetworkAclId: !Ref PrivateNacl }

  # ================= Lager 3: security groups, in OCH ut begransat =================
  # Utgaende regler ligger i gruppen, inkommande regler fran andra grupper som egna
  # resurser. Da blir det inget cirkelberoende och inga blandade regler i samma riktning.
  BastionSg:
    Type: AWS::EC2::SecurityGroup
    Properties:
      VpcId: !Ref Vpc
      GroupDescription: Bastion - SSH endast fran AdminCidr
      SecurityGroupIngress:
        - { IpProtocol: tcp, FromPort: 22, ToPort: 22, CidrIp: !Ref AdminCidr, Description: SSH fran admin }
      SecurityGroupEgress:
        - { IpProtocol: tcp, FromPort: 22, ToPort: 22, DestinationSecurityGroupId: !Ref WebSg, Description: SSH vidare till webbservrarna }
        - { IpProtocol: tcp, FromPort: 443, ToPort: 443, CidrIp: 0.0.0.0/0, Description: Sakerhetsuppdateringar }
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-bastion-sg" }]

  AlbSg:
    Type: AWS::EC2::SecurityGroup
    Properties:
      VpcId: !Ref Vpc
      GroupDescription: Lastbalanserare - HTTP fran internet, vidare bara till webbservrarna
      SecurityGroupIngress:
        - { IpProtocol: tcp, FromPort: 80, ToPort: 80, CidrIp: 0.0.0.0/0, Description: HTTP fran besokare }
      SecurityGroupEgress:
        - { IpProtocol: tcp, FromPort: 80, ToPort: 80, DestinationSecurityGroupId: !Ref WebSg, Description: Till webbservrarna }
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-alb-sg" }]

  WebSg:
    Type: AWS::EC2::SecurityGroup
    Properties:
      VpcId: !Ref Vpc
      GroupDescription: Webbservrar - HTTP bara fran ALB, SSH bara fran bastion
      SecurityGroupEgress:
        - { IpProtocol: tcp, FromPort: 3306, ToPort: 3306, DestinationSecurityGroupId: !Ref DbSg, Description: Till databasen }
        - { IpProtocol: tcp, FromPort: 2049, ToPort: 2049, DestinationSecurityGroupId: !Ref EfsSg, Description: Till EFS }
        - { IpProtocol: tcp, FromPort: 443, ToPort: 443, CidrIp: 0.0.0.0/0, Description: Paket och AWS API:er }
        - { IpProtocol: tcp, FromPort: 80, ToPort: 80, CidrIp: 0.0.0.0/0, Description: Paketforrad }
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-web-sg" }]

  DbSg:
    Type: AWS::EC2::SecurityGroup
    Properties:
      VpcId: !Ref Vpc
      GroupDescription: Databas - MySQL bara fran webbservrarna
      SecurityGroupEgress:                    # databasen behover inte initiera nagon trafik
        - { IpProtocol: "-1", CidrIp: 127.0.0.1/32, Description: Ingen utgaende trafik }
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-db-sg" }]

  EfsSg:
    Type: AWS::EC2::SecurityGroup
    Properties:
      VpcId: !Ref Vpc
      GroupDescription: EFS - NFS bara fran webbservrarna
      SecurityGroupEgress:
        - { IpProtocol: "-1", CidrIp: 127.0.0.1/32, Description: Ingen utgaende trafik }
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-efs-sg" }]

  WebFromAlbIn:
    Type: AWS::EC2::SecurityGroupIngress
    Properties: { GroupId: !Ref WebSg, IpProtocol: tcp, FromPort: 80, ToPort: 80, SourceSecurityGroupId: !Ref AlbSg, Description: HTTP bara fran ALB }
  WebFromBastionIn:
    Type: AWS::EC2::SecurityGroupIngress
    Properties: { GroupId: !Ref WebSg, IpProtocol: tcp, FromPort: 22, ToPort: 22, SourceSecurityGroupId: !Ref BastionSg, Description: SSH bara via bastion }
  DbFromWebIn:
    Type: AWS::EC2::SecurityGroupIngress
    Properties: { GroupId: !Ref DbSg, IpProtocol: tcp, FromPort: 3306, ToPort: 3306, SourceSecurityGroupId: !Ref WebSg, Description: MySQL bara fran web-sg }
  EfsFromWebIn:
    Type: AWS::EC2::SecurityGroupIngress
    Properties: { GroupId: !Ref EfsSg, IpProtocol: tcp, FromPort: 2049, ToPort: 2049, SourceSecurityGroupId: !Ref WebSg, Description: NFS bara fran web-sg }

  # ================= Upptackt: nekad trafik loggas =================
  FlowLogGroup:
    Type: AWS::Logs::LogGroup
    Properties:
      LogGroupName: !Sub "/${Prefix}/vpc-flowlogs"
      RetentionInDays: !Ref FlowLogRetentionDays
  FlowLogRole:
    Type: AWS::IAM::Role
    Properties:
      RoleName: !Sub "${Prefix}-flowlog-role"
      Description: Later VPC Flow Logs skriva till sin egen log group, inget annat
      AssumeRolePolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Effect: Allow
            Principal: { Service: vpc-flow-logs.amazonaws.com }
            Action: sts:AssumeRole
            Condition:
              StringEquals: { "aws:SourceAccount": !Ref AWS::AccountId }
      Policies:
        - PolicyName: SkrivFlowLogs
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Allow
                Action: [logs:CreateLogStream, logs:PutLogEvents, logs:DescribeLogStreams]
                Resource: !GetAtt FlowLogGroup.Arn
  FlowLog:
    Type: AWS::EC2::FlowLog
    Properties:
      ResourceId: !Ref Vpc
      ResourceType: VPC
      TrafficType: REJECT                     # bara nekad trafik: litet och det intressanta
      LogDestinationType: cloud-watch-logs
      LogGroupName: !Ref FlowLogGroup
      DeliverLogsPermissionArn: !GetAtt FlowLogRole.Arn
      MaxAggregationInterval: 600
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-flowlog" }]

Outputs:
  VpcId:
    Value: !Ref Vpc
    Export: { Name: !Sub "${Prefix}-VpcId" }
  PublicSubnetAId:
    Value: !Ref PublicSubnetA
    Export: { Name: !Sub "${Prefix}-PublicSubnetAId" }
  PublicSubnetBId:
    Value: !Ref PublicSubnetB
    Export: { Name: !Sub "${Prefix}-PublicSubnetBId" }
  PrivateSubnetAId:
    Value: !Ref PrivateSubnetA
    Export: { Name: !Sub "${Prefix}-PrivateSubnetAId" }
  PrivateSubnetBId:
    Value: !Ref PrivateSubnetB
    Export: { Name: !Sub "${Prefix}-PrivateSubnetBId" }
  BastionSgId:
    Value: !Ref BastionSg
    Export: { Name: !Sub "${Prefix}-BastionSgId" }
  AlbSgId:
    Value: !Ref AlbSg
    Export: { Name: !Sub "${Prefix}-AlbSgId" }
  WebSgId:
    Value: !Ref WebSg
    Export: { Name: !Sub "${Prefix}-WebSgId" }
  DbSgId:
    Value: !Ref DbSg
    Export: { Name: !Sub "${Prefix}-DbSgId" }
  EfsSgId:
    Value: !Ref EfsSg
    Export: { Name: !Sub "${Prefix}-EfsSgId" }
  FlowLogGroupName:
    Value: !Ref FlowLogGroup
    Export: { Name: !Sub "${Prefix}-FlowLogGroup" }
```

*nordvik-data.yaml*
```yaml
AWSTemplateFormatVersion: "2010-09-09"
Description: >
  Nordvik Fastigheter AB - datastacken. RDS MariaDB i de privata subnaten med
  losenordet i Secrets Manager, och EFS for de uppladdade filerna. Data ligger
  utanfor servrarna och finns kvar nar Auto Scaling-gruppen byter ut dem.

Parameters:
  Prefix:
    Type: String
    Default: nordvik
  Environment:
    Type: String
    Default: prod
    AllowedValues: [test, free, prod]
    Description: >
      prod = Nordviks drift, Multi-AZ och 30 dagars automatisk RDS-backup.
      free = Multi-AZ och 1 dag, for konton med Free plan (30 dagar finns i S3).
      test = Single-AZ och 1 dag.
  DbInstanceClass:
    Type: String
    Default: db.t4g.micro
    AllowedValues: [db.t3.micro, db.t4g.micro, db.t4g.small]
  DbStorageGb:
    Type: Number
    Default: 20
    MinValue: 20
    MaxValue: 100
    Description: 2 GB idag och 100 MB per manad, 20 GB racker i flera ar
  DbMaxStorageGb:
    Type: Number
    Default: 50
    Description: Lagringen vaxer automatiskt upp till detta tak

Conditions:
  IsProd: !Equals [!Ref Environment, prod]
  IsMultiAz: !Not [!Equals [!Ref Environment, test]]

Resources:
  # ================= Hemligheter, genererade av AWS och aldrig i koden =================
  DbSecret:
    Type: AWS::SecretsManager::Secret
    Properties:
      Name: !Sub "${Prefix}-db-secret"
      Description: Inloggning till portalens databas
      GenerateSecretString:
        SecretStringTemplate: '{"username": "nordvikdb"}'
        GenerateStringKey: password
        PasswordLength: 24
        ExcludePunctuation: true
  WpSaltSecret:
    Type: AWS::SecretsManager::Secret
    Properties:
      Name: !Sub "${Prefix}-wp-salt"
      Description: Gemensam grund for WordPress salts, samma inloggning oavsett server
      GenerateSecretString:
        PasswordLength: 64
        ExcludePunctuation: true
  WpAdminSecret:
    Type: AWS::SecretsManager::Secret
    Properties:
      Name: !Sub "${Prefix}-wp-admin"
      Description: Portalens WordPress-administrator, skapas av forsta servern
      GenerateSecretString:
        SecretStringTemplate: '{"username": "nordvikadmin"}'
        GenerateStringKey: password
        PasswordLength: 20
        ExcludePunctuation: true

  # ================= Databasen =================
  DbSubnetGroup:
    Type: AWS::RDS::DBSubnetGroup
    Properties:
      DBSubnetGroupName: !Sub "${Prefix}-db-subnets"
      DBSubnetGroupDescription: Bara de privata subnaten, en i varje zon
      SubnetIds:
        - !ImportValue { "Fn::Sub": "${Prefix}-PrivateSubnetAId" }
        - !ImportValue { "Fn::Sub": "${Prefix}-PrivateSubnetBId" }

  # Tvingar krypterade anslutningar fran webbservrarna
  DbParameterGroup:
    Type: AWS::RDS::DBParameterGroup
    Properties:
      Family: mariadb10.11
      Description: Nordvik - kraver TLS till databasen
      Parameters:
        require_secure_transport: "ON"

  Database:
    Type: AWS::RDS::DBInstance
    DeletionPolicy: Delete                    # labbmiljo, backuperna ligger i S3. I drift: Snapshot
    UpdateReplacePolicy: Delete
    Properties:
      DBInstanceIdentifier: !Sub "${Prefix}-db"
      Engine: mariadb
      EngineVersion: "10.11"
      DBInstanceClass: !Ref DbInstanceClass
      DBParameterGroupName: !Ref DbParameterGroup
      AllocatedStorage: !Ref DbStorageGb
      MaxAllocatedStorage: !Ref DbMaxStorageGb
      StorageType: gp3
      StorageEncrypted: true
      MultiAZ: !If [IsMultiAz, true, false]   # en standby i den andra zonen tar over om en zon faller
      PubliclyAccessible: false               # ingen publik adress, aldrig natbar fran internet
      DBName: wordpress
      MasterUsername: !Sub "{{resolve:secretsmanager:${DbSecret}:SecretString:username}}"
      MasterUserPassword: !Sub "{{resolve:secretsmanager:${DbSecret}:SecretString:password}}"
      DBSubnetGroupName: !Ref DbSubnetGroup
      VPCSecurityGroups:
        - !ImportValue { "Fn::Sub": "${Prefix}-DbSgId" }
      BackupRetentionPeriod: !If [IsProd, 30, 1]   # Free plan tillater 1 dag, 30 dagar ligger i S3
      PreferredBackupWindow: "01:00-01:30"    # UTC, fore den egna dumpen till S3
      PreferredMaintenanceWindow: "sun:02:00-sun:02:30"
      AutoMinorVersionUpgrade: true
      CopyTagsToSnapshot: true
      DeletionProtection: false
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-db" }]

  # ================= Delad lagring for uppladdade filer =================
  FileSystem:
    Type: AWS::EFS::FileSystem
    Properties:
      Encrypted: true
      PerformanceMode: generalPurpose
      ThroughputMode: elastic
      LifecyclePolicies:                      # gamla dokument flyttas till billigare lagring
        - TransitionToIA: AFTER_30_DAYS
        - TransitionToPrimaryStorageClass: AFTER_1_ACCESS
      FileSystemPolicy:                       # bara krypterade NFS-anslutningar
        Version: "2012-10-17"
        Statement:
          - Sid: MonteraViaMountTarget
            Effect: Allow
            Principal: { AWS: "*" }
            Action:
              - elasticfilesystem:ClientMount
              - elasticfilesystem:ClientWrite
              - elasticfilesystem:ClientRootAccess
            Condition:
              Bool: { "elasticfilesystem:AccessedViaMountTarget": "true" }
          - Sid: BaraTls
            Effect: Deny
            Principal: { AWS: "*" }
            Action: "*"
            Condition:
              Bool: { "aws:SecureTransport": "false" }
      FileSystemTags: [{ Key: Name, Value: !Sub "${Prefix}-efs" }]

  MountTargetA:
    Type: AWS::EFS::MountTarget
    Properties:
      FileSystemId: !Ref FileSystem
      SubnetId: !ImportValue { "Fn::Sub": "${Prefix}-PrivateSubnetAId" }
      SecurityGroups: [!ImportValue { "Fn::Sub": "${Prefix}-EfsSgId" }]
  MountTargetB:
    Type: AWS::EFS::MountTarget
    Properties:
      FileSystemId: !Ref FileSystem
      SubnetId: !ImportValue { "Fn::Sub": "${Prefix}-PrivateSubnetBId" }
      SecurityGroups: [!ImportValue { "Fn::Sub": "${Prefix}-EfsSgId" }]

Outputs:
  DbEndpoint:
    Value: !GetAtt Database.Endpoint.Address
    Export: { Name: !Sub "${Prefix}-DbEndpoint" }
  DbInstanceId:
    Value: !Ref Database
    Export: { Name: !Sub "${Prefix}-DbInstanceId" }
  DbSecretArn:
    Value: !Ref DbSecret
    Export: { Name: !Sub "${Prefix}-DbSecretArn" }
  WpSaltSecretArn:
    Value: !Ref WpSaltSecret
    Export: { Name: !Sub "${Prefix}-WpSaltSecretArn" }
  WpAdminSecretArn:
    Value: !Ref WpAdminSecret
    Export: { Name: !Sub "${Prefix}-WpAdminSecretArn" }
  EfsId:
    Value: !Ref FileSystem
    Export: { Name: !Sub "${Prefix}-EfsId" }
```

*nordvik-webb.yaml*
```yaml
AWSTemplateFormatVersion: "2010-09-09"
Description: >
  Nordvik Fastigheter AB - webbstacken. IAM-roll och instance profile for
  webbservrarna, CloudWatch-agentens konfiguration och log groups samt bastion.
  Sjalva webbservrarna startas av Auto Scaling-gruppen i nordvik-skala.

Parameters:
  Prefix:
    Type: String
    Default: nordvik
  KeyName:
    Type: AWS::EC2::KeyPair::KeyName
    Default: aws_webserver
  LatestAmiId:
    Type: AWS::SSM::Parameter::Value<AWS::EC2::Image::Id>
    Default: /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64
  LogRetentionDays:
    Type: Number
    Default: 30
    AllowedValues: [7, 14, 30, 60, 90]
    Description: Hur lange serverloggarna sparas i CloudWatch Logs

Resources:
  # ================= Webbserverns roll: exakt det servrarna behover =================
  WebRole:
    Type: AWS::IAM::Role
    Properties:
      RoleName: !Sub "${Prefix}-web-role"
      Description: Webbservrarna lasar sina hemligheter, skriver och laser backup utan att kunna radera, skickar matvarden och loggar
      AssumeRolePolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Effect: Allow
            Principal: { Service: ec2.amazonaws.com }
            Action: sts:AssumeRole
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy   # matvarden, loggar och agentens konfiguration
      Policies:
        - PolicyName: LasHemligheter
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Allow
                Action: secretsmanager:GetSecretValue
                Resource:
                  - !ImportValue { "Fn::Sub": "${Prefix}-DbSecretArn" }
                  - !ImportValue { "Fn::Sub": "${Prefix}-WpSaltSecretArn" }
                  - !ImportValue { "Fn::Sub": "${Prefix}-WpAdminSecretArn" }
        - PolicyName: BackupLasOchSkrivInteRadera
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Sid: SkrivOchLasBackup
                Effect: Allow
                Action: [s3:PutObject, s3:GetObject]
                Resource:
                  - !Sub ["${B}/db/*", { B: !ImportValue { "Fn::Sub": "${Prefix}-BackupBucketArn" } }]
                  - !Sub ["${B}/files/*", { B: !ImportValue { "Fn::Sub": "${Prefix}-BackupBucketArn" } }]
              - Sid: ListaBackup                # aws s3 sync jamfor med det som redan finns
                Effect: Allow
                Action: s3:ListBucket
                Resource: !ImportValue { "Fn::Sub": "${Prefix}-BackupBucketArn" }
                Condition:
                  StringLike: { "s3:prefix": ["db/*", "files/*", "db/", "files/"] }
              - Sid: AldrigRadera                # uttryckligt nej, galler aven om nagon lagger till mer
                Effect: Deny
                Action:
                  - s3:DeleteObject
                  - s3:DeleteObjectVersion
                  - s3:PutLifecycleConfiguration
                  - s3:PutBucketVersioning
                  - s3:PutBucketPolicy
                  - s3:DeleteBucket
                Resource:
                  - !ImportValue { "Fn::Sub": "${Prefix}-BackupBucketArn" }
                  - !Sub ["${B}/*", { B: !ImportValue { "Fn::Sub": "${Prefix}-BackupBucketArn" } }]
        - PolicyName: ValjBackupServer           # bara en server i gruppen tar backup
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Allow
                Action: autoscaling:DescribeAutoScalingGroups
                Resource: "*"                   # API:et stoder inte resursbegransning
        - PolicyName: SignaleraKlar
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Allow
                Action: cloudformation:SignalResource
                Resource: !Sub "arn:aws:cloudformation:${AWS::Region}:${AWS::AccountId}:stack/${Prefix}-skala/*"

  WebInstanceProfile:
    Type: AWS::IAM::InstanceProfile
    Properties:
      InstanceProfileName: !Sub "${Prefix}-web-profile"
      Roles: [!Ref WebRole]

  # ================= CloudWatch-agenten =================
  # Ligger har sa att konfigurationen och log groups finns innan forsta servern startar.
  AgentConfig:
    Type: AWS::SSM::Parameter
    Properties:
      Name: !Sub "AmazonCloudWatch-${Prefix}"
      Type: String
      Description: CloudWatch-agentens konfiguration for Nordviks webbservrar
      Value: !Sub |
        {
          "agent": { "metrics_collection_interval": 60, "run_as_user": "root" },
          "metrics": {
            "namespace": "CWAgent",
            "append_dimensions": {
              "AutoScalingGroupName": "${!aws:AutoScalingGroupName}",
              "InstanceId": "${!aws:InstanceId}"
            },
            "aggregation_dimensions": [["AutoScalingGroupName"]],
            "metrics_collected": {
              "mem":  { "measurement": ["mem_used_percent"] },
              "disk": { "measurement": ["used_percent"], "resources": ["/"], "drop_device": true }
            }
          },
          "logs": {
            "logs_collected": {
              "files": {
                "collect_list": [
                  { "file_path": "/var/log/httpd/access_log",      "log_group_name": "${AccessLogGroup}",    "log_stream_name": "{instance_id}" },
                  { "file_path": "/var/log/httpd/error_log",       "log_group_name": "${ErrorLogGroup}",     "log_stream_name": "{instance_id}" },
                  { "file_path": "/var/log/cloud-init-output.log", "log_group_name": "${CloudInitLogGroup}", "log_stream_name": "{instance_id}" },
                  { "file_path": "/var/log/nordvik-backup.log",    "log_group_name": "${BackupLogGroup}",    "log_stream_name": "{instance_id}" },
                  { "file_path": "/var/log/secure",                "log_group_name": "${SecureLogGroup}",    "log_stream_name": "{instance_id}" }
                ]
              }
            }
          }
        }

  AccessLogGroup:
    Type: AWS::Logs::LogGroup
    Properties: { LogGroupName: !Sub "/${Prefix}/httpd/access", RetentionInDays: !Ref LogRetentionDays }
  ErrorLogGroup:
    Type: AWS::Logs::LogGroup
    Properties: { LogGroupName: !Sub "/${Prefix}/httpd/error", RetentionInDays: !Ref LogRetentionDays }
  CloudInitLogGroup:
    Type: AWS::Logs::LogGroup
    Properties: { LogGroupName: !Sub "/${Prefix}/cloud-init", RetentionInDays: !Ref LogRetentionDays }
  BackupLogGroup:
    Type: AWS::Logs::LogGroup
    Properties: { LogGroupName: !Sub "/${Prefix}/backup", RetentionInDays: !Ref LogRetentionDays }
  SecureLogGroup:                             # SSH-inloggningar, vem som loggat in och nar
    Type: AWS::Logs::LogGroup
    Properties: { LogGroupName: !Sub "/${Prefix}/secure", RetentionInDays: !Ref LogRetentionDays }

  # ================= Bastion, enda vagen in med SSH =================
  # Ingen IAM-roll: bastion ska bara vidarebefordra SSH och behover inga AWS-rattigheter.
  Bastion:
    Type: AWS::EC2::Instance
    Properties:
      ImageId: !Ref LatestAmiId
      InstanceType: t3.micro
      KeyName: !Ref KeyName
      SubnetId: !ImportValue { "Fn::Sub": "${Prefix}-PublicSubnetAId" }
      SecurityGroupIds: [!ImportValue { "Fn::Sub": "${Prefix}-BastionSgId" }]
      MetadataOptions: { HttpTokens: required }
      Tags: [{ Key: Name, Value: !Sub "${Prefix}-bastion" }]

Outputs:
  WebRoleArn:
    Value: !GetAtt WebRole.Arn
    Export: { Name: !Sub "${Prefix}-WebRoleArn" }
  WebInstanceProfileArn:
    Value: !GetAtt WebInstanceProfile.Arn
    Export: { Name: !Sub "${Prefix}-WebInstanceProfileArn" }
  BastionPublicIp:
    Value: !GetAtt Bastion.PublicIp
  BastionInstanceId:
    Value: !Ref Bastion
  AgentConfigParameter:
    Value: !Ref AgentConfig
    Export: { Name: !Sub "${Prefix}-AgentConfigParameter" }
  AccessLogGroupName:
    Value: !Ref AccessLogGroup
    Export: { Name: !Sub "${Prefix}-AccessLogGroup" }
  ErrorLogGroupName:
    Value: !Ref ErrorLogGroup
    Export: { Name: !Sub "${Prefix}-ErrorLogGroup" }
  BackupLogGroupName:
    Value: !Ref BackupLogGroup
    Export: { Name: !Sub "${Prefix}-BackupLogGroup" }
  SecureLogGroupName:
    Value: !Ref SecureLogGroup
    Export: { Name: !Sub "${Prefix}-SecureLogGroup" }
```

*nordvik-skala.yaml*
```yaml
AWSTemplateFormatVersion: "2010-09-09"
Description: >
  Nordvik Fastigheter AB - skalstacken. Application Load Balancer, launch template
  med user data, Auto Scaling-grupp over tva zoner med target tracking och
  schemalagd skalning infor manadsskiftet, samt automatisk nattlig backup till S3.
  Nya servrar installerar och konfigurerar sig sjalva, utan handpalaggning.

Parameters:
  Prefix:
    Type: String
    Default: nordvik
  KeyName:
    Type: AWS::EC2::KeyPair::KeyName
    Default: aws_webserver
  InstanceType:
    Type: String
    Default: t3.micro
    AllowedValues: [t3.micro, t3.small]
    Description: Nordviks matning, en t3.micro klarar cirka 30 samtidiga besokare vid 70 % CPU
  LatestAmiId:
    Type: AWS::SSM::Parameter::Value<AWS::EC2::Image::Id>
    Default: /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64
  MinSize:
    Type: Number
    Default: 2
    Description: En server i varje zon. Klarar normaltrafiken (10-20) aven om en zon faller.
  MaxSize:
    Type: Number
    Default: 6
    Description: 120 besokare / cirka 21 per server vid 50 % CPU = 6 servrar
  DesiredCapacity:
    Type: Number
    Default: 2
  CpuTarget:
    Type: Number
    Default: 50
    Description: Malvarde for medel-CPU, marginal till 70 % medan nya servrar startar
  PeakMinSize:
    Type: Number
    Default: 4
    Description: Golv under manadsskiftet (25:e till 2:a), servrarna ar igang innan toppen
  SiteVersion:
    Type: String
    Default: v1
    Description: Visas pa /version.html. Andras for att visa en rullande utrullning

Resources:
  # ================= Lastbalanseraren =================
  TargetGroup:
    Type: AWS::ElasticLoadBalancingV2::TargetGroup
    Properties:
      Name: !Sub "${Prefix}-web-tg"
      VpcId: !ImportValue { "Fn::Sub": "${Prefix}-VpcId" }
      Protocol: HTTP
      Port: 80
      TargetType: instance
      HealthCheckPath: /wp-login.php          # 200 nar PHP, wp-config och databasen fungerar
      Matcher: { HttpCode: "200" }
      HealthCheckIntervalSeconds: 15
      HealthyThresholdCount: 2
      UnhealthyThresholdCount: 3
      TargetGroupAttributes:
        - { Key: deregistration_delay.timeout_seconds, Value: "30" }

  LoadBalancer:
    Type: AWS::ElasticLoadBalancingV2::LoadBalancer
    Properties:
      Name: !Sub "${Prefix}-alb"
      Type: application
      Scheme: internet-facing
      IpAddressType: ipv4
      Subnets:
        - !ImportValue { "Fn::Sub": "${Prefix}-PublicSubnetAId" }
        - !ImportValue { "Fn::Sub": "${Prefix}-PublicSubnetBId" }
      SecurityGroups: [!ImportValue { "Fn::Sub": "${Prefix}-AlbSgId" }]
      LoadBalancerAttributes:
        - { Key: routing.http.drop_invalid_header_fields.enabled, Value: "true" }

  Listener:
    Type: AWS::ElasticLoadBalancingV2::Listener
    Properties:
      LoadBalancerArn: !Ref LoadBalancer
      Protocol: HTTP
      Port: 80
      DefaultActions:
        - Type: forward
          TargetGroupArn: !Ref TargetGroup

  # ================= Ritningen for varje ny server =================
  LaunchTemplate:
    Type: AWS::EC2::LaunchTemplate
    Properties:
      LaunchTemplateName: !Sub "${Prefix}-web-lt"
      LaunchTemplateData:
        ImageId: !Ref LatestAmiId
        InstanceType: !Ref InstanceType
        KeyName: !Ref KeyName
        SecurityGroupIds: [!ImportValue { "Fn::Sub": "${Prefix}-WebSgId" }]
        IamInstanceProfile:
          Arn: !ImportValue { "Fn::Sub": "${Prefix}-WebInstanceProfileArn" }
        Monitoring: { Enabled: true }         # CPU varje minut, gruppen reagerar snabbare
        MetadataOptions: { HttpTokens: required, HttpPutResponseHopLimit: 1 }
        BlockDeviceMappings:
          - DeviceName: /dev/xvda
            Ebs: { VolumeSize: 8, VolumeType: gp3, Encrypted: true, DeleteOnTermination: true }
        TagSpecifications:
          - ResourceType: instance
            Tags: [{ Key: Name, Value: !Sub "${Prefix}-web" }]
        UserData:
          Fn::Base64: !Sub
            - |
              #!/bin/bash
              export HOME=/root
              # 1. Programvara, CloudWatch-agenten, cron for backup och rsyslog for /var/log/secure
              dnf install -y httpd php php-mysqlnd php-gd php-mbstring php-xml php-intl mariadb105 \
                amazon-efs-utils aws-cfn-bootstrap amazon-cloudwatch-agent cronie rsyslog
              systemctl enable --now httpd php-fpm crond rsyslog
              /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl -a fetch-config -m ec2 -s -c ssm:${AgentConfigParameter}
              curl -s -o /etc/pki/ca-trust/source/anchors/rds-global-bundle.pem https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem
              update-ca-trust

              # 2. EFS pa wp-content med TLS, aven efter omstart
              mkdir -p /var/www/html/wp-content
              echo "${EfsId}:/ /var/www/html/wp-content efs _netdev,noresvport,tls,nofail 0 0" >> /etc/fstab
              for i in $(seq 1 30); do
                mount -a && mountpoint -q /var/www/html/wp-content && break
                sleep 10
              done

              # 3. WordPress, -n skriver inte over det som redan finns pa EFS
              cd /tmp
              curl -sO https://wordpress.org/latest.tar.gz
              tar -xzf latest.tar.gz
              cp -rn /tmp/wordpress/. /var/www/html/

              # 4. Hemligheterna fran Secrets Manager med serverns IAM-roll, inga nycklar pa servern
              hamta () { aws secretsmanager get-secret-value --secret-id "$1" --region ${AWS::Region} --query SecretString --output text; }
              falt () { python3 -c "import sys, json; print(json.load(sys.stdin)['$1'])"; }
              DB=$(hamta "${DbSecretArn}")
              DB_USER=$(echo "$DB" | falt username)
              DB_PASS=$(echo "$DB" | falt password)
              export SALT_SEED=$(hamta "${WpSaltSecretArn}")
              ADMIN=$(hamta "${WpAdminSecretArn}")
              WP_ADMIN_USER=$(echo "$ADMIN" | falt username)
              WP_ADMIN_PASS=$(echo "$ADMIN" | falt password)

              # 5. wp-config: databas over TLS, lastbalanserarens adress, ingen filredigering i wp-admin
              cd /var/www/html
              cp wp-config-sample.php wp-config.php
              sed -i "s/database_name_here/wordpress/" wp-config.php
              sed -i "s/username_here/$DB_USER/" wp-config.php
              sed -i "s/password_here/$DB_PASS/" wp-config.php
              sed -i "s/'localhost'/'${DbEndpoint}'/" wp-config.php
              sed -i "/That's all, stop editing/i define( 'MYSQL_CLIENT_FLAGS', MYSQLI_CLIENT_SSL );" wp-config.php
              sed -i "/That's all, stop editing/i define( 'WP_HOME', 'http://${LoadBalancer.DNSName}' );" wp-config.php
              sed -i "/That's all, stop editing/i define( 'WP_SITEURL', 'http://${LoadBalancer.DNSName}' );" wp-config.php
              sed -i "/That's all, stop editing/i define( 'DISALLOW_FILE_EDIT', true );" wp-config.php

              # 6. Samma salts pa alla servrar, harledda fran den gemensamma hemligheten
              python3 - <<'PY'
              import hashlib, os, re
              seed = os.environ["SALT_SEED"]
              path = "/var/www/html/wp-config.php"
              out = []
              for line in open(path).read().split("\n"):
                  m = re.match(r"define\(\s*'(\w+)',\s*'put your unique phrase here'", line)
                  if m:
                      line = "define( '%s', '%s' );" % (m.group(1), hashlib.sha256((seed + m.group(1)).encode()).hexdigest())
                  out.append(line)
              open(path, "w").write("\n".join(out))
              PY
              unset SALT_SEED
              chmod 640 wp-config.php

              # 7. Installera WordPress om det inte redan ar gjort
              curl -s -o /usr/local/bin/wp https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
              chmod +x /usr/local/bin/wp
              sleep $((RANDOM % 20))                # tva servrar ska inte installera samtidigt
              wp core is-installed --path=/var/www/html --allow-root || \
                wp core install --path=/var/www/html --allow-root --url="http://${LoadBalancer.DNSName}" \
                  --title="Nordvik Fastigheter - Hyresgastportal" --admin_user="$WP_ADMIN_USER" \
                  --admin_password="$WP_ADMIN_PASS" --admin_email="drift@example.com" --skip-email

              # 8. Nattlig backup till S3: databasdump och filspegel
              cat > /usr/local/bin/nordvik-backup.sh <<'BACKUP'
              #!/bin/bash
              # Kors av cron pa alla servrar, men bara servern med lagst instans-ID i gruppen tar backup.
              # Manuellt: sudo /usr/local/bin/nordvik-backup.sh --force
              set -o pipefail
              REGION=${AWS::Region}
              BUCKET=${BackupBucketName}
              logg () { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }
              matvarde () { aws cloudwatch put-metric-data --region $REGION --namespace Nordvik/Backup --metric-name BackupOk --dimensions Site=${Prefix} --value $1; }
              fel () { logg "FEL: $1"; matvarde 0; rm -f /tmp/nordvik-db-*.sql.gz; exit 1; }
              T=$(curl -s -X PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 60")
              IID=$(curl -s -H "X-aws-ec2-metadata-token: $T" http://169.254.169.254/latest/meta-data/instance-id)
              if [ "$1" != "--force" ]; then
                FORST=$(aws autoscaling describe-auto-scaling-groups --region $REGION --auto-scaling-group-names ${Prefix}-web-asg \
                  --query "sort(AutoScalingGroups[0].Instances[?LifecycleState=='InService'].InstanceId)[0]" --output text)
                [ "$FORST" = "$IID" ] || { logg "Hoppar over, $FORST tar backup"; exit 0; }
              fi
              logg "Backup startar pa $IID"
              S=$(aws secretsmanager get-secret-value --region $REGION --secret-id ${DbSecretArn} --query SecretString --output text) || fel "kunde inte lasa hemligheten"
              U=$(echo "$S" | python3 -c 'import sys, json; print(json.load(sys.stdin)["username"])')
              export MYSQL_PWD=$(echo "$S" | python3 -c 'import sys, json; print(json.load(sys.stdin)["password"])')
              FIL=/tmp/nordvik-db-$(date -u +%Y%m%d-%H%M%S).sql.gz
              mysqldump -h ${DbEndpoint} -u "$U" --ssl --single-transaction --routines wordpress | gzip > $FIL || fel "mysqldump misslyckades"
              unset MYSQL_PWD
              STORLEK=$(stat -c %s $FIL)
              [ "$STORLEK" -gt 1000 ] || fel "dumpen ar bara $STORLEK byte"
              aws s3 cp $FIL s3://$BUCKET/db/ --region $REGION --only-show-errors || fel "uppladdning av databasen misslyckades"
              rm -f $FIL
              logg "Databas klar: $STORLEK byte till s3://$BUCKET/db/"
              mkdir -p /var/www/html/wp-content/uploads
              aws s3 sync /var/www/html/wp-content/uploads s3://$BUCKET/files/uploads/ --region $REGION --only-show-errors || fel "synk av filerna misslyckades"
              logg "Filer klara: s3://$BUCKET/files/uploads/"
              matvarde 1
              logg "Backup klar"
              BACKUP
              chmod 750 /usr/local/bin/nordvik-backup.sh
              touch /var/log/nordvik-backup.log
              echo "15 2 * * * root /usr/local/bin/nordvik-backup.sh >> /var/log/nordvik-backup.log 2>&1" > /etc/cron.d/nordvik-backup

              # 9. Versionssida: version, instans och zon
              TOKEN=$(curl -s -X PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
              IID=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/instance-id)
              AZ=$(curl -s -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/placement/availability-zone)
              echo "Nordvik ${SiteVersion} - $IID - $AZ" > /var/www/html/version.html

              # 10. Behorigheter och omstart
              rm -f /var/www/html/index.html
              chown -R apache:apache /var/www/html
              systemctl restart php-fpm httpd

              # 11. Signalera CloudFormation forst nar wp-login.php svarar 200
              RC=1
              for i in $(seq 1 20); do
                [ "$(curl -s -o /dev/null -w '%{http_code}' http://localhost/wp-login.php)" = "200" ] && RC=0 && break
                sleep 15
              done
              /opt/aws/bin/cfn-signal -e $RC --stack ${AWS::StackName} --resource WebAsg --region ${AWS::Region}
            - EfsId: !ImportValue { "Fn::Sub": "${Prefix}-EfsId" }
              AgentConfigParameter: !ImportValue { "Fn::Sub": "${Prefix}-AgentConfigParameter" }
              DbEndpoint: !ImportValue { "Fn::Sub": "${Prefix}-DbEndpoint" }
              DbSecretArn: !ImportValue { "Fn::Sub": "${Prefix}-DbSecretArn" }
              WpSaltSecretArn: !ImportValue { "Fn::Sub": "${Prefix}-WpSaltSecretArn" }
              WpAdminSecretArn: !ImportValue { "Fn::Sub": "${Prefix}-WpAdminSecretArn" }
              BackupBucketName: !ImportValue { "Fn::Sub": "${Prefix}-BackupBucketName" }

  # ================= Gruppen =================
  WebAsg:
    Type: AWS::AutoScaling::AutoScalingGroup
    DependsOn: Listener
    CreationPolicy:
      ResourceSignal:
        Count: !Ref DesiredCapacity
        Timeout: PT20M
    UpdatePolicy:
      AutoScalingRollingUpdate:               # ny version av launch templaten, en server i taget
        MinInstancesInService: !Ref DesiredCapacity
        MaxBatchSize: 1
        PauseTime: PT20M
        WaitOnResourceSignals: true
        SuspendProcesses: [HealthCheck, ReplaceUnhealthy, AZRebalance, AlarmNotification, ScheduledActions]
      AutoScalingScheduledAction:
        IgnoreUnmodifiedGroupSizeProperties: true   # en uppdatering av stacken mitt i manadsskiftet nollstaller inte golvet
    Properties:
      AutoScalingGroupName: !Sub "${Prefix}-web-asg"
      LaunchTemplate:
        LaunchTemplateId: !Ref LaunchTemplate
        Version: !GetAtt LaunchTemplate.LatestVersionNumber
      VPCZoneIdentifier:
        - !ImportValue { "Fn::Sub": "${Prefix}-PublicSubnetAId" }
        - !ImportValue { "Fn::Sub": "${Prefix}-PublicSubnetBId" }
      TargetGroupARNs: [!Ref TargetGroup]
      MinSize: !Ref MinSize
      MaxSize: !Ref MaxSize
      DesiredCapacity: !Ref DesiredCapacity
      HealthCheckType: ELB
      HealthCheckGracePeriod: 600
      MetricsCollection:
        - Granularity: 1Minute

  CpuScalingPolicy:
    Type: AWS::AutoScaling::ScalingPolicy
    Properties:
      AutoScalingGroupName: !Ref WebAsg
      PolicyType: TargetTrackingScaling
      EstimatedInstanceWarmup: 300
      TargetTrackingConfiguration:
        PredefinedMetricSpecification:
          PredefinedMetricType: ASGAverageCPUUtilization
        TargetValue: !Ref CpuTarget

  # ================= Manadsskiftet: kand topp, skala i forvag =================
  # Target tracking reagerar forst nar CPU redan stigit, och en ny server tar cirka
  # 5 minuter. Toppen den 25:e till 2:a ar kand, darfor hojs golvet innan den borjar.
  PeakStart:
    Type: AWS::AutoScaling::ScheduledAction
    Properties:
      AutoScalingGroupName: !Ref WebAsg
      MinSize: !Ref PeakMinSize
      Recurrence: "0 6 25 * *"                # den 25:e kl 06:00
      TimeZone: Europe/Stockholm
  PeakEnd:
    Type: AWS::AutoScaling::ScheduledAction
    Properties:
      AutoScalingGroupName: !Ref WebAsg
      MinSize: !Ref MinSize
      Recurrence: "0 1 3 * *"                 # den 3:e kl 01:00, efter sista dagen
      TimeZone: Europe/Stockholm

Outputs:
  SiteUrl:
    Value: !Sub "http://${LoadBalancer.DNSName}"
    Export: { Name: !Sub "${Prefix}-SiteUrl" }
  AsgName:
    Value: !Ref WebAsg
    Export: { Name: !Sub "${Prefix}-AsgName" }
  AsgMaxSize:
    Value: !Ref MaxSize
    Export: { Name: !Sub "${Prefix}-AsgMaxSize" }
  AlbFullName:
    Value: !GetAtt LoadBalancer.LoadBalancerFullName
    Export: { Name: !Sub "${Prefix}-AlbFullName" }
  TargetGroupFullName:
    Value: !GetAtt TargetGroup.TargetGroupFullName
    Export: { Name: !Sub "${Prefix}-TargetGroupFullName" }
  ListenerArn:                                # for nordvik-fargate: viktad routing pa samma ALB
    Value: !Ref Listener
    Export: { Name: !Sub "${Prefix}-ListenerArn" }
  TargetGroupArn:
    Value: !Ref TargetGroup
    Export: { Name: !Sub "${Prefix}-TargetGroupArn" }
```

*nordvik-overvakning.yaml*
```yaml
AWSTemplateFormatVersion: "2010-09-09"
Description: >
  Nordvik Fastigheter AB - overvakningsstacken. SNS-topic till Nordviks driftmejl,
  larm pa CPU, minne, disk, sjuka servrar, 5xx, sajtkoll, backup, kapacitet och
  databasen, dashboarden nordvik-drift, sparade Logs Insights-fragor och
  Lambda-funktionen nordvik-sajtkoll. Importerar fran ovriga stackar. Byggs sist och rivs forst.

Parameters:
  Prefix:
    Type: String
    Default: nordvik
  AlarmEmail:
    Type: String
    Description: Nordviks driftmejl, under arbetet din egen. Skickas vid korning, ligger inte i repot
    AllowedPattern: '^[^@\s]+@[^@\s]+\.[^@\s]+$'
  CpuThreshold:
    Type: Number
    Default: 70
    Description: Medel-CPU i gruppen. Target tracking siktar pa 50, over 70 hanger skalningen inte med
  MemThreshold:
    Type: Number
    Default: 80
    Description: Nordviks krav, minne over 80 procent pa den server som har mest
  DiskThreshold:
    Type: Number
    Default: 80
    Description: Nordviks krav, disk over 80 procent pa den server som har mest
  MaxServers:
    Type: Number
    Default: 6
    Description: Samma som MaxSize i skalstacken. Star gruppen pa max kan den inte skala mer

Resources:
  # ================= Kanalen for larm =================
  AlarmTopic:
    Type: AWS::SNS::Topic
    Properties:
      TopicName: !Sub "${Prefix}-driftlarm"
      DisplayName: Nordvik driftlarm

  AlarmSubscription:                        # maste bekraftas med lanken i mailet
    Type: AWS::SNS::Subscription
    Properties:
      TopicArn: !Ref AlarmTopic
      Protocol: email
      Endpoint: !Ref AlarmEmail

  # ================= Larm pa gruppen, inte pa enskilda instanser =================
  CpuAlarm:
    Type: AWS::CloudWatch::Alarm
    Properties:
      AlarmName: !Sub "${Prefix}-cpu-hog"
      AlarmDescription: >
        Medel-CPU i gruppen over 70 procent i 5 minuter. Skalningen hanger inte med eller
        gruppen star pa max 6. Titta pa gruppens Activity och larmet nordvik-kapacitet.
      Namespace: AWS/EC2
      MetricName: CPUUtilization
      Dimensions:
        - Name: AutoScalingGroupName
          Value: !ImportValue { "Fn::Sub": "${Prefix}-AsgName" }
      Statistic: Average
      Period: 300
      EvaluationPeriods: 1
      Threshold: !Ref CpuThreshold
      ComparisonOperator: GreaterThanThreshold
      AlarmActions: [!Ref AlarmTopic]
      OKActions: [!Ref AlarmTopic]

  MemoryAlarm:
    Type: AWS::CloudWatch::Alarm
    Properties:
      AlarmName: !Sub "${Prefix}-minne"
      AlarmDescription: >
        Minst en server anvander mer minne an troskeln. Sok i error-loggen efter PHP-fel
        och overvag en storre instanstyp.
      Namespace: CWAgent
      MetricName: mem_used_percent
      Dimensions:
        - Name: AutoScalingGroupName
          Value: !ImportValue { "Fn::Sub": "${Prefix}-AsgName" }
      Statistic: Maximum                    # varsta servern, ett medel doljer en server med slut pa minne
      Period: 300
      EvaluationPeriods: 1
      Threshold: !Ref MemThreshold
      ComparisonOperator: GreaterThanThreshold
      AlarmActions: [!Ref AlarmTopic]
      OKActions: [!Ref AlarmTopic]

  DiskAlarm:
    Type: AWS::CloudWatch::Alarm
    Properties:
      AlarmName: !Sub "${Prefix}-disk"
      AlarmDescription: >
        Rotdisken pa minst en server ar fullare an troskeln. Kontrollera loggar och
        temporara filer. Servern kan bytas ut med instance refresh.
      Namespace: CWAgent
      MetricName: disk_used_percent
      Dimensions:
        - Name: AutoScalingGroupName
          Value: !ImportValue { "Fn::Sub": "${Prefix}-AsgName" }
      Statistic: Maximum
      Period: 300
      EvaluationPeriods: 1
      Threshold: !Ref DiskThreshold
      ComparisonOperator: GreaterThanThreshold
      AlarmActions: [!Ref AlarmTopic]
      OKActions: [!Ref AlarmTopic]

  UnhealthyAlarm:
    Type: AWS::CloudWatch::Alarm
    Properties:
      AlarmName: !Sub "${Prefix}-unhealthy"
      AlarmDescription: >
        Minst en server har varit unhealthy i 3 minuter. Gruppen ersatter den, men om
        larmet aterkommer ar felet i launch templaten eller databasen. Las Reason i Targets.
      Namespace: AWS/ApplicationELB
      MetricName: UnHealthyHostCount
      Dimensions:
        - Name: TargetGroup
          Value: !ImportValue { "Fn::Sub": "${Prefix}-TargetGroupFullName" }
        - Name: LoadBalancer
          Value: !ImportValue { "Fn::Sub": "${Prefix}-AlbFullName" }
      Statistic: Maximum
      Period: 60
      EvaluationPeriods: 3
      DatapointsToAlarm: 3
      Threshold: 1
      ComparisonOperator: GreaterThanOrEqualToThreshold
      TreatMissingData: notBreaching
      AlarmActions: [!Ref AlarmTopic]
      OKActions: [!Ref AlarmTopic]

  Target5xxAlarm:
    Type: AWS::CloudWatch::Alarm
    Properties:
      AlarmName: !Sub "${Prefix}-5xx"
      AlarmDescription: >
        WordPress svarar med serverfel. Ofta databasen. Sok i error-loggen med
        Logs Insights-fragan nordvik/fel-senaste-timmen.
      Namespace: AWS/ApplicationELB
      MetricName: HTTPCode_Target_5XX_Count
      Dimensions:
        - Name: LoadBalancer
          Value: !ImportValue { "Fn::Sub": "${Prefix}-AlbFullName" }
      Statistic: Sum
      Period: 300
      EvaluationPeriods: 1
      Threshold: 10
      ComparisonOperator: GreaterThanOrEqualToThreshold
      TreatMissingData: notBreaching        # inga fel ger inga datapunkter
      AlarmActions: [!Ref AlarmTopic]       # inget OK-mail: fel som kommer och gar ger annars brus

  SiteCheckAlarm:
    Type: AWS::CloudWatch::Alarm
    Properties:
      AlarmName: !Sub "${Prefix}-sajtkoll"
      AlarmDescription: >
        Sajten svarade inte utifran tva kontroller i rad, eller sa har kontrollen slutat
        koras. Surfa till sajten och titta pa Targets och nordvik-sajtkolls logg.
      Namespace: Nordvik/SiteCheck
      MetricName: Available
      Dimensions:
        - Name: Site
          Value: !Ref Prefix
      Statistic: Minimum
      Period: 300
      EvaluationPeriods: 2
      DatapointsToAlarm: 2
      Threshold: 1
      ComparisonOperator: LessThanThreshold
      TreatMissingData: breaching           # en tyst kontroll ar ocksa ett fel
      AlarmActions: [!Ref AlarmTopic]
      OKActions: [!Ref AlarmTopic]

  BackupAlarm:
    Type: AWS::CloudWatch::Alarm
    Properties:
      AlarmName: !Sub "${Prefix}-backup"
      AlarmDescription: >
        Ingen lyckad backup det senaste dygnet. Las loggen /nordvik/backup och kor
        sudo /usr/local/bin/nordvik-backup.sh --force pa en webbserver via bastion.
      Namespace: Nordvik/Backup
      MetricName: BackupOk
      Dimensions:
        - Name: Site
          Value: !Ref Prefix
      Statistic: Maximum
      Period: 86400
      EvaluationPeriods: 1
      Threshold: 1
      ComparisonOperator: LessThanThreshold
      TreatMissingData: breaching           # en backup som inte kordes alls ar ocksa ett fel
      AlarmActions: [!Ref AlarmTopic]
      OKActions: [!Ref AlarmTopic]

  CapacityAlarm:
    Type: AWS::CloudWatch::Alarm
    Properties:
      AlarmName: !Sub "${Prefix}-kapacitet"
      AlarmDescription: >
        Gruppen har statt pa max antal servrar i 15 minuter och kan inte skala mer.
        Fler besokare an berakningen pa 120. Ta stallning till hogre MaxSize eller t3.small.
      Namespace: AWS/AutoScaling
      MetricName: GroupInServiceInstances
      Dimensions:
        - Name: AutoScalingGroupName
          Value: !ImportValue { "Fn::Sub": "${Prefix}-AsgName" }
      Statistic: Minimum
      Period: 300
      EvaluationPeriods: 3
      Threshold: !Ref MaxServers
      ComparisonOperator: GreaterThanOrEqualToThreshold
      TreatMissingData: notBreaching
      AlarmActions: [!Ref AlarmTopic]
      OKActions: [!Ref AlarmTopic]

  DbCpuAlarm:
    Type: AWS::CloudWatch::Alarm
    Properties:
      AlarmName: !Sub "${Prefix}-db-cpu"
      AlarmDescription: >
        Databasens CPU over 80 procent i 15 minuter. Webbservrarna skalar, databasen
        gor det inte. Overvag db.t4g.small.
      Namespace: AWS/RDS
      MetricName: CPUUtilization
      Dimensions:
        - Name: DBInstanceIdentifier
          Value: !ImportValue { "Fn::Sub": "${Prefix}-DbInstanceId" }
      Statistic: Average
      Period: 300
      EvaluationPeriods: 3
      Threshold: 80
      ComparisonOperator: GreaterThanThreshold
      AlarmActions: [!Ref AlarmTopic]
      OKActions: [!Ref AlarmTopic]

  DbStorageAlarm:
    Type: AWS::CloudWatch::Alarm
    Properties:
      AlarmName: !Sub "${Prefix}-db-lagring"
      AlarmDescription: >
        Mindre an 2 GB ledigt i databasen. Lagringen vaxer automatiskt till taket i
        datastacken, kontrollera att taket racker.
      Namespace: AWS/RDS
      MetricName: FreeStorageSpace
      Dimensions:
        - Name: DBInstanceIdentifier
          Value: !ImportValue { "Fn::Sub": "${Prefix}-DbInstanceId" }
      Statistic: Minimum
      Period: 300
      EvaluationPeriods: 1
      Threshold: 2147483648
      ComparisonOperator: LessThanThreshold
      AlarmActions: [!Ref AlarmTopic]
      OKActions: [!Ref AlarmTopic]

  # ================= Serverless: sajtkoll utifran med Lambda =================
  SiteCheckLogGroup:                        # skapas forst sa att loggen far lagringstid
    Type: AWS::Logs::LogGroup
    Properties:
      LogGroupName: !Sub "/aws/lambda/${Prefix}-sajtkoll"
      RetentionInDays: 30

  SiteCheckRole:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Effect: Allow
            Principal: { Service: lambda.amazonaws.com }
            Action: sts:AssumeRole
      Policies:
        - PolicyName: loggar-och-matvarden
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Allow
                Action: [logs:CreateLogStream, logs:PutLogEvents]
                Resource: !GetAtt SiteCheckLogGroup.Arn
              - Effect: Allow                 # bara vart eget namespace, minsta mojliga rattighet
                Action: cloudwatch:PutMetricData
                Resource: "*"
                Condition:
                  StringEquals: { "cloudwatch:namespace": "Nordvik/SiteCheck" }

  SiteCheckFunction:
    Type: AWS::Lambda::Function
    DependsOn: SiteCheckLogGroup
    Properties:
      FunctionName: !Sub "${Prefix}-sajtkoll"
      Description: Fragar sajten utifran via lastbalanseraren och skickar resultatet till CloudWatch
      Runtime: python3.12
      Handler: index.handler
      Timeout: 20                           # standard 3 s ar for kort, sajten far 10 s pa sig
      MemorySize: 128
      Role: !GetAtt SiteCheckRole.Arn
      Environment:
        Variables:
          SITE_URL: !ImportValue { "Fn::Sub": "${Prefix}-SiteUrl" }
          SITE_NAME: !Ref Prefix
      Code:
        ZipFile: |
          import os, time, urllib.request
          import boto3

          cloudwatch = boto3.client("cloudwatch")

          def handler(event, context):
              url = os.environ["SITE_URL"].rstrip("/") + "/wp-login.php"
              site = os.environ["SITE_NAME"]
              ok = 0
              start = time.time()
              try:
                  with urllib.request.urlopen(url, timeout=10) as svar:
                      ok = 1 if svar.status == 200 else 0
              except Exception as fel:
                  print("Sajten svarade inte:", fel)
              ms = round((time.time() - start) * 1000)

              data = [{"MetricName": "Available", "Value": ok, "Unit": "Count",
                       "Dimensions": [{"Name": "Site", "Value": site}]}]
              if ok:
                  data.append({"MetricName": "ResponseTimeMs", "Value": ms, "Unit": "Milliseconds",
                               "Dimensions": [{"Name": "Site", "Value": site}]})
              cloudwatch.put_metric_data(Namespace="Nordvik/SiteCheck", MetricData=data)

              resultat = {"ok": ok, "ms": ms, "url": url}
              print(resultat)
              return resultat

  SiteCheckSchedule:
    Type: AWS::Events::Rule
    Properties:
      Name: !Sub "${Prefix}-sajtkoll-schema"
      Description: Kor sajtkollen var femte minut
      ScheduleExpression: rate(5 minutes)
      State: ENABLED
      Targets:
        - Id: sajtkoll
          Arn: !GetAtt SiteCheckFunction.Arn

  SiteCheckPermission:
    Type: AWS::Lambda::Permission
    Properties:
      FunctionName: !Ref SiteCheckFunction
      Action: lambda:InvokeFunction
      Principal: events.amazonaws.com
      SourceArn: !GetAtt SiteCheckSchedule.Arn

  # ================= Sparade fragor i Logs Insights =================
  QueryStatusCodes:
    Type: AWS::Logs::QueryDefinition
    Properties:
      Name: !Sub "${Prefix}/svar-per-statuskod"
      LogGroupNames: [!ImportValue { "Fn::Sub": "${Prefix}-AccessLogGroup" }]
      QueryString: |
        filter @message not like /ELB-HealthChecker/
        | parse @message '* - - [*] "* * *" * * *' as ip, time, method, path, proto, status, bytes, rest
        | stats count(*) as antal by status
        | sort antal desc

  QueryPerServer:
    Type: AWS::Logs::QueryDefinition
    Properties:
      Name: !Sub "${Prefix}/forfragningar-per-server"
      LogGroupNames: [!ImportValue { "Fn::Sub": "${Prefix}-AccessLogGroup" }]
      QueryString: |
        filter @message not like /ELB-HealthChecker/
        | stats count(*) as antal by @logStream
        | sort antal desc

  QueryErrors:
    Type: AWS::Logs::QueryDefinition
    Properties:
      Name: !Sub "${Prefix}/fel-senaste-timmen"
      LogGroupNames: [!ImportValue { "Fn::Sub": "${Prefix}-ErrorLogGroup" }]
      QueryString: |
        fields @timestamp, @logStream, @message
        | filter @message like /error|fatal|warn/
        | sort @timestamp desc
        | limit 50

  QueryBackup:
    Type: AWS::Logs::QueryDefinition
    Properties:
      Name: !Sub "${Prefix}/backup-senaste"
      LogGroupNames: [!ImportValue { "Fn::Sub": "${Prefix}-BackupLogGroup" }]
      QueryString: |
        fields @timestamp, @logStream, @message
        | filter @message not like /Hoppar over/
        | sort @timestamp desc
        | limit 20

  QuerySsh:
    Type: AWS::Logs::QueryDefinition
    Properties:
      Name: !Sub "${Prefix}/ssh-inloggningar"
      LogGroupNames: [!ImportValue { "Fn::Sub": "${Prefix}-SecureLogGroup" }]
      QueryString: |
        fields @timestamp, @logStream, @message
        | filter @message like /Accepted|Failed|Invalid user/
        | sort @timestamp desc
        | limit 50

  QueryRejected:
    Type: AWS::Logs::QueryDefinition
    Properties:
      Name: !Sub "${Prefix}/nekad-trafik"
      LogGroupNames: [!ImportValue { "Fn::Sub": "${Prefix}-FlowLogGroup" }]
      QueryString: |
        stats count(*) as forsok by srcAddr, dstPort
        | sort forsok desc
        | limit 20

  # ================= Dashboarden: mar portalen bra just nu? =================
  Dashboard:
    Type: AWS::CloudWatch::Dashboard
    Properties:
      DashboardName: !Sub "${Prefix}-drift"
      DashboardBody: !Sub
        - |
          {
            "widgets": [
              { "type": "alarm", "x": 0, "y": 0, "width": 24, "height": 3,
                "properties": { "title": "Larm: star alla i OK mar portalen bra",
                  "alarms": ["${CpuAlarm.Arn}", "${MemoryAlarm.Arn}", "${DiskAlarm.Arn}",
                             "${UnhealthyAlarm.Arn}", "${Target5xxAlarm.Arn}", "${SiteCheckAlarm.Arn}",
                             "${BackupAlarm.Arn}", "${CapacityAlarm.Arn}", "${DbCpuAlarm.Arn}", "${DbStorageAlarm.Arn}"] } },
              { "type": "metric", "x": 0, "y": 3, "width": 8, "height": 6,
                "properties": { "title": "CPU i gruppen (medel)", "region": "${AWS::Region}", "view": "timeSeries",
                  "stat": "Average", "period": 300,
                  "metrics": [["AWS/EC2", "CPUUtilization", "AutoScalingGroupName", "${AsgName}"]],
                  "annotations": { "horizontal": [{ "label": "Larm", "value": ${CpuThreshold} }] } } },
              { "type": "metric", "x": 8, "y": 3, "width": 8, "height": 6,
                "properties": { "title": "Minne och disk (varsta servern)", "region": "${AWS::Region}", "view": "timeSeries",
                  "stat": "Maximum", "period": 60,
                  "metrics": [["CWAgent", "mem_used_percent", "AutoScalingGroupName", "${AsgName}"],
                              ["CWAgent", "disk_used_percent", "AutoScalingGroupName", "${AsgName}"]],
                  "annotations": { "horizontal": [{ "label": "Larm", "value": ${MemThreshold} }] } } },
              { "type": "metric", "x": 16, "y": 3, "width": 8, "height": 6,
                "properties": { "title": "Friska och sjuka servrar", "region": "${AWS::Region}", "view": "timeSeries",
                  "stat": "Maximum", "period": 60,
                  "metrics": [["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", "${TgName}", "LoadBalancer", "${AlbName}"],
                              ["AWS/ApplicationELB", "UnHealthyHostCount", "TargetGroup", "${TgName}", "LoadBalancer", "${AlbName}"]] } },
              { "type": "metric", "x": 0, "y": 9, "width": 8, "height": 6,
                "properties": { "title": "Forfragningar och 5xx", "region": "${AWS::Region}", "view": "timeSeries",
                  "stat": "Sum", "period": 300,
                  "metrics": [["AWS/ApplicationELB", "RequestCount", "LoadBalancer", "${AlbName}"],
                              ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", "${AlbName}"]] } },
              { "type": "metric", "x": 8, "y": 9, "width": 8, "height": 6,
                "properties": { "title": "Svarstid utifran (sajtkoll) och fran servrarna", "region": "${AWS::Region}", "view": "timeSeries",
                  "period": 300,
                  "metrics": [["Nordvik/SiteCheck", "ResponseTimeMs", "Site", "${Prefix}", { "stat": "Average", "label": "Sajtkoll ms" }],
                              ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", "${AlbName}", { "stat": "Average", "label": "Servrar s", "yAxis": "right" }]] } },
              { "type": "metric", "x": 16, "y": 9, "width": 8, "height": 6,
                "properties": { "title": "Antal servrar i gruppen", "region": "${AWS::Region}", "view": "timeSeries",
                  "stat": "Maximum", "period": 60,
                  "metrics": [["AWS/AutoScaling", "GroupInServiceInstances", "AutoScalingGroupName", "${AsgName}"],
                              ["AWS/AutoScaling", "GroupDesiredCapacity", "AutoScalingGroupName", "${AsgName}"],
                              ["AWS/AutoScaling", "GroupMinSize", "AutoScalingGroupName", "${AsgName}"]],
                  "annotations": { "horizontal": [{ "label": "Max", "value": ${MaxServers} }] } } },
              { "type": "metric", "x": 0, "y": 15, "width": 12, "height": 6,
                "properties": { "title": "Databasen: CPU och anslutningar", "region": "${AWS::Region}", "view": "timeSeries",
                  "stat": "Average", "period": 300,
                  "metrics": [["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", "${DbId}"],
                              ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", "${DbId}", { "yAxis": "right" }]] } },
              { "type": "metric", "x": 12, "y": 15, "width": 12, "height": 6,
                "properties": { "title": "Backup (1 = lyckad)", "region": "${AWS::Region}", "view": "timeSeries",
                  "stat": "Maximum", "period": 3600,
                  "metrics": [["Nordvik/Backup", "BackupOk", "Site", "${Prefix}"]] } },
              { "type": "log", "x": 0, "y": 21, "width": 24, "height": 6,
                "properties": { "title": "Svar per statuskod, utan health checks", "region": "${AWS::Region}", "view": "table",
                  "query": "SOURCE '${AccessLog}' | filter @message not like /ELB-HealthChecker/ | parse @message '* - - [*] \"* * *\" * * *' as ip, time, method, path, proto, status, bytes, rest | stats count(*) as antal by status | sort antal desc" } }
            ]
          }
        - AsgName: !ImportValue { "Fn::Sub": "${Prefix}-AsgName" }
          AlbName: !ImportValue { "Fn::Sub": "${Prefix}-AlbFullName" }
          TgName: !ImportValue { "Fn::Sub": "${Prefix}-TargetGroupFullName" }
          AccessLog: !ImportValue { "Fn::Sub": "${Prefix}-AccessLogGroup" }
          DbId: !ImportValue { "Fn::Sub": "${Prefix}-DbInstanceId" }

Outputs:
  AlarmTopicArn:
    Value: !Ref AlarmTopic
  DashboardUrl:
    Value: !Sub "https://${AWS::Region}.console.aws.amazon.com/cloudwatch/home?region=${AWS::Region}#dashboards/dashboard/${Prefix}-drift"
  SiteCheckFunctionName:
    Value: !Ref SiteCheckFunction
```

*bygg-allt.sh*
```bash
#!/bin/bash
# bygg-allt.sh - Bygger Nordviks hyresgastportal fran repot:
#   konto -> backup -> natverk -> data -> webb -> skala -> overvakning
# Konto- och backupstacken skapas forsta gangen och finns sedan kvar mellan rivningarna.
# Kor i Git Bash eller CloudShell:
#   bash V49/bygg-allt.sh $(curl -s https://checkip.amazonaws.com) din@epost.se
# Argument:
#   1  din publika IP (blir AdminCidr /32). I drift: andring.sh natverk AdminCidr=198.51.100.0/24
#   2  e-post for larm och budget (Nordviks driftmejl i drift). Ligger inte i repot.
#   3  valfritt: prod (standard, Multi-AZ och 30 dagars RDS-backup), free (Multi-AZ, 1 dag, Free plan) eller test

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
```

*riv-allt.sh*
```bash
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
```

*andring.sh*
```bash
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
```

*nordvik-fargate.yaml*
```yaml
AWSTemplateFormatVersion: "2010-09-09"
Description: >
  Nordvik Fastigheter AB - proof of concept for steg 2 i cloud native-strategin.
  WordPress som container pa ECS Fargate, med samma RDS, EFS och hemligheter som
  EC2-servrarna och bakom samma ALB. En viktad lyssnarregel delar trafiken mellan
  EC2 och Fargate, som i flyttplanen (90/10 -> 50/50 -> 0/100). Byggs efter de
  andra stackarna och rivs forst. Grundlosningen andras inte.

Parameters:
  Prefix:
    Type: String
    Default: nordvik
  Image:
    Type: String
    Default: public.ecr.aws/docker/library/wordpress:php8.3-apache
    Description: Officiella WordPress-avbilden via ECR Public (ingen grans for anonyma nedladdningar som pa Docker Hub)
  TaskCpu:
    Type: String
    Default: "256"
    AllowedValues: ["256", "512"]
    Description: 256 = 0,25 vCPU, storleken som rekommendationen i Delmoment 8 bygger pa
  TaskMemory:
    Type: String
    Default: "512"
    AllowedValues: ["512", "1024"]
  DesiredCount:
    Type: Number
    Default: 2
    Description: En task per zon
  MaxCount:
    Type: Number
    Default: 6
  Ec2Weight:
    Type: Number
    Default: 50
    MinValue: 0
    MaxValue: 100
    Description: Andel trafik till EC2-servrarna
  FargateWeight:
    Type: Number
    Default: 50
    MinValue: 0
    MaxValue: 100
    Description: Andel trafik till Fargate. Flyttplanen - 10, 50, 100

Resources:
  # ================= Loggar: containern skriver direkt till CloudWatch, ingen agent =================
  LogGroup:
    Type: AWS::Logs::LogGroup
    Properties:
      LogGroupName: !Sub "/${Prefix}/fargate"
      RetentionInDays: 30

  # ================= Roller =================
  # Execution role: det ECS sjalv gor innan containern startar - hamta avbilden,
  # lasa databasens hemlighet och skriva loggar.
  ExecutionRole:
    Type: AWS::IAM::Role
    Properties:
      RoleName: !Sub "${Prefix}-fargate-execution-role"
      Description: ECS hamtar avbilden, laser databasens hemlighet och skriver loggar
      AssumeRolePolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Effect: Allow
            Principal: { Service: ecs-tasks.amazonaws.com }
            Action: sts:AssumeRole
            Condition:
              StringEquals: { "aws:SourceAccount": !Ref AWS::AccountId }
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy
      Policies:
        - PolicyName: LasDatabasensHemlighet
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Allow
                Action: secretsmanager:GetSecretValue
                Resource: !ImportValue { "Fn::Sub": "${Prefix}-DbSecretArn" }

  # Task role: det appen i containern far gora. WordPress anropar inga AWS-tjanster,
  # sa rollen ger bara ECS Exec, som ersatter bastion och SSH.
  TaskRole:
    Type: AWS::IAM::Role
    Properties:
      RoleName: !Sub "${Prefix}-fargate-task-role"
      Description: Bara ECS Exec - inloggning i containern via IAM i stallet for SSH
      AssumeRolePolicyDocument:
        Version: "2012-10-17"
        Statement:
          - Effect: Allow
            Principal: { Service: ecs-tasks.amazonaws.com }
            Action: sts:AssumeRole
            Condition:
              StringEquals: { "aws:SourceAccount": !Ref AWS::AccountId }
      Policies:
        - PolicyName: EcsExec
          PolicyDocument:
            Version: "2012-10-17"
            Statement:
              - Effect: Allow
                Action:
                  - ssmmessages:CreateControlChannel
                  - ssmmessages:CreateDataChannel
                  - ssmmessages:OpenControlChannel
                  - ssmmessages:OpenDataChannel
                Resource: "*"

  # ================= Klustret och containern =================
  Cluster:
    Type: AWS::ECS::Cluster
    Properties:
      ClusterName: !Sub "${Prefix}-fargate"
      ClusterSettings:
        - { Name: containerInsights, Value: disabled }   # kostar extra, matvardena for tjansten racker

  TaskDefinition:
    Type: AWS::ECS::TaskDefinition
    Properties:
      Family: !Sub "${Prefix}-wordpress"
      RequiresCompatibilities: [FARGATE]
      NetworkMode: awsvpc
      Cpu: !Ref TaskCpu
      Memory: !Ref TaskMemory
      RuntimePlatform: { OperatingSystemFamily: LINUX, CpuArchitecture: X86_64 }
      ExecutionRoleArn: !GetAtt ExecutionRole.Arn
      TaskRoleArn: !GetAtt TaskRole.Arn
      Volumes:
        - Name: wp-content                      # samma EFS som EC2-servrarna, med TLS
          EFSVolumeConfiguration:
            FilesystemId: !ImportValue { "Fn::Sub": "${Prefix}-EfsId" }
            TransitEncryption: ENABLED
            RootDirectory: /
      ContainerDefinitions:
        - Name: wordpress
          Image: !Ref Image
          Essential: true
          PortMappings: [{ ContainerPort: 80, Protocol: tcp }]
          MountPoints:
            - { SourceVolume: wp-content, ContainerPath: /var/www/html/wp-content }
          Environment:
            - Name: WORDPRESS_DB_HOST
              Value: !ImportValue { "Fn::Sub": "${Prefix}-DbEndpoint" }
            - Name: WORDPRESS_DB_NAME
              Value: wordpress
            - Name: WORDPRESS_CONFIG_EXTRA      # samma installningar som pa EC2, och en header som visar kallan
              Value: !Sub
                - |
                  define( 'MYSQL_CLIENT_FLAGS', MYSQLI_CLIENT_SSL );
                  define( 'WP_HOME', '${Site}' );
                  define( 'WP_SITEURL', '${Site}' );
                  define( 'DISALLOW_FILE_EDIT', true );
                  if ( ! headers_sent() ) { header( 'X-Nordvik-Kalla: fargate ' . gethostname() ); }
                - Site: !ImportValue { "Fn::Sub": "${Prefix}-SiteUrl" }
          Secrets:                              # hamtas av ECS vid start, syns inte i task-definitionen
            - Name: WORDPRESS_DB_USER
              ValueFrom: !Sub
                - "${S}:username::"
                - S: !ImportValue { "Fn::Sub": "${Prefix}-DbSecretArn" }
            - Name: WORDPRESS_DB_PASSWORD
              ValueFrom: !Sub
                - "${S}:password::"
                - S: !ImportValue { "Fn::Sub": "${Prefix}-DbSecretArn" }
          LogConfiguration:
            LogDriver: awslogs
            Options:
              awslogs-group: !Ref LogGroup
              awslogs-region: !Ref AWS::Region
              awslogs-stream-prefix: wordpress

  # ================= Lastbalanseraren: ny target group och viktad regel =================
  FargateTargetGroup:
    Type: AWS::ElasticLoadBalancingV2::TargetGroup
    Properties:
      Name: !Sub "${Prefix}-fargate-tg"
      VpcId: !ImportValue { "Fn::Sub": "${Prefix}-VpcId" }
      Protocol: HTTP
      Port: 80
      TargetType: ip                            # Fargate-tasks registreras med sin IP, inte som instanser
      HealthCheckPath: /wp-login.php
      Matcher: { HttpCode: "200" }
      HealthCheckIntervalSeconds: 15
      HealthyThresholdCount: 2
      UnhealthyThresholdCount: 3
      TargetGroupAttributes:
        - { Key: deregistration_delay.timeout_seconds, Value: "30" }

  WeightedRule:
    Type: AWS::ElasticLoadBalancingV2::ListenerRule
    Properties:
      ListenerArn: !ImportValue { "Fn::Sub": "${Prefix}-ListenerArn" }
      Priority: 10
      Conditions:
        - Field: path-pattern
          PathPatternConfig: { Values: ["/*"] }
      Actions:
        - Type: forward
          ForwardConfig:
            TargetGroups:
              - TargetGroupArn: !ImportValue { "Fn::Sub": "${Prefix}-TargetGroupArn" }
                Weight: !Ref Ec2Weight
              - TargetGroupArn: !Ref FargateTargetGroup
                Weight: !Ref FargateWeight

  # ================= Tjansten =================
  Service:
    Type: AWS::ECS::Service
    DependsOn: WeightedRule                     # target groupen maste hora till lyssnaren forst
    Properties:
      ServiceName: !Sub "${Prefix}-wordpress"
      Cluster: !Ref Cluster
      LaunchType: FARGATE
      TaskDefinition: !Ref TaskDefinition
      DesiredCount: !Ref DesiredCount
      EnableExecuteCommand: true
      HealthCheckGracePeriodSeconds: 180
      DeploymentConfiguration:
        MinimumHealthyPercent: 100
        MaximumPercent: 200
        DeploymentCircuitBreaker: { Enable: true, Rollback: true }
      NetworkConfiguration:
        AwsvpcConfiguration:
          AssignPublicIp: ENABLED               # ingen NAT gateway, samma avvagning som for EC2
          Subnets:
            - !ImportValue { "Fn::Sub": "${Prefix}-PublicSubnetAId" }
            - !ImportValue { "Fn::Sub": "${Prefix}-PublicSubnetBId" }
          SecurityGroups:
            - !ImportValue { "Fn::Sub": "${Prefix}-WebSgId" }   # samma regler: in fran ALB, ut till databas och EFS
      LoadBalancers:
        - ContainerName: wordpress
          ContainerPort: 80
          TargetGroupArn: !Ref FargateTargetGroup

  # ================= Skalning: samma princip som for EC2 =================
  ScalableTarget:
    Type: AWS::ApplicationAutoScaling::ScalableTarget
    Properties:
      ServiceNamespace: ecs
      ScalableDimension: ecs:service:DesiredCount
      ResourceId: !Sub "service/${Cluster}/${Service.Name}"
      MinCapacity: !Ref DesiredCount
      MaxCapacity: !Ref MaxCount
      ScheduledActions:                         # manadsskiftet, som Auto Scaling-gruppen
        - ScheduledActionName: manadsskifte-start
          Schedule: "cron(0 6 25 * ? *)"
          Timezone: Europe/Stockholm
          ScalableTargetAction: { MinCapacity: 4 }
        - ScheduledActionName: manadsskifte-slut
          Schedule: "cron(0 1 3 * ? *)"
          Timezone: Europe/Stockholm
          ScalableTargetAction: { MinCapacity: !Ref DesiredCount }

  CpuScaling:
    Type: AWS::ApplicationAutoScaling::ScalingPolicy
    Properties:
      PolicyName: !Sub "${Prefix}-fargate-cpu50"
      PolicyType: TargetTrackingScaling
      ScalingTargetId: !Ref ScalableTarget
      TargetTrackingScalingPolicyConfiguration:
        PredefinedMetricSpecification:
          PredefinedMetricType: ECSServiceAverageCPUUtilization
        TargetValue: 50
        ScaleOutCooldown: 60
        ScaleInCooldown: 300

Outputs:
  ClusterName:
    Value: !Ref Cluster
  ServiceName:
    Value: !GetAtt Service.Name
  FargateTargetGroupArn:
    Value: !Ref FargateTargetGroup
  LogGroupName:
    Value: !Ref LogGroup

```

*testa-fargate.sh*
```bash
#!/bin/bash
# testa-fargate.sh - Bevis for proof of concept: WordPress pa Fargate bakom samma ALB som EC2.
# Kor i Git Bash efter att nordvik-fargate ar byggd:
#   bash V49/fargate-poc/testa-fargate.sh          (status och 20 anrop)
#   bash V49/fargate-poc/testa-fargate.sh 40       (40 anrop)
# Fargate-svaren har headern X-Nordvik-Kalla. Svar utan headern kommer fran EC2-servrarna.

export MSYS_NO_PATHCONV=1
export AWS_PAGER=""
REGION="eu-north-1"
PREFIX="nordvik"
N="${1:-20}"
CLUSTER="$PREFIX-fargate"
SERVICE="$PREFIX-wordpress"
URL=$(aws cloudformation describe-stacks --stack-name "$PREFIX-skala" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='SiteUrl'].OutputValue" --output text | tr -d '\r')

echo "=== Tjansten ==="
aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICE" --region "$REGION" \
  --query "services[0].{Status:status,Startlage:launchType,Onskat:desiredCount,Kor:runningCount,TaskDef:taskDefinition}" --output table

echo "=== Tasks, en per zon ==="
TASKS=$(aws ecs list-tasks --cluster "$CLUSTER" --service-name "$SERVICE" --region "$REGION" --query "taskArns" --output text | tr -d '\r')
[ -n "$TASKS" ] && aws ecs describe-tasks --cluster "$CLUSTER" --tasks $TASKS --region "$REGION" \
  --query "tasks[].[taskArn,availabilityZone,lastStatus,healthStatus,cpu,memory]" --output table | sed 's#arn:aws:ecs:[^/]*/[^/]*/##'

echo "=== Storlek och roller i task-definitionen ==="
aws ecs describe-task-definition --task-definition "$PREFIX-wordpress" --region "$REGION" \
  --query "taskDefinition.{CPU:cpu,Minne:memory,Avbild:containerDefinitions[0].image,ExecutionRole:executionRoleArn,TaskRole:taskRoleArn,Hemligheter:join(', ',containerDefinitions[0].secrets[].name)}" --output table

echo "=== Mal i Fargates target group ==="
TG=$(aws elbv2 describe-target-groups --names "$PREFIX-fargate-tg" --region "$REGION" --query "TargetGroups[0].TargetGroupArn" --output text | tr -d '\r')
aws elbv2 describe-target-health --target-group-arn "$TG" --region "$REGION" \
  --query "TargetHealthDescriptions[].[Target.Id,Target.AvailabilityZone,TargetHealth.State]" --output table

echo "=== Viktad regel i lyssnaren ==="
LISTENER=$(aws cloudformation list-exports --region "$REGION" --query "Exports[?Name=='$PREFIX-ListenerArn'].Value" --output text | tr -d '\r')
aws elbv2 describe-rules --listener-arn "$LISTENER" --region "$REGION" \
  --query "Rules[?Priority=='10'].Actions[0].ForwardConfig.TargetGroups[].[TargetGroupArn,Weight]" --output table | sed 's#arn:aws:elasticloadbalancing:[^/]*/##'

echo "=== $N anrop till $URL/wp-login.php ==="
F=0; E=0
for i in $(seq 1 "$N"); do
  SVAR=$(curl -s -m 10 -o /dev/null -D - "$URL/wp-login.php")
  KOD=$(echo "$SVAR" | head -1 | awk '{print $2}')
  KALLA=$(echo "$SVAR" | grep -i '^X-Nordvik-Kalla:' | cut -d' ' -f2- | tr -d '\r')
  if [ -n "$KALLA" ]; then F=$((F+1)); echo "  $KOD  $KALLA"; else E=$((E+1)); echo "  $KOD  ec2"; fi
done
echo "Fargate: $F   EC2: $E   av $N"

echo "=== Containerns senaste loggrader ==="
aws logs tail "/$PREFIX/fargate" --region "$REGION" --since 30m --format short 2>/dev/null | grep -v "ELB-HealthChecker" | tail -8
```

*lasttest-fargate.sh*
```bash
#!/bin/bash
# lasttest-fargate.sh - Hur mycket klarar en Fargate-task pa 0,25 vCPU?
# Skickar HTTP-anrop i tre steg (5, 15 och 30 samtidiga) fran en EC2-server mot ALB:n.
# Kor med vikten 0/100, sa att all trafik gar till Fargate:
#   bash V49/fargate-poc/lasttest-fargate.sh          (60 s per steg)
#   bash V49/fargate-poc/lasttest-fargate.sh 120      (120 s per steg)
# Resultat: anrop per sekund och svarstid per steg, Fargates CPU och om tjansten skalade ut.

DIR="$(cd "$(dirname "$0")" && pwd)"
export AWS_PAGER=""
REGION="eu-north-1"
PREFIX="nordvik"
SEK="${1:-60}"
URL=$(aws cloudformation describe-stacks --stack-name "$PREFIX-skala" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='SiteUrl'].OutputValue" --output text | tr -d '\r')
FORST=$(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=tag:Name,Values=$PREFIX-web" "Name=instance-state-name,Values=running" \
  --query "sort_by(Reservations[].Instances[],&InstanceId)[0].PrivateIpAddress" --output text | tr -d '\r')
START=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "Start $(date +%H:%M:%S). Last fran $FORST mot $URL/ i 3 steg a $SEK s"

bash "$DIR/../anslut.sh" alla "[ \"\$(hostname -I | awk '{print \$1}')\" = \"$FORST\" ] || exit 0
  sudo dnf install -y -q httpd-tools >/dev/null 2>&1
  for C in 5 15 30; do
    echo \"--- \$C samtidiga, \$(date +%H:%M:%S)\"
    ab -q -c \$C -t $SEK -s 30 \"$URL/\" 2>&1 | grep -E 'Complete requests|Failed requests|Non-2xx|Requests per second|Time per request:.*\\(mean\\)|  95%'
  done"

echo ""
echo "=== Fargates CPU per minut under testet (procent av 0,25 vCPU) ==="
aws cloudwatch get-metric-statistics --region "$REGION" --namespace AWS/ECS --metric-name CPUUtilization \
  --dimensions Name=ClusterName,Value="$PREFIX-fargate" Name=ServiceName,Value="$PREFIX-wordpress" \
  --start-time "$START" --end-time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --period 60 --statistics Average Maximum \
  --query "sort_by(Datapoints,&Timestamp)[].[Timestamp,Average,Maximum]" --output table

echo "=== Skalningsaktiviteter for Fargate-tjansten ==="
aws application-autoscaling describe-scaling-activities --service-namespace ecs --region "$REGION" \
  --resource-id "service/$PREFIX-fargate/$PREFIX-wordpress" --max-items 6 \
  --query "ScalingActivities[].[StartTime,StatusCode,Description]" --output table

echo "=== Tasks nu ==="
aws ecs describe-services --cluster "$PREFIX-fargate" --services "$PREFIX-wordpress" --region "$REGION" \
  --query "services[0].{Onskat:desiredCount,Kor:runningCount}" --output table
```


*verifiera.sh*
```bash
#!/bin/bash
# verifiera.sh - Samlar bevis som text for varje delmoment, for dokumentationen.
# Kor i Git Bash eller CloudShell:
#   bash V49/verifiera.sh          (alla delmoment)
#   bash V49/verifiera.sh 2        (bara delmoment 2, IAM)
# Utdatan sparas aven i V49/bevis/verifiera-<datum>.txt.
# Konto-ID och e-postadresser maskeras automatiskt.

export MSYS_NO_PATHCONV=1                     # Git Bash ska inte gora om /nordvik/... till Windows-sokvagar
export AWS_PAGER=""
REGION="eu-north-1"
PREFIX="nordvik"
VAL="${1:-alla}"
DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$DIR/bevis"
FIL="$DIR/bevis/verifiera-$(date +%Y%m%d-%H%M).txt"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text | tr -d '\r')

out () { aws cloudformation describe-stacks --stack-name "$PREFIX-$1" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='$2'].OutputValue" --output text 2>/dev/null | tr -d '\r'; }
rubrik () { echo ""; echo "=================================================================="; echo "$*"; echo "=================================================================="; }
del () { echo ""; echo "--- $*"; }

# Simulerar en IAM-princip med MFA och Stockholm som region, som en riktig inloggning
sim () {   # sim <arn> <action> <resurs> [mfa=true] [region=eu-north-1]
  local R
  R=$(aws iam simulate-principal-policy --policy-source-arn "$1" --action-names "$2" --resource-arns "$3" \
    --context-entries "ContextKeyName=aws:MultiFactorAuthPresent,ContextKeyValues=${4:-true},ContextKeyType=boolean" \
                      "ContextKeyName=aws:RequestedRegion,ContextKeyValues=${5:-$REGION},ContextKeyType=string" \
    --query "EvaluationResults[0].EvalDecision" --output text 2>&1 | tr -d '\r')
  printf "  %-34s %-46s MFA=%-5s %-12s -> %s\n" "$2" "$(basename "$3")" "${4:-true}" "${5:-$REGION}" "$R"
}

dm1 () {
  rubrik "DELMOMENT 1 - COMPUTE: identiska servrar fran en launch template"
  del "Launch template, senaste version"
  aws ec2 describe-launch-template-versions --launch-template-name "$PREFIX-web-lt" --versions '$Latest' --region "$REGION" \
    --query "LaunchTemplateVersions[].{Version:VersionNumber,AMI:LaunchTemplateData.ImageId,Typ:LaunchTemplateData.InstanceType,IMDSv2:LaunchTemplateData.MetadataOptions.HttpTokens,Roll:LaunchTemplateData.IamInstanceProfile.Arn}" --output table
  del "Servrarna i gruppen, alla fran samma template"
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$PREFIX-web-asg" --region "$REGION" \
    --query "AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus,LaunchTemplate.Version]" --output table
  del "Portalen via lastbalanseraren (version, server och zon)"
  URL=$(out skala SiteUrl)
  echo "URL: $URL"
  for i in 1 2 3 4 5 6; do
    echo "  $(curl -s -m 5 -o /dev/null -w '%{http_code}' "$URL/wp-login.php")  $(curl -s -m 5 "$URL/version.html")"
  done
}

dm2 () {
  rubrik "DELMOMENT 2 - IAM: least privilege for manniskor och tjanster"
  for G in "$PREFIX-it-drift" "$PREFIX-konsult-las"; do
    del "Grupp $G: policyer och anvandare"
    aws iam list-attached-group-policies --group-name "$G" --query "AttachedPolicies[].PolicyName" --output table
    aws iam list-group-policies --group-name "$G" --query "PolicyNames" --output table
    aws iam get-group --group-name "$G" --query "Users[].UserName" --output table
  done
  del "Inga atkomstnycklar pa anvandarna"
  for U in $PREFIX-drift-1 $PREFIX-drift-2 $PREFIX-drift-3 $PREFIX-konsult; do
    echo "  $U: $(aws iam list-access-keys --user-name "$U" --query 'length(AccessKeyMetadata)' --output text | tr -d '\r') nycklar"
  done
  del "Roller for tjansterna"
  aws iam list-roles --query "Roles[?starts_with(RoleName,'$PREFIX')].[RoleName,Description]" --output table
  aws iam list-attached-role-policies --role-name "$PREFIX-web-role" --query "AttachedPolicies[].PolicyName" --output table
  aws iam list-role-policies --role-name "$PREFIX-web-role" --query "PolicyNames" --output table
  del "Webbservrarna har rollen via instance profile, inga nycklar lagrade pa servrarna"
  aws ec2 describe-instances --region "$REGION" --filters "Name=tag:Name,Values=$PREFIX-web" "Name=instance-state-name,Values=running" \
    --query "Reservations[].Instances[].[InstanceId,IamInstanceProfile.Arn]" --output table

  BUCKET=$(out backup BackupBucketName)
  B="arn:aws:s3:::$BUCKET"
  WEBROLE="arn:aws:iam::$ACCOUNT:role/$PREFIX-web-role"
  KONSULT="arn:aws:iam::$ACCOUNT:user/$PREFIX-konsult"
  DRIFT="arn:aws:iam::$ACCOUNT:user/$PREFIX-drift-1"
  DBSECRET=$(out data DbSecretArn)
  del "Simulering: webbserverns roll (backup utan att radera)"
  sim "$WEBROLE" s3:PutObject "$B/db/test.sql.gz"
  sim "$WEBROLE" s3:GetObject "$B/files/uploads/test.pdf"
  sim "$WEBROLE" s3:DeleteObject "$B/db/test.sql.gz"
  sim "$WEBROLE" s3:PutLifecycleConfiguration "$B"
  sim "$WEBROLE" secretsmanager:GetSecretValue "$DBSECRET"
  sim "$WEBROLE" ec2:TerminateInstances "*"
  del "Simulering: extern konsult (bara lasa, inte data eller hemligheter)"
  sim "$KONSULT" ec2:DescribeInstances "*"
  sim "$KONSULT" cloudwatch:DescribeAlarms "*"
  sim "$KONSULT" logs:FilterLogEvents "arn:aws:logs:$REGION:$ACCOUNT:log-group:/$PREFIX/httpd/access"
  sim "$KONSULT" ec2:TerminateInstances "*"
  sim "$KONSULT" s3:GetObject "$B/db/test.sql.gz"
  sim "$KONSULT" secretsmanager:GetSecretValue "$DBSECRET"
  sim "$KONSULT" ec2:DescribeInstances "*" false
  del "Simulering: IT-drift (allt i Stockholm med MFA, inget utanfor Sverige)"
  sim "$DRIFT" ec2:RunInstances "*"
  sim "$DRIFT" ec2:RunInstances "*" true eu-west-1
  sim "$DRIFT" s3:CreateBucket "*" true us-east-1
  sim "$DRIFT" ec2:RunInstances "*" false
}

dm3 () {
  rubrik "DELMOMENT 3 - NATVERK OCH SAKERHET: defense in depth"
  VPC=$(aws ec2 describe-vpcs --region "$REGION" --filters "Name=tag:Name,Values=$PREFIX-vpc" --query "Vpcs[0].VpcId" --output text | tr -d '\r')
  del "Subnat per zon"
  aws ec2 describe-subnets --region "$REGION" --filters "Name=vpc-id,Values=$VPC" \
    --query "sort_by(Subnets,&CidrBlock)[].[Tags[?Key=='Name']|[0].Value,CidrBlock,AvailabilityZone,MapPublicIpOnLaunch]" --output table
  del "Routing: de privata subnaten har ingen vag till internet"
  aws ec2 describe-route-tables --region "$REGION" --filters "Name=vpc-id,Values=$VPC" "Name=tag-key,Values=Name" \
    --query "RouteTables[].{Tabell:Tags[?Key=='Name']|[0].Value,Rutter:join(' | ',Routes[].join(' -> ',[DestinationCidrBlock||DestinationPrefixListId,GatewayId]))}" --output table
  del "Security groups: regler med grupp som kalla (sg-id ersatt med namn)"
  MAP=$(aws ec2 describe-security-groups --region "$REGION" --filters "Name=vpc-id,Values=$VPC" \
    --query "SecurityGroups[].[GroupId,Tags[?Key=='Name']|[0].Value]" --output text | tr -d '\r' | awk '$2!="None"{printf "s/%s/%s/g;", $1, $2}')
  aws ec2 describe-security-group-rules --region "$REGION" --filters "Name=group-id,Values=$(aws ec2 describe-security-groups --region "$REGION" \
      --filters "Name=vpc-id,Values=$VPC" "Name=tag:Name,Values=$PREFIX-*" --query "SecurityGroups[].GroupId" --output text | tr -d '\r' | tr '\t' ',')" \
    --query "sort_by(SecurityGroupRules,&GroupId)[].[GroupId,IsEgress,IpProtocol,FromPort,ToPort,CidrIpv4||ReferencedGroupInfo.GroupId,Description]" --output table | sed "$MAP"
  del "NACL: tillatna regler per subnattyp"
  for N in public private; do
    echo "  $PREFIX-$N-nacl"
    aws ec2 describe-network-acls --region "$REGION" --filters "Name=tag:Name,Values=$PREFIX-$N-nacl" \
      --query "NetworkAcls[0].Entries[?RuleNumber<\`32767\`]|sort_by(@,&RuleNumber)[].[Egress,RuleNumber,RuleAction,Protocol,CidrBlock,PortRange.From,PortRange.To]" --output table
  done
  del "Databasen: ingen publik adress"
  aws rds describe-db-instances --db-instance-identifier "$PREFIX-db" --region "$REGION" \
    --query "DBInstances[0].{Publik:PubliclyAccessible,Endpoint:Endpoint.Address,Subnatgrupp:DBSubnetGroup.DBSubnetGroupName}" --output table
  DBHOST=$(aws rds describe-db-instances --db-instance-identifier "$PREFIX-db" --region "$REGION" --query "DBInstances[0].Endpoint.Address" --output text | tr -d '\r')
  echo "Forsok att na databasen fran internet (ska misslyckas):"
  curl -sv -m 5 "telnet://$DBHOST:3306" 2>&1 </dev/null | grep -E "Trying|timed out|Failed|refused" | head -3
  del "Flow logs for nekad trafik och S3-endpoint"
  aws ec2 describe-flow-logs --region "$REGION" --filter "Name=resource-id,Values=$VPC" \
    --query "FlowLogs[].[FlowLogStatus,TrafficType,LogGroupName]" --output table
  aws ec2 describe-vpc-endpoints --region "$REGION" --filters "Name=vpc-id,Values=$VPC" \
    --query "VpcEndpoints[].[ServiceName,VpcEndpointType,State]" --output table
}

dm4 () {
  rubrik "DELMOMENT 4 - STORAGE OCH DATABAS: data utanfor servrarna, backup i S3"
  del "RDS"
  aws rds describe-db-instances --db-instance-identifier "$PREFIX-db" --region "$REGION" \
    --query "DBInstances[0].{Motor:join(' ',[Engine,EngineVersion]),Klass:DBInstanceClass,MultiAZ:MultiAZ,Zon:AvailabilityZone,Standby:SecondaryAvailabilityZone,Krypterad:StorageEncrypted,GB:AllocatedStorage,MaxGB:MaxAllocatedStorage,BackupDagar:BackupRetentionPeriod}" --output table
  del "EFS"
  aws efs describe-file-systems --region "$REGION" --query "FileSystems[?Name=='$PREFIX-efs'].{Id:FileSystemId,Krypterad:Encrypted,Lage:ThroughputMode,Byte:SizeInBytes.Value}" --output table
  EFS=$(out data EfsId)
  aws efs describe-mount-targets --file-system-id "$EFS" --region "$REGION" --query "MountTargets[].[AvailabilityZoneName,SubnetId,LifeCycleState]" --output table
  aws efs describe-lifecycle-configuration --file-system-id "$EFS" --region "$REGION" --output table
  BUCKET=$(out backup BackupBucketName)
  del "Backup-bucketen s3://$BUCKET"
  aws s3api get-bucket-versioning --bucket "$BUCKET" --output table
  aws s3api get-public-access-block --bucket "$BUCKET" --output table
  aws s3api get-bucket-lifecycle-configuration --bucket "$BUCKET" \
    --query "Rules[].[ID,Filter.Prefix||Prefix,Expiration.Days,NoncurrentVersionExpiration.NoncurrentDays]" --output table
  del "Senaste databasdumparna"
  aws s3api list-objects-v2 --bucket "$BUCKET" --prefix db/ --query "reverse(sort_by(Contents,&LastModified))[:5].[Key,Size,LastModified]" --output table
  del "Filspegeln"
  aws s3 ls "s3://$BUCKET/files/" --recursive --summarize | tail -2
}

dm5 () {
  rubrik "DELMOMENT 5 - IAC: hela miljon som CloudFormation-stackar"
  aws cloudformation describe-stacks --region "$REGION" \
    --query "Stacks[?starts_with(StackName,'$PREFIX-')].[StackName,StackStatus,LastUpdatedTime||CreationTime]" --output table
  aws cloudformation describe-stacks --stack-name "$PREFIX-konto" --region us-east-1 \
    --query "Stacks[0].[StackName,StackStatus,'us-east-1 (IAM och budget, globala)']" --output table
  echo "Exports mellan stackarna: $(aws cloudformation list-exports --region "$REGION" --query "length(Exports[?starts_with(Name,'$PREFIX-')])" --output text | tr -d '\r')"
  del "Parametrar i natverksstacken (AdminCidr styr administrativ atkomst)"
  aws cloudformation describe-stacks --stack-name "$PREFIX-natverk" --region "$REGION" \
    --query "Stacks[0].Parameters[].[ParameterKey,ParameterValue]" --output table
  if git -C "$DIR" rev-parse >/dev/null 2>&1; then
    del "Senaste commits"
    git -C "$DIR" log --oneline -5
  fi
}

dm6 () {
  rubrik "DELMOMENT 6 - SKALBARHET OCH TILLGANGLIGHET"
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$PREFIX-web-asg" --region "$REGION" \
    --query "AutoScalingGroups[0].{Min:MinSize,Max:MaxSize,Desired:DesiredCapacity,Zoner:join(', ',AvailabilityZones),Halsokontroll:HealthCheckType,Grace:HealthCheckGracePeriod}" --output table
  del "Target tracking"
  aws autoscaling describe-policies --auto-scaling-group-name "$PREFIX-web-asg" --region "$REGION" \
    --query "ScalingPolicies[].[PolicyName,PolicyType,TargetTrackingConfiguration.PredefinedMetricSpecification.PredefinedMetricType,TargetTrackingConfiguration.TargetValue]" --output table
  del "Schemalagd skalning infor manadsskiftet"
  aws autoscaling describe-scheduled-actions --auto-scaling-group-name "$PREFIX-web-asg" --region "$REGION" \
    --query "ScheduledUpdateGroupActions[].[ScheduledActionName,Recurrence,TimeZone,MinSize,StartTime]" --output table
  del "Mal i target groupen"
  TG=$(aws elbv2 describe-target-groups --names "$PREFIX-web-tg" --region "$REGION" --query "TargetGroups[0].TargetGroupArn" --output text | tr -d '\r')
  aws elbv2 describe-target-health --target-group-arn "$TG" --region "$REGION" \
    --query "TargetHealthDescriptions[].[Target.Id,Target.AvailabilityZone,TargetHealth.State]" --output table
  del "Lastbalanserarens zoner"
  aws elbv2 describe-load-balancers --names "$PREFIX-alb" --region "$REGION" \
    --query "LoadBalancers[0].AvailabilityZones[].[ZoneName,SubnetId]" --output table
}

dm7 () {
  rubrik "DELMOMENT 7 - CENTRAL MONITORERING"
  del "Larm"
  aws cloudwatch describe-alarms --alarm-name-prefix "$PREFIX-" --region "$REGION" \
    --query "MetricAlarms[].[AlarmName,StateValue,MetricName,Statistic,ComparisonOperator,Threshold]" --output table
  del "Prenumeration pa driftlarmen (ska vara bekraftad)"
  TOPIC=$(aws sns list-topics --region "$REGION" --query "Topics[?ends_with(TopicArn,':$PREFIX-driftlarm')].TopicArn" --output text | tr -d '\r')
  aws sns list-subscriptions-by-topic --topic-arn "$TOPIC" --region "$REGION" --query "Subscriptions[].[Protocol,Endpoint,SubscriptionArn]" --output table
  del "Matvarden fran CloudWatch-agenten for hela gruppen"
  aws cloudwatch list-metrics --namespace CWAgent --region "$REGION" --recently-active PT3H \
    --dimensions Name=AutoScalingGroupName,Value="$PREFIX-web-asg" \
    --query "Metrics[?length(Dimensions)==\`1\`].[MetricName,Dimensions[0].Value]" --output table
  del "Log groups med lagringstid"
  aws logs describe-log-groups --region "$REGION" \
    --query "logGroups[?contains(logGroupName,'$PREFIX')].[logGroupName,retentionInDays,storedBytes]" --output table
  del "Log streams i access-loggen, en per server"
  aws logs describe-log-streams --log-group-name "/$PREFIX/httpd/access" --region "$REGION" \
    --order-by LastEventTime --descending --max-items 6 --query "logStreams[].[logStreamName]" --output table
  del "Sajtkollen (Lambda), kord nu"
  ( cd "$DIR/bevis" && aws lambda invoke --function-name "$PREFIX-sajtkoll" --region "$REGION" sajtkoll.json >/dev/null && cat sajtkoll.json ); echo ""
  del "Budget"
  aws budgets describe-budgets --account-id "$ACCOUNT" --region "$REGION" \
    --query "Budgets[?starts_with(BudgetName,'$PREFIX')].[BudgetName,BudgetLimit.Amount,BudgetLimit.Unit,TimeUnit,CalculatedSpend.ActualSpend.Amount]" --output table
  aws budgets describe-notifications-for-budget --account-id "$ACCOUNT" --budget-name "$PREFIX-manadsbudget" --region "$REGION" \
    --query "Notifications[].[NotificationType,ComparisonOperator,Threshold,ThresholdType]" --output table
}

main () {
  echo "Nordvik Fastigheter AB - verifiering $(date '+%Y-%m-%d %H:%M')  region $REGION"
  case "$VAL" in
    1) dm1;; 2) dm2;; 3) dm3;; 4) dm4;; 5) dm5;; 6) dm6;; 7) dm7;;
    *) dm1; dm2; dm3; dm4; dm5; dm6; dm7;;
  esac
}

main 2>&1 | sed -e "s/$ACCOUNT/xxxxxxxxxxxx/g" \
  -e 's/[A-Za-z0-9._%+-]\{1,\}@[A-Za-z0-9.-]\{1,\}\.[A-Za-z]\{2,\}/<e-post>/g' | tee "$FIL"
echo ""
echo "Sparat i $FIL"
```

*backup-nu.sh*
```bash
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
```

*anslut.sh*
```bash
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
```

*lasttest.sh*
```bash
#!/bin/bash
# lasttest.sh - Simulerar manadsskiftet: belastar CPU pa alla webbservrar sa att gruppen skalar ut.
# Kor i Git Bash pa din dator:
#   bash V49/lasttest.sh        (15 minuter)
#   bash V49/lasttest.sh 10     (10 minuter)
# Folj forloppet pa dashboarden nordvik-drift. Avbryt: bash V49/anslut.sh alla "pkill yes"

DIR="$(cd "$(dirname "$0")" && pwd)"
MIN="${1:-15}"
echo "Startar last i $MIN minuter pa alla webbservrar, $(date +%H:%M:%S)"
bash "$DIR/anslut.sh" alla "for i in \$(seq 1 \$(nproc)); do nohup timeout $((MIN * 60)) yes >/dev/null 2>&1 & done; echo \"last startad pa \$(hostname)\""
echo "Folj CPU, antal servrar och larmet nordvik-cpu-hog pa dashboarden nordvik-drift."
```

*testa-larm.sh*
```bash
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
```

*testa-robusthet.sh*
```bash
#!/bin/bash
# testa-robusthet.sh - Visar att portalen svarar nar en server, en zon eller databasens zon faller bort.
# Kor i Git Bash pa din dator:
#   bash V49/testa-robusthet.sh server     (avslutar en webbserver, gruppen ersatter den)
#   bash V49/testa-robusthet.sh zon        (tar bort zon a fran gruppen i 10 min, sedan tillbaka)
#   bash V49/testa-robusthet.sh databas    (RDS failover till standby i andra zonen, kraver Multi-AZ)
# Under testet fragas portalen var 10:e sekund. Utdatan ar beviset.

REGION="eu-north-1"
PREFIX="nordvik"
ASG="$PREFIX-web-asg"
URL=$(aws cloudformation describe-stacks --stack-name "$PREFIX-skala" --region "$REGION" \
  --query "Stacks[0].Outputs[?OutputKey=='SiteUrl'].OutputValue" --output text | tr -d '\r')
exp () { aws cloudformation list-exports --region "$REGION" --query "Exports[?Name=='$PREFIX-$1'].Value" --output text | tr -d '\r'; }

overvaka () {   # overvaka <minuter>
  for i in $(seq 1 $(( $1 * 6 ))); do
    KOD=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "$URL/wp-login.php")
    VER=$(curl -s -m 5 "$URL/version.html" | cut -c1-60)
    ANTAL=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --region "$REGION" \
      --query "length(AutoScalingGroups[0].Instances[?LifecycleState=='InService'])" --output text | tr -d '\r')
    printf "%s  wp-login %s  i drift %s  |  %s\n" "$(date +%H:%M:%S)" "$KOD" "$ANTAL" "${VER:-INGET SVAR}"
    sleep 10
  done
}

case "$1" in
  server)
    ID=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --region "$REGION" \
      --query "AutoScalingGroups[0].Instances[?LifecycleState=='InService']|[0].InstanceId" --output text | tr -d '\r')
    echo "$(date +%H:%M:%S)  Avslutar $ID"
    aws ec2 terminate-instances --instance-ids "$ID" --region "$REGION" --query "TerminatingInstances[0].CurrentState.Name" --output text
    overvaka 12
    aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" --region "$REGION" --max-items 3 \
      --query "Activities[].[StartTime,StatusCode,Description]" --output table ;;
  zon)
    A=$(exp PublicSubnetAId); B=$(exp PublicSubnetBId)
    echo "$(date +%H:%M:%S)  Zon a 'faller bort': gruppen far bara anvanda subnatet i zon b"
    aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --vpc-zone-identifier "$B" --region "$REGION"
    overvaka 10
    aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" --region "$REGION" \
      --query "AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState]" --output table
    echo "$(date +%H:%M:%S)  Zon a tillbaka"
    aws autoscaling update-auto-scaling-group --auto-scaling-group-name "$ASG" --vpc-zone-identifier "$A,$B" --region "$REGION"
    overvaka 3 ;;
  databas)
    aws rds describe-db-instances --db-instance-identifier "$PREFIX-db" --region "$REGION" \
      --query "DBInstances[0].[MultiAZ,AvailabilityZone,SecondaryAvailabilityZone]" --output table
    echo "$(date +%H:%M:%S)  Failover: standby i andra zonen tar over"
    aws rds reboot-db-instance --db-instance-identifier "$PREFIX-db" --force-failover --region "$REGION" \
      --query "DBInstance.DBInstanceStatus" --output text || exit 1
    overvaka 6
    aws rds describe-db-instances --db-instance-identifier "$PREFIX-db" --region "$REGION" \
      --query "DBInstances[0].[MultiAZ,AvailabilityZone,SecondaryAvailabilityZone]" --output table ;;
  *) echo "Anvandning: bash V49/testa-robusthet.sh <server|zon|databas>"; exit 1 ;;
esac
```

*aterstall.sh*
```bash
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
```

*testa-radera.sh*
```bash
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
```

*logs-insights.txt*
```text
# Fragor till CloudWatch Logs Insights for Nordviks portal.
# Alla finns aven som sparade fragor (Saved queries) under prefixet nordvik/.

# 1. Svar per statuskod, utan lastbalanserarens health checks   (log group /nordvik/httpd/access)
filter @message not like /ELB-HealthChecker/
| parse @message '* - - [*] "* * *" * * *' as ip, time, method, path, proto, status, bytes, rest
| stats count(*) as antal by status
| sort antal desc

# 2. Forfragningar per server, visar att ALB fordelar trafiken   (/nordvik/httpd/access)
filter @message not like /ELB-HealthChecker/
| stats count(*) as antal by @logStream
| sort antal desc

# 3. Fel den senaste timmen   (/nordvik/httpd/error)
fields @timestamp, @logStream, @message
| filter @message like /error|fatal|warn/
| sort @timestamp desc
| limit 50

# 4. Senaste backuperna   (/nordvik/backup)
fields @timestamp, @logStream, @message
| filter @message not like /Hoppar over/
| sort @timestamp desc
| limit 20

# 5. SSH-inloggningar och misslyckade forsok   (/nordvik/secure)
fields @timestamp, @logStream, @message
| filter @message like /Accepted|Failed|Invalid user/
| sort @timestamp desc
| limit 50

# 6. Nekad trafik i VPC:t, vem forsoker och mot vilken port   (/nordvik/vpc-flowlogs)
stats count(*) as forsok by srcAddr, dstPort
| sort forsok desc
| limit 20
```