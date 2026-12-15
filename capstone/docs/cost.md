# Cost check (Week 12, day 9)

**Account:** AWS free plan with credits ($159 left before this week). Everything below is gross cost; the credits covered all of it, so the net bill is $0.00.

Cost Explorer lags by up to 24 hours, so today's capstone hours show up tomorrow (screenshot to take: `capstone/docs/cost-explorer.png`, group by Service, Dec 14 to 16). Until then, the per-hour numbers below are from the us-east-1 on-demand price list and the exact resources Terraform creates.

## What it costs while `infra/` is up

| Resource | Qty | $/hour | Share |
|---|---|---|---|
| NAT gateway | 1 | 0.045 (+0.045/GB) | **30%** |
| Fargate tasks (0.25 vCPU, 0.5 GB) | 3 (2 live + 1 standby) | 3 × 0.0123 = 0.037 | **25%** |
| ALB | 1 | 0.0225 (+~0.008 LCU) | **20%** |
| RDS db.t4g.micro + 20 GB gp3 | 1 | 0.016 + 0.003 | **13%** |
| Public IPv4 addresses | 3 (ALB × 2, NAT EIP) | 3 × 0.005 = 0.015 | **10%** |
| Secrets Manager, alarms, dashboard, Container Insights, logs | | ~0.003 | 2% |
| **Total** | | **≈ $0.15/hour** | about $3.60/day, about **$108/month** if left on |
| SSM bastion (only during loads/drills) | t4g.micro + 8 GB | +0.009 | |

**This session:** infra was up for about 3 hours (plus the drills' temporary restored DB instances, ~20 min each), so about **$0.50 of credits** for the whole capstone build, all four depth items and the rebuild test.

**Persistent (bootstrap) cost:** state bucket (a few KB, < $0.01/month), ECR (~10 images × ~70 MB ≈ 0.7 GB × $0.10 = **~$0.07/month**), seed RDS snapshot (**~$0.02/month**), secret (deleted with the DB). Effectively **under $0.10/month** between sessions.

## Week 1 to 11 actuals (Cost Explorer, gross, before credits)

From `week-11/evidence/cost-explorer-cli.txt` (Oct 1 to Dec 15): **$0.76 total**. Top drivers: NAT gateway hours ($0.18), T3 CPU credits from the Week 6 stress test ($0.12), Fargate vCPU ($0.12), public IPv4 ($0.11), t3.micro hours ($0.09), ALB ($0.045).

## One optimization per driver

| Driver | Optimization | Saves | Trade-off |
|---|---|---|---|
| **NAT gateway** | VPC endpoints for ECR (api, dkr), Logs, Secrets Manager + free S3 gateway endpoint, then drop the NAT | NAT is $33/month fixed; endpoints are about $58/month for 2 AZs, so they **only win at high data volume** or when you need 2 NATs anyway (DR runbook) | more resources to manage |
| **Fargate** | Run the **standby color on Fargate Spot** (~70% off), or scale it to **0** an hour after a deploy | ~$6 to $9/month | Spot can be interrupted (only slows rollback); 0 standby means a ~3 min rollback instead of ~10s |
| **Fargate** | **Graviton (ARM64)** tasks: ~20% cheaper per vCPU-hour. The image is pure Python, so it only needs a multi-arch build | ~$2/month | build `--platform linux/arm64` |
| **ALB** | No cheaper drop-in for HTTP routing with blue/green. Could share one ALB across environments with host-based rules | n/a here | |
| **RDS** | Already the smallest Graviton class. For dev, **stop** the instance between sessions (stops for 7 days max), or since the seed snapshot exists, keep destroying it | storage only while stopped | |
| **Public IPv4** | IPv6 / dual-stack ALB, no public IPs on tasks (already done) | $0.005/h per address avoided | |
| **Logs** | 7-day retention (already set; Week 9 used 1 day) | minimal | |
| **Everything** | **Tear down after every session** (`terraform destroy`, then `scripts/audit.sh`). This is by far the biggest lever: ~$108/month → ~$0.10/month | ~99% | rebuild takes ~12 min (measured 11m50s) |

Budgets: the Week 1 zero-spend budget plus `propertylite-capstone-monthly` ($5, alert at 80% actual and 100% forecast) in `bootstrap/budget.tf`.
