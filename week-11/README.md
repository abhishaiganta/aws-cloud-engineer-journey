# Week 11: Observability, Well-Architected and cost

Deliverable: [well-architected-review.md](well-architected-review.md). Everything else here is the lab work behind it.

## Lab 11.1: dashboard and alarm, CLI only

I ran it against the Week 9 stack, so the names match the handbook exactly (`training-cluster` / `property-api-service`). The whole lab is one script, [lab-11.1.sh](lab-11.1.sh): `up`, `image`, `observe`, `load`, `status`, `down`.

1. `terraform apply` in `week-09/`. Before that I added Container Insights to the cluster **in Terraform** (a `setting { name = "containerInsights" }` block), not in the console. That is Debug Lab 11.3's root cause fixed up front: without it the dashboard says "No data available".
2. Pushed an image (built locally with Docker this time), forced a deployment, and checked `runningCount = 1` and `/health`.
3. `put-dashboard` from [dashboard.json](dashboard.json). It's the handbook widget plus memory, running vs desired tasks, network bytes and an alarm widget. Then `sns create-topic training-alerts`, an email subscription, and the handbook's `put-metric-alarm` exactly as written (plus `--ok-actions` so I also hear when it recovers).
4. Made it fire. Fargate has no SSH, so Week 6's `stress` command doesn't work. Instead I pushed the CPU with HTTP load from WSL using [../capstone/scripts/load.py](../capstone/scripts/load.py) (stdlib Python, 80 threads, 8 minutes).

### What happened (UTC, 2026-12-15)

| Time | Alarm state | Why |
|---|---|---|
| 04:04:41 | INSUFFICIENT_DATA → **OK** | first datapoints |
| 04:13:41 | OK → **ALARM** | `2 datapoints [99.47, 83.02] were greater than the threshold (70.0)` |
| 04:21:41 | ALARM → **OK** | load finished, CPU back to 0.1% |

Full history: [evidence/alarm-history.txt](evidence/alarm-history.txt). Graph: [evidence/ecs-cpu-load.png](evidence/ecs-cpu-load.png). Load run: 125,896 requests, 0 errors, ~260 req/s.

![CPU during the load test](evidence/ecs-cpu-load.png)

### The interesting part: my first load test didn't move the CPU

The first run only reached **~25 req/s** and the task CPU stayed at **~0.2%**. Every request took 3.3s under load but 0.2s on its own. The bottleneck wasn't the CPU. Gunicorn's default **sync** workers handle one connection at a time and sit idle for a full network round trip (~70 ms from my laptop to us-east-1) on each one. With 2 workers that caps out around 25 req/s no matter how much CPU is free.

I switched the Dockerfile to `--worker-class gthread --threads 4` (2 processes × 4 threads) and the same 0.25 vCPU task did **~260 req/s** and pegged the CPU at 99%. The graph shows both phases: the small bump around 04:05 is the sync-worker run, and the jump at 04:09 is gthread. The change went into the capstone image too. Behind the ALB the round trip is under 1 ms, so sync workers would have looked fine there and this would have stayed hidden.

### Alarm email
The subscription was created, but it stays `PendingConfirmation` until I click the link in the email, so this run did not send one. The capstone recreates the same topic with Terraform, and once confirmed it emails on both ALARM and OK. Screenshot to take: `alarm-email.png`.

### Teardown
Deleted the alarm, dashboard and topic with the CLI, then `terraform destroy` in `week-09` (25 destroyed). The capstone recreates all three in Terraform under the same names.

## Lab 11.2: Cost Explorer

Cost Explorer through the CLI ([evidence/cost-explorer-cli.txt](evidence/cost-explorer-cli.txt)). One quirk of the AWS **free plan**: credits are netted against every service, so grouping by service shows $0.00 everywhere. To see what each service actually cost I had to filter on `RECORD_TYPE = Usage`.

The last 7 days were almost $0 because nothing ran between Week 10 and this week. So I looked at the whole program (Oct 1 to Dec 15): **$0.76 gross, $0.00 net after credits.**

| # | Driver | Gross | Why it cost money |
|---|---|---|---|
| 1 | **EC2-Other: NAT gateway** | $0.18 hours + $0.02 data | Week 5's VPC and every Terraform run with NAT. A NAT bills ~$0.045/hour **just for existing**, whether traffic flows or not |
| 2 | **EC2-Other: CPU credits (t3)** | $0.12 | Week 6's stress test. T3 instances default to *unlimited* mode, so running them above baseline CPU bills surplus credits. The load test cost more than the instances (see #4) |
| 3 | **ECS (Fargate)** | $0.14 | Weeks 9 and 10 plus this week's lab: vCPU-hours ($0.118) and GB-hours ($0.026) |
| 4 | **VPC: public IPv4** | $0.11 | Since Feb 2024 every public IPv4 address bills $0.005/hour: the Week 9 task's public IP, the NAT's EIP, the ALB's IPs and EC2 public IPs |
| 5 | EC2 compute (t3.micro) | $0.09 | Weeks 3, 5 and 6 instances |
| 6 | ELB | $0.045 | Week 6 ALB, about 2 hours |

The handbook asks for the top 3: **NAT gateway, Fargate, and public IPv4** (or T3 CPU credits, depending on how you group them). All four are about *time running*, not traffic. That's why tearing down at the end of every session is the single biggest cost control.

**Trusted Advisor:** free-plan accounts only get the core checks, and "Low Utilization Amazon EC2 Instances" needs Business support. With nothing running there is nothing to flag. Screenshot of the page to take: `cost-explorer.png` (Cost Explorer, group by Service, last 7 days).

## Screenshots

These are real CloudWatch and Cost Explorer data, rendered with `cloudwatch get-metric-widget-image` and the Cost Explorer API instead of the console, so no account details show up in them.

**Dashboard** (`training-dashboard`, during the capstone's restore drill and load test):

![dashboard](dashboard.png)

**CPU alarm going to ALARM and back to OK** (2026-12-17, 04:18:53 to 04:22:53 UTC). CloudWatch stamps each point at the start of its minute, and the alarm needs 2 full minutes above 70%, so the ALARM line lands a little after the spike starts:

![alarm](alarm-in-alarm.png)

**Cost by service, last 7 days** (gross usage, before free-plan credits). The 12-17 bar is the capstone stack left up for the recording:

![cost](cost-explorer.png)

Still mine to add from the console: `alarm-email.png` (the SNS email) and `billing-screenshot.png` (weekly habit).
