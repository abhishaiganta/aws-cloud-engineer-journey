# SAA-C03 practice log

Exam booked for: **Monday after Week 12** (fill in date and time once scheduled).
Passing score: 720 / 1000. Target on practice exams before the real one: 80%+ twice in a row.

## Scores

| # | Date | Source | Score | Time used | Weakest domains (from the score report) |
|---|---|---|---|---|---|
| 1 | | AWS Skill Builder official practice question set (free) | /20 | | |
| 2 | | Tutorials Dojo full exam, timed (65 Q, 130 min) | % | | |
| 3 | | Tutorials Dojo full exam, timed | % | | |
| 4 | | AWS official practice exam (Skill Builder) | % | | |

SAA-C03 domains, for tagging misses: **D1 Secure architectures (30%)**, **D2 Resilient (26%)**, **D3 High-performing (24%)**, **D4 Cost-optimized (20%)**.

## Missed questions: one sentence on why the right answer was right

Write it in my own words before reading the explanation twice. If I can't, it goes on the re-study list.

### Exam 1
| Q | Domain | Topic | Why the right answer is right |
|---|---|---|---|
| | | | |

### Exam 2
| Q | Domain | Topic | Why the right answer is right |
|---|---|---|---|
| | | | |

### Exam 3
| Q | Domain | Topic | Why the right answer is right |
|---|---|---|---|
| | | | |

## Things the capstone already taught me (exam-relevant, from hands-on)

| Exam topic | Where I did it for real |
|---|---|
| Security groups referencing security groups (tiered access) | `capstone/infra/security.tf`: alb-sg -> task-sg -> db-sg |
| NACLs are stateless, subnet-level, evaluated before SGs | DR drill: deny-all NACL on one subnet took out a whole AZ |
| Secrets Manager vs SSM Parameter Store, rotation | RDS-managed secret injected into ECS, rotated in `rotate-secret.sh` |
| RDS snapshots vs PITR, restore always makes a NEW instance | `restore-drill.sh` (both modes) |
| Multi-AZ RDS (HA, sync standby) vs read replica (scale, async) | DR runbook: why Multi-AZ is the fix for my RPO/RTO gap |
| NAT gateway is per AZ; VPC endpoints avoid NAT data charges | Single NAT trade-off in `dr-runbook.md` and the cost check |
| ALB target types (ip for Fargate), health checks, deregistration delay | `capstone/infra/alb.tf` |
| OIDC federation instead of long-lived keys; `sub` condition | Week 10 + imported role in `bootstrap/` |
| ECS task role vs task execution role | `capstone/infra/ecs.tf` and `docs/secrets.md` |
| S3 Block Public Access, SSE, versioning, TLS-only bucket policy | Terraform state bucket |
| Target tracking scaling | Week 6 ASG and the ECS service auto scaling policy |
| CloudWatch alarms on metric math, SNS fan-out | `high-cpu-property-api` = MAX(blue, green) |

## Re-study list
- 
