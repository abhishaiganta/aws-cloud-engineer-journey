# Depth item 1: blue/green deployment

**Goal (handbook):** a second target group and a second ECS service. The ALB only cuts over after the new version passes checks on its own, with a documented rollback.

**Result:** three real releases through the pipeline on 2026-12-15, with a request probe hitting prod the whole time.

| Release | What happened | Prod requests during the run | Non-200 |
|---|---|---|---|
| 2.1 (good) | Deployed to idle (blue), passed :8080 smoke, cut over, prod smoke passed | 3,206 at 10 req/s | **0** |
| 2.2 (deliberately broken) | Deployed to idle (green), **failed** :8080 smoke, idle reverted, **prod never touched** | 3,945 at 10 req/s | **0** |
| manual rollback + roll forward | `rollback.sh` flipped 2.3 → 2.1 → 2.3 | 900 at 10 req/s | **0** |

## How it is built

| Piece | Where |
|---|---|
| Two target groups `pl-blue`, `pl-green` (IP targets, `/health` check every 10s, 2/2 thresholds, 30s deregistration delay) | `infra/alb.tf` |
| Two ECS services `property-api-blue`, `property-api-green` in private subnets of both AZs, circuit breaker with rollback | `infra/ecs.tf` |
| Listener **:80** (prod) and **:8080** (test). Terraform creates them and then ignores `default_action`, because the pipeline owns which color is live | `infra/alb.tf` |
| Pipeline | `.github/workflows/deploy.yml` |
| Shared smoke test | `scripts/smoke-test.sh` |
| Manual rollback | `scripts/rollback.sh` |
| Downtime probe | `scripts/probe.py` |

The pipeline works out which color is live by reading the :80 listener's target group. It never stores that state anywhere else, so nothing can drift.

### What the smoke test checks
The test listener **must** pass all four in the same round, with up to 20 attempts 6s apart:
1. `/health` is 200 **and its `commit` equals the commit being deployed** (the image gets the SHA at build time). This stops a stale task from passing for the new build.
2. `/ready` is 200 (the DB connection works).
3. `/properties/R100001` is 200 and returns that listing (a real query on the real table).
4. `/properties?city=Sacramento` is 200 and a JSON list.

ALB health checks alone only prove the process is up (`/health` is deliberately DB-free). Release 2.2 is exactly the case they miss.

## Run 1: release 2.1, the cutover sequence (timestamps from GitHub Actions, UTC)

| Time | Step |
|---|---|
| 04:45:58 | `test` job starts (pytest, 11 tests) |
| 04:46:19 | tests pass, `deploy` job starts |
| 04:46:24 to :25 | OIDC role assumed (1s) |
| 04:46:25 to :38 | image built and pushed as `:9b56c20...` (13s, cached layers) |
| 04:46:44 | live = **green**, idle = **blue**. New task definition `property-api:5` registered |
| 04:46:44 to 04:50:23 | blue updated to 2 tasks on the new image. `services-stable` = **3m39s** (task start + 2 healthy checks + old tasks draining for 30s) |
| 04:50:23 to :25 | :8080 → blue, **smoke PASS on attempt 1** with commit `9b56c20` |
| **04:50:26** | **CUTOVER: :80 → blue**, :8080 → green |
| 04:50:27 to :40 | prod smoke on :80: attempts 1 and 2 still saw 2.0, **PASS on attempt 3** (13s, listener propagation) |
| 04:50:40 to :42 | green scaled to 1 task (warm standby), `:latest` promoted to `9b56c20` |

**Total, push to done: 4m44s.** About 77% of it is waiting for new tasks to be healthy and old ones to drain.

What the probe saw (`evidence/bg-deploy-2.1-*.txt`):
```
requests   3206
non-200    0 (0.00%)
latency    p50 176 ms, p95 211 ms, max 1357 ms
build      04:45:46.590 first answered by 2.0/dfc860e
build      04:50:34.790 first answered by 2.1/9b56c20
build      04:50:34.990 first answered by 2.0/dfc860e
build      04:50:35.090 first answered by 2.1/9b56c20
```
- **Dropped requests during cutover: 0.**
- The listener change landed at 04:50:26, and the first answer from the new build came at 04:50:34.8. So the ALB takes about **8.8s** to apply a listener change everywhere. For about **0.3s** both versions answered (requests alternated between 2.0 and 2.1), then it was all 2.1. Nobody got an error, only one version or the other.
- The 1.4s max latency is one slow request during the switch. p95 did not move.

