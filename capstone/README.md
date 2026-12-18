# Week 12 capstone: PropertyLite in production

PropertyLite is the small Flask listings API from Week 0. In this capstone I consolidated everything from Weeks 1 to 11 into one Terraform-defined production environment on AWS, then went one level deeper on operations: **all four depth items** (blue/green, secrets, backup/restore, DR), each done for real and measured.

**Video walkthrough:** _link goes here after recording_ (script: [docs/video-script.md](docs/video-script.md))

![architecture](docs/architecture.png)

| | |
|---|---|
| Architecture, kept vs replaced, decisions | [docs/architecture.md](docs/architecture.md) |
| Depth 1: blue/green (3 releases, a blocked bad deploy, rollback) | [docs/blue-green.md](docs/blue-green.md) |
| Depth 2: secrets (RDS-managed secret, rotation outage found and fixed) | [docs/secrets.md](docs/secrets.md) |
| Depth 3: backup and restore drill (snapshot and PITR, timed) | [docs/backup-restore.md](docs/backup-restore.md) |
| Depth 4: DR runbook (AZ failure, measured RTO/RPO) | [docs/dr-runbook.md](docs/dr-runbook.md) |
| Observability (dashboard, alarms, evidence) | [docs/observability.md](docs/observability.md) |
| Cost check | [docs/cost.md](docs/cost.md) |
| Raw evidence (logs, probe summaries, metric graphs) | [docs/evidence/](docs/evidence/) |
| Well-Architected review (Week 11) | [../week-11/well-architected-review.md](../week-11/well-architected-review.md) |

## Results at a glance

| What | Measured (2026-12-15) | Write-up |
|---|---|---|
| Real blue/green deploy (2.0 → 2.1) | push to done **4m44s**; **0 of 3,206** prod requests failed; ALB listener change live in ~9s | [blue-green](docs/blue-green.md) |
| Broken release (2.2: wrong table name, tests and health checks green) | caught by the :8080 smoke test; **prod never moved, 0 of 3,945 failed** | [blue-green](docs/blue-green.md) |
| Manual rollback / roll forward | ~1s API call, live in 6 to 10s, **0 of 900 failed** | [blue-green](docs/blue-green.md) |
| Password in plaintext anywhere (task def, image, tfvars, state, git) | **none** | [secrets](docs/secrets.md) |
| Secret rotation without restarting tasks | 2.3: **2m48s of 503s**, then 2.4: ~32s, then 2.5: **0 errors** | [secrets](docs/secrets.md) |
| Row deleted → back via snapshot restore | restore **5m07s**, incident → API 200 **5m47s** | [backup-restore](docs/backup-restore.md) |
| Row deleted → back via point-in-time restore | restore **9m36s**, incident → API 200 **13m12s** | [backup-restore](docs/backup-restore.md) |
| All live tasks in AZ a killed | back to full capacity **77s**, 1 failed request | [dr-runbook](docs/dr-runbook.md) |
| AZ a network cut (deny-all NACL) | ALB detection **23s** (57 timeouts), 0 errors after; full capacity **261s** | [dr-runbook](docs/dr-runbook.md) |
| CPU alarm under load | ALARM 05:10:37, auto scaling 2 → 4 tasks, OK 05:13:37 | [observability](docs/observability.md) |
| `terraform destroy` | **6m58s** (75 resources) | below |
| `terraform apply` from scratch (data from seed snapshot) | **11m06s** (70 resources), prod smoke PASS at **11m50s**; `terraform plan` afterwards: no changes | below |

## Screenshots

Real data from the stack, rendered with `cloudwatch get-metric-widget-image` and the Cost Explorer API so no account details show.

**CloudWatch dashboard** during the restore drill and a 7-minute load test (2026-12-17). You can see the CPU spike on blue, auto scaling take blue from 2 to 4 tasks, and green sitting at 1 task as the warm standby:

![dashboard](docs/dashboard.png)

**The `high-cpu-property-api` alarm** firing and clearing. ALARM at 04:18:53 UTC, OK at 04:22:53 UTC, with an email to me for each:

![alarm](docs/alarm.png)

**Cost by service, last 7 days** (gross, before free-plan credits; details in [docs/cost.md](docs/cost.md)):

![cost](docs/cost.png)

## What's in here

```
capstone/
  bootstrap/   applied once, survives teardown: state bucket, ECR (+lifecycle, scan on push),
               imported GitHub OIDC provider + deploy role (scoped inline policy), $5 budget
  infra/       everything with an hourly cost, destroyed after every session
    network.tf        VPC module 5.8.1: 2 public, 2 private app, 2 isolated DB subnets, 1 NAT
    security.tf       alb-sg -> task-sg -> db-sg <- bastion-sg (no inbound)
    alb.tf            ALB, target groups pl-blue / pl-green, listeners :80 (prod) and :8080 (test)
    ecs.tf            cluster (Container Insights), task def, 2 services, exec + task roles, autoscaling
    rds.tf            MySQL 8.4, db.t4g.micro, RDS-managed secret, backups/PITR, optional snapshot restore
    bastion.tf        optional SSM-only EC2 for data load and DB drills
    observability.tf  dashboard, 6 alarms, SNS email
  scripts/     audit, smoke-test, rollback, probe, load, db (SSM Run Command), load-data,
               restore-drill, dr-drill, rotate-secret(-stale), metric-images
  docs/        architecture + diagram-as-code, depth-item write-ups, video script, evidence/
../propertylite/                 the app (now reads RDS), tests, Dockerfile
../.github/workflows/deploy.yml  the only way code reaches prod
```

## Setup from zero

