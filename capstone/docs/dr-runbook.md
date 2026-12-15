# Depth item 4: DR runbook, AZ failure (one page)

**Setup it applies to:** live color = 2 Fargate tasks spread over us-east-1a and us-east-1b behind the ALB. 1 NAT gateway (AZ a). RDS single-AZ (AZ a), automated backups with PITR. Drill script: [`scripts/dr-drill.sh`](../scripts/dr-drill.sh), with a 5 req/s probe on `/properties/R100001` the whole time. Log: `evidence/dr-drill-20261215T061113Z.log`.

## Measured on 2026-12-15 (UTC)

| Scenario | What I did | Detection | Back to full capacity (RTO) | Failed requests |
|---|---|---|---|---|
| **A. Tasks in AZ a die** | `ecs stop-task` on every live task in us-east-1a (06:11:48) | ECS, instantly | **77s** (06:13:00: 2 healthy, new task placed back in 1a) | **1 of ~360** (one 502 as the old target drained) |
| **B. AZ a's network is gone** | deny-all NACL on the AZ-a private app subnet (06:13:42) | ALB marked the AZ-a target unhealthy after **23s** (2 failed checks × 10s) | **261s** (06:18:02: 2 healthy, both in AZ b, after evacuating at 06:14:06) | **57**, all timeouts, all in those first **22s**. **0 after detection** |
| **Data tier lost** | measured in the restore drill (PITR into a new instance) | n/a | **~13 min** to restore + about 4 to 5 min to repoint the app | RPO **≤ 5 min** (see below) |

Whole drill: 2,144 requests, 58 failed (2.7%), every one inside the two windows above.

## Runbook: AZ failure

1. **Confirm it's an AZ problem, not the app.** Dashboard: `HealthyHostCount` for the live color drops by half, `propertylite-unhealthy-<color>` alarm fires, ECS events show tasks in one AZ failing health checks. Check the AWS Health Dashboard.
2. **Do nothing for the first ~30s.** The ALB already stops sending traffic to unhealthy targets in about 20s, and the surviving AZ carries the load (measured: zero errors after detection).
3. **Evacuate the bad AZ** so ECS stops trying to place tasks there:
   ```bash
   aws ecs update-service --cluster training-cluster --service property-api-<live> \
     --network-configuration "awsvpcConfiguration={subnets=[<private-subnet-b>],securityGroups=[<task-sg>],assignPublicIp=DISABLED}"
   aws ecs wait services-stable --cluster training-cluster --services property-api-<live>
   ```
   Measured: full capacity again in about 4 minutes. Do the same for the standby color.
4. **If the DB's AZ is the one that failed** (it is: RDS lives in AZ a): the API returns 503 on `/properties*` while `/health` stays 200. Restore into AZ b:
   `restore-db-instance-to-point-in-time --use-latest-restorable-time --availability-zone us-east-1b ...` (about 10 to 13 min measured), then `terraform apply` with the new endpoint (or update `DB_HOST`) and redeploy. Copy back any rows written later if the old instance returns.
5. **When AZ a recovers:** put both subnets back (`terraform apply` does that: the service's network config is in Terraform), then **`aws ecs update-service --force-new-deployment`** to spread tasks over both AZs again. Measured: tasks stayed in AZ b until the forced deployment, which rebalanced in 314s. I also turned on ECS `availability_zone_rebalancing`, but it didn't move them within 10 minutes in my test, so the forced deployment is the step to rely on.
6. Write up: timeline, error count from the ALB metrics, what to change.

## RTO / RPO, honestly

| Layer | RTO | RPO | Why |
|---|---|---|---|
| App (tasks) | ~20s to stop errors, ~4 min to full capacity | none (stateless) | 2 AZs + ALB health checks |
| Egress (NAT) | **until AZ a returns** for new tasks in AZ b | n/a | the only NAT is in AZ a, see below |
| Data (RDS) | **~15 to 20 min** (restore + repoint) | **≤ 5 min** of writes | single-AZ; PITR replays logs shipped about every 5 min. In the drill `LatestRestorableTime` was 36s behind real time when the restore started |

**The single NAT is the hidden single point of failure.** My NACL test only cut off the *app* subnet in AZ a, so the NAT (public subnet, AZ a) kept working and the evacuated tasks in AZ b could still pull the image and fetch the secret. In a real AZ-a outage the NAT dies too. Tasks already running in AZ b keep serving (they don't need egress for requests: the DB is inside the VPC). But any **new** task in AZ b fails to start: it can't reach ECR, Secrets Manager or CloudWatch Logs. So step 3 would only work for capacity that already exists: **1 task, not 2**.

## Fixes and what they cost (us-east-1, on-demand, about 730 h/month)

| Fix | Closes | Extra cost |
|---|---|---|
| **RDS Multi-AZ** (sync standby in AZ b, automatic failover in about 1 to 2 min) | data RTO 15-20 min → ~2 min, RPO → ~0 | about **+$12/month** for db.t4g.micro (+ storage for the standby) |
| **NAT gateway per AZ** | new tasks in AZ b can start during an AZ-a outage | **+$33/month** (+$0.045/GB processed) |
| **VPC endpoints instead of NAT** (ECR api + dkr, Logs, Secrets Manager, S3 gateway) | the same, and no NAT data charges | about **$7.30/month per endpoint per AZ**: 4 interface endpoints × 2 AZs ≈ **$58/month** (S3 gateway is free). Cheaper than NAT only at high traffic |
| **3 tasks per color over 3 AZs** | losing an AZ costs 1/3 of capacity, not 1/2 | +1 task ≈ +$9/month |
| **Faster health checks** (interval 5s, unhealthy threshold 2) | the 22s window of timeouts → ~10s | free (a bit more health-check traffic) |

For a production version of PropertyLite I'd do **Multi-AZ RDS first** (cheapest fix for the biggest gap), then a **second NAT**, then the faster health checks. All three are small Terraform changes: `db_multi_az = true`, `single_nat_gateway = false` with `one_nat_gateway_per_az = true`, and the target group `interval`.