## Run 2: release 2.2, a bad deploy that never reached prod

The bug: I changed the table name to `rets_properties`, a typo in a default that only matters against the real DB. `pytest` passed (11/11) because the tests use the CSV and a fake connection. `/health` stayed 200, so the ECS deployment and the ALB health checks both looked green. That is the realistic failure: the deploy looks healthy but every real query fails.

| Time (UTC) | Step |
|---|---|
| 04:52:25 | live = **blue** (2.1), idle = **green**. 2.2 deployed to green |
| 04:55:34 | green "stable": tasks healthy, because `/health` doesn't touch the DB |
| 04:55:35 | :8080 smoke attempt 1: `/properties/R100001 503` |
| ... | 20 attempts, all `503` |
| 04:57:44 | **smoke FAIL**. Job runs "put the idle color back": green reverted to its previous task definition, 1 task |
| 04:57:45 | cutover, prod smoke and `:latest` promotion **skipped**. Job marked failed |

Prod during this run (`evidence/bad-deploy-2.2-*.txt`):
```
url        .../properties/R100001
requests   3945
non-200    0 (0.00%)
```
After the run, `curl /health` on :80 still answered `2.1/9b56c20` three times out of three. **The broken build never served a single prod request.**

Side effect worth knowing: the `propertylite-target-5xx` alarm went to **ALARM at 05:00:37**, because the smoke test's 503s on :8080 count toward the ALB's target 5xx metric. The monitoring saw the bad build even though users didn't. Then 2.3 fixed the typo and shipped normally.

## Run 3: manual rollback and roll forward (`scripts/rollback.sh --yes`)

Starting state: prod :80 = green 2.3, standby = blue 2.1 (1 task).

| Time (UTC) | Step |
|---|---|
| 05:03:20 | rollback starts. Checks blue has a healthy target, points :8080 at blue, smoke PASS (2.1) |
| **05:03:24** | **:80 → blue** (the API call took 1s), blue scaled to 2 |
| 05:03:33.98 | probe: first answer from 2.1 (**~10s** after the flip) |
| **05:04:06** | roll forward: **:80 → green** |
| 05:04:11.98 | probe: first answer from 2.3 (**~6s**) |

Probe over both flips: **900 requests, 0 non-200.**

Rollback is fast because the old color is still running. There is no image pull or task start, only a listener change. **Time to roll back: about 1s of API time plus 6 to 10s of ALB propagation.**

I found one bug here and fixed it: the post-flip check in `rollback.sh` passed against the *old* build, because the ALB was still propagating. It now reads the standby's commit from :8080 first and waits until :80 serves that exact commit.

## Rollback procedure (runbook)

| Situation | What to do |
|---|---|
| New build fails :8080 smoke | Nothing. The pipeline already reverted the idle color and prod never moved |
| Prod smoke fails right after cutover | Nothing. The pipeline flips :80 back automatically and fails the job |
| Problem found minutes or hours later | `capstone/scripts/rollback.sh`. It checks the standby is healthy and passes smoke, flips :80, scales the standby to 2 and the bad color to 1, then confirms :80 serves the standby's commit. Then fix forward with a new commit |
| Standby is also bad or gone | Re-run the last good pipeline run (Actions → re-run) or `workflow_dispatch` on the last good commit |

## Trade-offs and what I'd change

- **Warm standby cost.** Keeping the old color at 1 task costs about **$0.012/hour** (0.25 vCPU + 0.5 GB Fargate), about $9/month. It buys a 10-second rollback. Options: scale the standby to 0 after an hour (rollback then needs a ~2 to 3 minute task start), or run the standby on **Fargate Spot** (about 70% cheaper; an interruption only costs rollback speed).
- **The deploy is slow at about 4m40s**, mostly the health checks (2 × 10s) and the deregistration delay (30s), plus the old tasks draining. I could tighten the health check interval to 5s.
- **Mixed versions for about 0.3s at cutover.** Fine for a read-only API. For an API with schema changes, the DB change has to be backward compatible (expand, then contract) because both versions run against the same database.
- **The test listener is public** (GitHub-hosted runners have no fixed IP). A self-hosted runner in the VPC, or an internal test ALB, would close that. It's in the Well-Architected review.
- **AWS-native option:** ECS now has built-in blue/green deployments, and CodeDeploy does the same. I built it by hand to understand every step and to keep rollback as a one-line script I control.
