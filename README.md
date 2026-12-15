# AWS Cloud Engineer Journey

My IDX Exchange AWS Cloud Engineer internship portfolio: 12 weeks of taking one small app, **PropertyLite** (a Flask API over 55,212 sanitized real-estate listings), from a script on my laptop to a production deployment I can tear down and rebuild from code, deploy with zero downtime, and recover when it breaks.

**Capstone video (10 min):** _link goes here after recording_

![capstone architecture](capstone/docs/architecture.png)

## The capstone in one paragraph

ALB → ECS Fargate in private subnets across two AZs (blue/green services) → RDS MySQL 8.4 in isolated subnets, with the DB password held in Secrets Manager and injected at runtime. Everything is in Terraform, with remote state in S3. A push to `main` is the only way code reaches prod: GitHub Actions (OIDC, no keys) tests, builds, deploys to the idle color, smoke-tests it through a test listener, flips the prod listener, smoke-tests prod, and rolls back automatically if that fails. CloudWatch dashboard and alarms email me. I ran every failure mode for real and measured it:

| | Measured |
|---|---|
| Real deploy under load | **0 failed requests of 3,206** during cutover |
| Broken release | blocked before prod, **0 failed prod requests of 3,945** |
| Manual rollback | ~1s API call, live in ~10s, 0 errors |
| DB restore (snapshot / point-in-time) | **5m47s / 13m12s** from incident to the row being back |
| AZ failure | tasks: RTO **77s**; AZ network loss: 0 errors after 23s detection, full capacity in **261s** |
| Secret rotation | found a 2m48s outage RDS's 7-day auto-rotation would cause; fixed it, re-measured: **0 errors** |
| Teardown / rebuild | destroy **6m58s**, rebuild to passing prod smoke test **11m50s** |

Start here: **[capstone/README.md](capstone/README.md)**

## Week by week

| Week | Topic | What I built | Deliverable |
|---|---|---|---|
| 0 | Setup | WSL2, AWS CLI, Terraform, Git, PropertyLite running locally | [propertylite/](propertylite/) |
| 1 | Cloud fundamentals | Root MFA, zero-spend budget, admin IAM user, CLI | [week-01](week-01/README.md) |
| 2 | IAM | Least-privilege S3 uploader policy, test user, Access Analyzer | [week-02](week-02/README.md) |
| 3 | EC2 | PropertyLite on EC2 with user data, snapshot | [week-03/runbook.md](week-03/runbook.md) |
| 4 | Storage and databases | S3 lifecycle, RDS MySQL 8.4 import, PII removal (17 columns), ID remap, DynamoDB | [week-04/decision-guide.md](week-04/decision-guide.md) |
| 5 | VPC | Public/private subnets, NAT, bastion | [week-05](week-05/README.md) |
| 6 | Scaling | ALB + Auto Scaling group, target tracking, load test | [week-06/load-test-report.md](week-06/load-test-report.md) |
| 7 | Serverless | Lambda + HTTP API + DynamoDB + SQS/DLQ | [week-07](week-07/README.md) |
| 8 | Terraform | VPC as code | [week-08](week-08/README.md) |
| 9 | Containers | Dockerfile, ECR, ECS Fargate via Terraform | [week-09](week-09/) |
| 10 | CI/CD | GitHub Actions → ECR → ECS with OIDC (no stored keys) | [week-10](week-10/README.md) |
| 11 | Observability, Well-Architected, cost | Dashboard + alarm via CLI (fired it), Cost Explorer, six-pillar review | [week-11](week-11/README.md), [review](week-11/well-architected-review.md) |
| 12 | Capstone | Everything above as one production system, plus all four depth items | [capstone](capstone/README.md) |
| | Exam prep | SAA-C03 practice log | [exam-prep/practice-log.md](exam-prep/practice-log.md) |

## Skills

**AWS:** IAM (least privilege, OIDC federation, roles vs users, Access Analyzer), VPC (subnets, NAT, NACLs vs security groups), EC2, Auto Scaling, ALB, ECS Fargate, ECR, RDS MySQL (snapshots, PITR, managed secrets), DynamoDB, S3 (lifecycle, Block Public Access, encryption), Lambda, API Gateway, SQS, Secrets Manager, Systems Manager (Session Manager, Run Command), CloudWatch (metrics, metric math alarms, dashboards, Container Insights, logs), SNS, Cost Explorer, Budgets.

**Practices:** Terraform (modules, remote state with S3 locking, `import` blocks), GitHub Actions, blue/green deployment, smoke testing, failure drills with measured RTO/RPO, runbooks, the Well-Architected Framework, cost control, data sanitization (PII removal), Docker, Python/Flask, gunicorn, pytest.

## Repo rules I follow
- No secrets or data in git: `.gitignore` covers state, tfvars, `.pem`, `.sql` and `.env`. The listings dump never leaves my machine, except for a few minutes in a private bucket during the one-time load. Logs show checksums, not rows.
- Every lab is torn down the same day. `capstone/scripts/audit.sh` lists anything still billing.