Prereqs: AWS CLI v2 with an admin profile, Terraform >= 1.10, `gh`, Python 3, and the sanitized dump at `~/rets_property_clean.sql` (licensed data, never committed).

```bash
# 1. Bootstrap (once). First apply uses local state, then moves itself into the bucket it made.
cd capstone/bootstrap
cp terraform.tfvars.example terraform.tfvars   # set budget_email
# comment out the backend "s3" block in versions.tf for the very first apply, then:
terraform init && terraform apply
# uncomment the backend block, then:
terraform init -migrate-state

# 2. Infra, first time (empty DB, bastion on for the load)
cd ../infra
cp terraform.tfvars.example terraform.tfvars   # set alert_email
terraform init
terraform apply -var enable_bastion=true
# click "Confirm subscription" in the SNS email

# 3. Load data once (uploads the dump to the private bucket, imports it, deletes it, takes the seed snapshot)
../scripts/load-data.sh

# 4. First deploy: push to main (or Actions -> Run workflow). The pipeline builds, deploys to green,
#    smoke-tests :8080, cuts over :80, then smoke-tests prod.
git push origin main

# 5. Turn the bastion off when you don't need it
terraform apply
```

## Everyday use

| Task | Command |
|---|---|
| Deploy | change `propertylite/`, push to `main`. That's the only path to prod |
| Which color is live | `aws elbv2 describe-listeners ...` or just `curl http://$ALB/health` (shows version and commit) |
| Manual rollback | `capstone/scripts/rollback.sh` |
| Smoke test anything | `capstone/scripts/smoke-test.sh http://$ALB [commit]` |
| Watch for downtime | `python3 capstone/scripts/probe.py http://$ALB/health --rate 5 --duration 0` |
| Run SQL | `capstone/scripts/db.sh "SELECT COUNT(*) FROM rets_property"` (bastion must be on) |
| Graphs without the console | `capstone/scripts/metric-images.sh 3` |
| End-of-session leak check | `capstone/scripts/audit.sh` |

## Teardown and rebuild

```bash
cd capstone/infra
terraform destroy                     # ~7 min
../scripts/audit.sh                   # only bootstrap items should remain

# Rebuild, restoring data from the seed snapshot (no re-import)
terraform apply -var db_snapshot_identifier=propertylite-seed    # ~12 min to a passing smoke test
```

**Measured rebuild (2026-12-15):** destroy started 06:42:57 and took **6m58s** (75 resources; RDS deletion 3m56s was the long pole). Apply started 06:50:01: **11m06s** for 70 resources, then `smoke-test.sh` passed on :80 at **11m50s** (serving release 2.5, commit `b9c9451`, data from `propertylite-seed`). The RDS restore is the critical path (**10m36s**). The NAT gateway (2m05s) and ALB (2m23s) finish long before it. `terraform plan` right after: *No changes*. No console clicks at any point.

Why a rebuild just works: the image survives in ECR (`:latest` is always the last build that passed prod smoke), the data survives in the `propertylite-seed` snapshot, and state lives in S3. The services start from `:latest` and the DB comes back from the snapshot with a brand new managed secret, which the new tasks read at start.

Things that do **not** carry over: the SNS email subscription (confirm it again), and the live color (a rebuild always starts with blue live).

## Costs

About **$0.15/hour** while `infra/` is up (NAT 30%, Fargate 25%, ALB 20%, RDS 13%, public IPv4 10%), so ~$3.60/day if left running. About **$0.10/month** when torn down (ECR images, seed snapshot, state bucket). The whole capstone build, all drills and the rebuild test came to roughly $0.50 of free-plan credits. Leaving the stack up for about a day around the video added about $3 more, which is exactly the "tear down every session" lesson. Details and one optimization per driver: [docs/cost.md](docs/cost.md).

## Decisions

The short version (the long one is in [docs/architecture.md](docs/architecture.md)):
- **RDS MySQL over DynamoDB:** the data came from MySQL, the API needs a city filter, and RDS makes the secrets, restore and DR depth items real. DynamoDB on-demand would cost about $0 idle and suits a pure key-value read path.
- **bootstrap/ vs infra/:** cheap, long-lived things survive. Everything billed by the hour gets destroyed after each session.
- **Imported, not recreated:** the OIDC provider and deploy role I clicked together in Week 10 are now in Terraform (`import` blocks), and the two broad managed policies on the role were swapped for one scoped inline policy.
- **Blue/green by hand** (two services, two target groups, the pipeline flips listeners) so every step is visible and rollback is a script.
- **Single NAT, single-AZ RDS:** deliberate cost choices. Their failure modes are measured in the DR runbook, along with what the fix costs.
- **AWS provider `~> 5.0` with VPC module 5.8.1,** same as Weeks 8 and 9. No feature I needed required v6.

## Things I learned the hard way here
- **Gunicorn sync workers cap throughput at about 1 request per network round trip.** The Week 11 load test from my laptop topped out at ~25 req/s with the task CPU near 0%. Switching to `gthread` took the same 0.25 vCPU task to ~260 req/s.
- **"Secrets at runtime" means task start.** RDS rotates its managed secret every 7 days, and old tasks then fail on every new connection. I measured a 2m48s outage and fixed it in two releases. Details in [docs/secrets.md](docs/secrets.md).
- **ALB listener changes take ~6 to 10s to land everywhere,** so a check right after the flip can hit the old build. Both the pipeline and `rollback.sh` pin the expected commit now.
- **A healthy `/health` proves nothing about the data path.** Release 2.2 passed unit tests, ECS deployment and ALB health checks, and was only caught by the `:8080` smoke test.
