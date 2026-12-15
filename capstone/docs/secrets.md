# Depth item 2: secrets management

**Goal (handbook):** the RDS master password (and any config sitting in env vars or Terraform variables) moves into Secrets Manager, and the ECS task pulls it at runtime instead of having it in the image or the task definition in plaintext.

**Result:** the password is never in code, the image, the task definition, Terraform variables or Terraform state. The extra I went for was rotation. That turned up a real outage mode: RDS auto-rotates this secret every 7 days, and that would have broken the running app. I fixed it in the app and re-measured. Evidence: `evidence/secrets-evidence.txt` and `evidence/rotate-*.log`.

## How it is wired

```
RDS (manage_master_user_password = true)
   └── creates + owns secret  rds!db-<id>   {"username":"admin","password":"..."}
                                      ▲                  ▲
         ECS agent, at task start     │                  │  app, only after "access denied"
         (execution role: 1 secret)   │                  │  (task role: same 1 secret)
                                      │                  │
   task definition: secrets = [{ name = "DB_PASSWORD", valueFrom = "<arn>:password::" }]
```

1. **RDS generates the password** (`manage_master_user_password = true` in `infra/rds.tf`). Terraform never sees the value, so it can't leak into `terraform.tfstate`, plan output or CI logs.
2. **The task definition holds a pointer, not a value.** `DB_PASSWORD` is a `secrets` entry with `valueFrom = <secret-arn>:password::` (the `password` JSON key of the secret). The plain `environment` block holds only `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER` and `DB_SECRET_ARN`, none of them secret.
3. **The execution role** (used by the ECS agent before the container starts) has `AmazonECSTaskExecutionRolePolicy` plus one inline statement: `secretsmanager:GetSecretValue` on **that one secret ARN**. The secret uses the AWS-managed `aws/secretsmanager` KMS key, so no separate KMS grant is needed.
4. **The task role** (the app's own identity) can read the same single secret, used only for the rotation fix below, plus the `ssmmessages` channel for ECS Exec.
5. **In transit:** the app talks to MySQL over TLS, verified against the RDS CA bundle baked into the image.

## Proof that nothing is in plaintext (2026-12-15, IDs masked)

From `evidence/secrets-evidence.txt`:

```json
"environment": [
  { "name": "DB_NAME", "value": "training_data" },
  { "name": "DB_HOST", "value": "propertylite-db.<id>.us-east-1.rds.amazonaws.com" },
  { "name": "DB_PORT", "value": "3306" },
  { "name": "DB_USER", "value": "admin" }
],
"secrets": [
  { "name": "DB_PASSWORD",
    "valueFrom": "arn:aws:secretsmanager:us-east-1:<acct>:secret:rds!db-<id>:password::" }
]
```
(`DB_SECRET_ARN` was added in release 2.4, see below.)

| Where a password could hide | Checked how | Result |
|---|---|---|
| Task definition | `describe-task-definition`, above | only a `valueFrom` ARN |
| Terraform variables / tfvars example | `grep -i password infra/variables.tf infra/terraform.tfvars.example` | none |
| Terraform state | parsed `terraform show -json` for any non-empty attribute named `*password*` | **none** (the RDS `password` attribute is null) |
| Docker image | `grep -i password Dockerfile`, and the image only has `app.py`, the CSV and the CA bundle | none |
| Git history | `git log -p \| grep -iE "AKIA\|password\s*[:=]"` | nothing sensitive |
| CI | the pipeline never reads the secret; it only copies the task definition (which has the pointer) | n/a |
| Bastion / DB drills | `scripts/db.sh` fetches the secret **on the bastion** and passes it to `mysql` via `MYSQL_PWD`, so it's never in my terminal, the SSM command document or CloudTrail | n/a |

Execution role policy (`propertylite-ecs-execution`, inline `read-db-secret`):
```json
{ "Sid": "OnlyTheRdsManagedSecret", "Effect": "Allow",
  "Action": "secretsmanager:GetSecretValue",
  "Resource": "arn:aws:secretsmanager:us-east-1:<acct>:secret:rds!db-<id>" }
```

## Rotation: what I measured

`describe-secret` showed `OwningService: rds`, `RotationEnabled: true`, `AutomaticallyAfterDays: 7`. So RDS rotates this password **every week on its own**. ECS only injects `DB_PASSWORD` when a task **starts**. A task that lives longer than a week has a stale password in its environment.

I ran four rotations with `aws secretsmanager rotate-secret` and a 5 req/s probe on `/properties/R100001` (`scripts/rotate-secret.sh` and `scripts/rotate-secret-stale.sh`):

| # | App version | What I did after rotating | Prod errors | Outage |
|---|---|---|---|---|
| 1 | 2.3 | Restarted both colors right away (`force-new-deployment`) | none seen | 0 (rotation took **73s**, restart **175s**) |
| 2 | 2.3 | Did **not** restart. Dropped the app's DB connections (as an idle timeout, DB reboot or failover would) | **621 of 1,667 (37%)**, all 503 | **~2m48s**: 503 until a forced redeploy replaced every task |
| 3 | 2.4 (re-read secret on "access denied") | same as #2 | 42 of 1,666 (2.5%) | **~32s** |
| 4 | **2.5** (try AWSCURRENT, then AWSPENDING) | same as #2 | **0 from the rotation itself**; 12 errors in 2.2s were from my manual KILL of in-flight queries | **0** |

### What went wrong in run 2, and how I fixed it

- **Run 2:** after the rotation, every reconnect used the old password, which got `ERROR 1045 Access denied`, so the app returned 503. Only replacing the tasks fixed it: 203s for the redeploy, with errors until the last old task drained. In real life this happens **every 7 days**, whenever a connection drops.
- **Fix 1 (release 2.4):** on error 1045 the app re-reads the secret with its task role and reconnects. The task role can read only that one ARN, which the app gets from `DB_SECRET_ARN`.
- **Run 3** still had 42 errors. The logs showed why: the DB started rejecting the old password at **05:43:15**, but Secrets Manager only moved `AWSCURRENT` to the new version at **05:43:24 to :27**. For those ~9s the new password existed **only as `AWSPENDING`**. The app re-read the old value, and my 30s re-read limit then locked one process out until 05:43:47.
- **Fix 2 (release 2.5):** on 1045, try `AWSCURRENT` and then `AWSPENDING`, never retry the password that just failed, cache the boto3 client, and allow a re-read every 2s instead of every 30s. Unit tests cover all three paths (`test_access_denied_*`).
- **Run 4:** RDS reset the credentials at **05:55:24.8**, and the probe saw **nothing** around it. The app logged `DB password re-read from Secrets Manager after access denied` and carried on. The only errors (12 requests, 05:55:35 to :37, codes 0/502) lined up exactly with my script killing queries mid-flight. That's an artifact of the test, not of the rotation.

**Takeaway:** "the task pulls it at runtime" isn't enough on its own. Runtime means **task start**. With managed rotation the app also has to handle the password changing underneath it. The other ways to handle it: restart tasks on the rotation event (an EventBridge rule on `RotationSucceeded` calling `UpdateService --force-new-deployment` through a small Lambda), or use **RDS IAM authentication** (a short-lived token per connection, no password at all).

## Trade-offs and what I'd change

- **The app connects as the master user.** The biggest remaining gap. Next step: a `propertylite_ro` user with `SELECT` on `rets_property` only, and its own secret with a rotation Lambda.
- **The task role can read the secret**, so the running container can see the password if compromised. That was already true through its own env var (`DB_PASSWORD`), so the change adds no new exposure. With IAM DB auth neither would be needed.
- **Cost:** $0.40/month for the secret plus $0.05 per 10,000 API calls. ECS reads it once per task start, and the app only on "access denied".
- **Secrets Manager vs SSM Parameter Store:** Parameter Store `SecureString` is free, but it has no built-in rotation and no RDS integration. Managed rotation is why I picked Secrets Manager.
