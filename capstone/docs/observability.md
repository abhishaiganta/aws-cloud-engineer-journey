# Observability

Everything is in Terraform ([`infra/observability.tf`](../infra/observability.tf)): the Week 11 dashboard and alarm, pointed at the capstone's real names, plus the alarms a real on-call person would want.

## Dashboard `training-dashboard`

| Row | Widgets |
|---|---|
| 1 | ECS CPU % (blue vs green, 70% line) · ECS memory % · running tasks per color (Container Insights) |
| 2 | ALB requests + target 5xx + ALB 5xx per minute · p95 `TargetResponseTime` · healthy hosts per target group |
| 3 | RDS CPU · RDS connections · RDS free storage |
| 4 | all alarms |

Container Insights is turned on in the cluster resource (`setting { name = "containerInsights" }`). Without it, the task-count widgets say "No data available" (Debug Lab 11.3).

Graphs exported straight from CloudWatch with `scripts/metric-images.sh` (no console):

![ECS CPU](evidence/ecs-cpu.png)
![ALB requests](evidence/alb-requests.png)
![Healthy hosts](evidence/healthy-hosts.png)
![RDS](evidence/rds.png)

You can read the whole session off these: the 04:44 and 04:50 cutovers (the CPU line hands over between colors), the load test at 05:05 to 05:13 (green near 90%, then scale-out to 4 tasks), the deploys during the rotation drills, and the DR drill at 06:11 to 06:18 (green's healthy hosts dropping to 1).

## Alarms (all → SNS topic `training-alerts` → email, on ALARM **and** OK)

| Alarm | Condition | Fired for real? |
|---|---|---|
| `high-cpu-property-api` (handbook) | **MAX(blue CPU, green CPU)** > 70% for 2 × 60s. Metric math, so it follows whichever color is live after every cutover | **Yes**: OK → ALARM at **05:10:37** (91%, 90%) during a 150-thread load test through the ALB. Service auto scaling took green from 2 to 4 tasks (05:10:06), CPU per task dropped, back to OK at **05:13:37** while the load was still running |
| `propertylite-target-5xx` | > 5 target 5xx per minute, 2 minutes | **Yes**: ALARM at **05:00:37**, caused by the broken 2.2 build answering 503 to the pipeline's :8080 smoke test. Users never saw those errors, but monitoring did |
| `propertylite-unhealthy-blue` / `-green` | any unhealthy target, 2 minutes | in state during deploys/DR (short dips) |
| `propertylite-rds-cpu` | RDS CPU > 80% for 5 minutes | no |
| `propertylite-rds-free-storage` | < 2 GiB free | no |
| (auto scaling) `TargetTracking-...-AlarmHigh/Low` | created by the ECS service auto scaling policy (50% CPU) | **Yes**: drove the 2 → 4 scale-out |

Week 11 lab run of the same alarm on the Week 9 stack: OK → ALARM at 04:13:41 → OK at 04:21:41 ([../../week-11/evidence/alarm-history.txt](../../week-11/evidence/alarm-history.txt)).

History files: [evidence/alarm-cpu-history.txt](evidence/alarm-cpu-history.txt), [evidence/alarm-5xx-history.txt](evidence/alarm-5xx-history.txt).

**Email:** the topic has an email subscription for my address. AWS only delivers after I click "Confirm subscription", and every rebuild recreates the subscription. Screenshots to take: `dashboard.png`, `alarm.png` (an alarm's History tab), `alarm-email.png`.

## Logs
- `/ecs/property-api` (7-day retention): gunicorn access logs plus the app's own warnings, for example `DB password re-read from Secrets Manager after access denied`, which is how I diagnosed the rotation issue.
- RDS error log exported to CloudWatch Logs (`enabled_cloudwatch_logs_exports = ["error"]`).

## What I'd add next
- An ALB **access log** bucket and a **p95 latency alarm** (right now latency is only on the dashboard).
- A **synthetic canary** (CloudWatch Synthetics) hitting `/properties/R100001` every minute. It's what my `probe.py` does by hand.
- **Log metric filters** on `database connection failed` so DB auth problems page me directly instead of showing up only as 5xx.
