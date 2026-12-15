# Well-Architected review: PropertyLite capstone

**What I reviewed:** the Week 12 capstone as it actually ran on 2026-12-15: ALB → ECS Fargate (blue/green, 2 AZs) → RDS MySQL 8.4, all in Terraform, deployed only through GitHub Actions. I wrote the scores *after* running the depth-item drills, so each one is backed by something I measured, not by what the design was supposed to do.

**Scale:** 1 = not addressed, 3 = reasonable for a small team, 5 = what I'd defend in a real production review.

| Pillar | Score | Biggest real gap | Fix |
|---|---|---|---|
| Operational Excellence | **4** | Runbooks are scripts I run by hand; nothing pages a human with context | Link each alarm to its runbook section and add a CloudWatch Synthetics canary |
| Security | **3** | No HTTPS and no WAF on a public ALB; the app connects to MySQL as the master user | ACM certificate + 443 listener + redirect, AWS WAF managed rules, read-only DB user |
| Reliability | **3** | Single-AZ RDS and a single NAT gateway in the same AZ | RDS Multi-AZ, then a NAT per AZ |
| Performance Efficiency | **3** | Sizing is a guess; no latency target or alarm | Set an SLO (p95 < 300 ms), alarm on it, right-size from Container Insights data |
| Cost Optimization | **4** | The idle color and the NAT gateway bill around the clock | Fargate Spot for the standby color, Graviton tasks, endpoints vs NAT by data volume |
| Sustainability | **3** | x86 tasks and an always-on standby | ARM64 (Graviton) tasks, scale the standby to zero off-hours |

---

## 1. Operational Excellence: 4 / 5

**What's good (evidence):**
- Everything is code: two Terraform roots, 74 infra resources, the Week 10 click-made OIDC role **imported**, not recreated. `terraform plan` shows no drift after deploys because the pipeline-owned fields (`task_definition`, `desired_count`, listener actions) are in `ignore_changes`.
- Code reaches prod one way only: tests → build → deploy to idle → smoke on :8080 → cutover → prod smoke, with auto-revert. A broken release (2.2) was stopped before cutover with **0 failed prod requests out of 3,945**.
- Every failure mode was practiced and timed: bad deploy, rollback (~10s), DB restore (5m47s snapshot, 13m12s PITR), AZ loss (RTO 77s / 261s), secret rotation.
- Two drills turned up real bugs, which I then fixed: gunicorn sync workers capping throughput, and the 7-day secret rotation causing 503s.

**Gap:** the runbooks are documents plus scripts *I* run, and the alarms email a bare metric name. At 3 a.m. someone would have to know where to look.

**Fix:** put the runbook link and the first command in every alarm description (SNS → email already carries it). Add a **CloudWatch Synthetics canary** that does what my `probe.py` does, every minute, so "can a user fetch a listing" is itself monitored. Longer term, an SSM Automation document for "evacuate AZ" so step 3 of the DR runbook is one click.

## 2. Security: 3 / 5

**What's good (evidence):**
- No long-lived keys in CI (OIDC). The deploy role went from `AmazonECS_FullAccess` + `AmazonEC2ContainerRegistryPowerUser` to **one scoped inline policy**: push to one repo, update `property-api-*` services, flip listeners on one ALB, pass two specific roles.
- DB password never in code, image, task definition, variables or state (checked, see `capstone/docs/secrets.md`). Execution role and task role can each read **one** secret ARN.
- Network tiers: tasks have no public IP and accept 8080 only from the ALB SG. The DB is in isolated subnets with no internet route and accepts 3306 only from tasks and the bastion. The bastion has **no inbound rules** (SSM only, IMDSv2 required).
- Encryption: RDS storage encrypted, app → DB over TLS verified against the RDS CA, state bucket SSE + versioning + TLS-only policy + Block Public Access, ECR scan on push. Container runs as a non-root user.
- I also rotated an admin access key that had been exposed in Week 1 and was still active.

**Gaps:**
1. **Plain HTTP on a public ALB, and no WAF.** Anyone between a user and the ALB can read or modify responses, and nothing filters abusive traffic.
2. **The app uses the RDS master user.** A SQL injection bug (the code is parameterized and tested, but still) would run with full DB rights.
3. **The :8080 test listener is open to the internet**, so the idle color, which may be an untested build, is publicly reachable. GitHub-hosted runners have no fixed IPs to allow-list.
4. The admin IAM user still exists for day-to-day CLI work. It should be IAM Identity Center with short-lived credentials.

**Fix (in order):** ACM certificate + HTTPS listener + HTTP→HTTPS redirect, and **AWS WAF** with the AWS managed Core and Known-Bad-Inputs rule sets plus a rate-based rule. Create a `propertylite_ro` MySQL user with `SELECT` on one table, its own secret and rotation (or go straight to **RDS IAM authentication**). Restrict :8080 with `test_listener_cidrs` to a self-hosted runner's IP, or move the smoke test inside the VPC. Move my own access to IAM Identity Center.

