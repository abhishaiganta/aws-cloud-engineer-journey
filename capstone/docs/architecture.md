# PropertyLite capstone: architecture (one page)

![architecture](architecture.png)

The diagram is code: `python capstone/docs/diagram.py` (needs `pip install matplotlib`) rebuilds `architecture.png`.

## What a request does

1. A user hits `http://<alb>/properties?city=Fresno` on port **80**.
2. The **ALB** (public subnets, both AZs) forwards to whichever target group the :80 listener points at. That color is **live**. The other color sits behind port **8080** and is only used to test a new build before it gets real traffic.
3. A **Fargate task** in a private subnet runs PropertyLite under gunicorn. It reads `DB_HOST`/`DB_USER` from plain env vars and `DB_PASSWORD` from **Secrets Manager**, injected by ECS when the task starts.
4. The app runs one parameterized query (`WHERE L_City = %s LIMIT 50`, using the `idx_L_City` index) against **RDS MySQL 8.4** in an isolated DB subnet, over TLS.
5. Logs go to CloudWatch Logs. Metrics feed the `training-dashboard` and six alarms that email me through SNS.

Code gets to prod one way only: push to `main`, then GitHub Actions tests, builds, pushes to ECR, deploys to the idle color, smoke-tests through :8080, flips :80, and smoke-tests prod.

## Weeks 1 to 11: kept, consolidated or replaced

| Week | What I built | In the capstone |
|---|---|---|
| 1 | Root MFA, budgets, admin IAM user, CLI | **Kept.** Zero-spend budget stays, plus a new $5/month capstone budget in Terraform. |
| 2 | Least-privilege IAM policy, S3 bucket, Access Analyzer | **Kept and applied.** Same thinking drives the scoped deploy role, the one-secret execution role policy and the bastion's one-object S3 read. The bucket stages the data dump for a few minutes during the load. |
| 3 | EC2 + user data running PropertyLite | **Replaced** by ECS Fargate. No servers to patch. |
| 4 | RDS MySQL 8.4, PII cleanup, DynamoDB | **Consolidated.** The sanitized `rets_property` table (55,212 rows, 17 PII columns dropped, IDs remapped to `R1xxxxx`) now lives in a Terraform-managed RDS instance. DynamoDB is not used (see decisions). |
| 5 | VPC with public/private subnets, bastion | **Consolidated** into Terraform: same 2-AZ public/private shape, plus isolated DB subnets. The SSH bastion became an SSM-only bastion with no inbound rules. |
| 6 | ALB + ASG + target tracking | **Pattern kept, target changed.** The ALB now targets ECS tasks by IP. ASG target tracking became ECS service auto scaling (50% CPU). |
| 7 | Lambda + API Gateway + DynamoDB + SQS/DLQ | **Not carried forward.** It was a second read path on a second data store. Running both would mean syncing two copies of the data. The container path does everything the API needs. |
| 8 | VPC in Terraform | **Kept.** Same module (5.8.1), now with NAT on and remote state. |
| 9 | Dockerfile, ECR, ECS Fargate via Terraform | **Kept and hardened:** gunicorn, non-root user, private subnets, ALB in front, Container Insights. |
| 10 | GitHub Actions + OIDC deploy | **Kept and extended:** tests gate the build, blue/green cutover with smoke tests and automatic rollback. The hand-made OIDC provider and role are now **imported** into Terraform, and the broad managed policies are replaced by a scoped inline policy. |
| 11 | Dashboard, SNS, CPU alarm (CLI) | **Moved into Terraform** with the capstone's real names, plus 5xx, unhealthy host, RDS CPU and RDS storage alarms. |

## Key decisions

- **RDS MySQL instead of DynamoDB.** The data came from MySQL and the API needs a city filter (a secondary index). RDS also makes the depth items real: an RDS-managed secret, snapshot and point-in-time restore, and a real RPO to talk about. DynamoDB on-demand would be cheaper at this traffic (about $0 idle versus about $12/month for a db.t4g.micro). I would pick it for a pure key-value read path.
- **Two Terraform roots.** `bootstrap/` (state bucket, ECR, OIDC role, budget) is applied once and survives. `infra/` (everything with an hourly cost) is destroyed after every session. Because the image stays in ECR, `terraform apply` of `infra/` brings the app straight back.
- **Blue/green with two ECS services, not CodeDeploy.** Two services and two target groups, with the pipeline flipping listeners. Every step is visible in the Actions log and in a shell script I can run by hand (`rollback.sh`).
- **One NAT gateway, single-AZ RDS.** These are deliberate cost choices with known failure modes, measured in the DR drill and costed in [dr-runbook.md](dr-runbook.md).
- **Remote state** in S3 with versioning, SSE, TLS-only access and S3-native locking (`use_lockfile = true`, no DynamoDB table).
- **Everything tagged** `Project=propertylite-capstone`, `ManagedBy=terraform`, `Env=prod` through provider `default_tags`.