## 3. Reliability: 3 / 5

**What's good (evidence):**
- App tier is multi-AZ and self-healing: killing every task in AZ a → back to full capacity in **77s** with **1** failed request. Cutting AZ a off the network → **0 errors after the ALB's 23s detection window**, full capacity again in 261s.
- Deploys are zero-downtime (**0 of 3,206** failed during a real cutover) and can be rolled back in about 10s.
- Automated backups with PITR, plus manual snapshots, both **actually restored** and verified through the API.
- ECS deployment circuit breaker with rollback, and service auto scaling (2 → 4 tasks under load, measured).

**Gaps:**
1. **RDS is single-AZ in us-east-1a.** An AZ-a outage takes the data tier down. Recovery is a PITR into AZ b (~13 min measured) plus repointing the app: **RTO ~15 to 20 min, RPO ≤ 5 min.**
2. **The only NAT gateway is also in AZ a.** In a real AZ-a outage, tasks in AZ b keep serving but **no new task can start** (no route to ECR, Secrets Manager or Logs), so I can't scale or replace anything. My NACL drill didn't hit this because it only cut the app subnet. I found it by reasoning about the drill, not in the drill itself.
3. During an AZ failure, about 50% of requests time out for the ~22s it takes the ALB to notice.

**Fix:** `db_multi_az = true` (about +$12/month: failover in ~1 to 2 min, RPO ≈ 0). `one_nat_gateway_per_az = true` (+$33/month) or VPC endpoints. Health check interval 10s → 5s. All in `capstone/docs/dr-runbook.md` with costs.

## 4. Performance Efficiency: 3 / 5

**What's good (evidence):**
- Queries are bounded and indexed: `WHERE L_City = %s LIMIT 50` uses `idx_L_City`, and lookups by ID use the unique key. The API never loads the 55k-row table.
- Connections are reused per worker thread (`ping(reconnect=True)`) instead of one connection per request.
- The Week 11 load test found that gunicorn sync workers capped a task at ~25 req/s over a 70 ms link. Switching to `gthread` gave **~260 req/s on 0.25 vCPU**, 10x on the same hardware.
- Prod p50 latency from my laptop ~**180 ms**, p95 ~**210 ms**, most of it the network round trip.

**Gap:** there's no performance **target**. 0.25 vCPU / 0.5 GB and "2 tasks" are inherited from Week 9, not chosen from data, and latency is graphed but not alarmed on. Under the 150-thread test the live tasks hit ~90% CPU before auto scaling reacted.

**Fix:** write an SLO (p95 < 300 ms at the ALB, 99.9% non-5xx), alarm on `TargetResponseTime` p95, and use a week of Container Insights CPU and memory data to right-size. Memory averaged ~15% (max 26%) across the session, so 0.5 GB is generous; the data says the CPU, not memory, is the constraint. Optional: a 60s cache on `/properties?city=` (the data hardly changes).

## 5. Cost Optimization: 4 / 5

**What's good (evidence):**
- The whole hourly-cost stack is destroyed after every session. The persistent bootstrap layer costs **< $0.10/month**. Running ~$0.15/hour; the program so far cost **$0.76 gross** (all credits).
- Budgets at $0 and $5 with forecast alerts. ECR lifecycle keeps 10 images. Log retention 7 days. RDS `delete_automated_backups = true` (the Week 4 retained-backup leak can't recur). End-of-session `audit.sh` lists anything left behind.
- Smallest Graviton DB class. The seed snapshot makes destroy/rebuild cheap.

**Gap:** while it is up, the fixed costs dominate: NAT (30%) and the **always-on standby color** (1 task, about $9/month just to make rollback 10s instead of 3 minutes).

**Fix:** run the standby color on **Fargate Spot** (~70% cheaper, and an interruption only slows rollback), switch tasks to **ARM64/Graviton** (~20% cheaper), and reassess NAT vs VPC endpoints once real traffic volumes are known.

## 6. Sustainability: 3 / 5

**What's good:** RDS on Graviton (db.t4g). Nothing runs when nobody is working on it (destroy after every session). Scale-in of the standby color to 1 task. Small images (python:3.12-slim). Bounded queries mean very little CPU per request.

**Gap:** the Fargate tasks are x86, and in a long-running version the standby color would sit idle 24/7.

**Fix:** multi-arch image and `cpu_architecture = "ARM64"` (Graviton uses up to ~60% less energy for the same work, per AWS). Scale the standby to 0 outside working hours with scheduled scaling. Keep the destroy-after-session habit for non-prod.

---

## What I'd do with one more week, in order
1. HTTPS + WAF on the ALB (Security 3 → 4)
2. RDS Multi-AZ + a second NAT (Reliability 3 → 4)
3. Read-only DB user or IAM DB auth (Security)
4. Synthetics canary + p95 latency alarm (Ops, Performance)
5. Graviton tasks + Spot standby (Cost, Sustainability)
