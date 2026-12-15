# Capstone walkthrough: 10-minute video script

The handbook asks for a 10-minute recording that narrates the architecture, demos **two depth items live** and shows **a real deploy end to end**. My two live depth items are **blue/green** (it is the deploy) and **backup/restore**. Secrets and DR are covered with their measured numbers.

Record with **OBS Studio** (free, Windows): one scene with the browser and Windows Terminal side by side, mic on, 1080p, 30 fps, MP4. Clipchamp works for trimming and the time-lapse. Upload as **unlisted** on YouTube (or Loom), then paste the link in `capstone/README.md` and the top-level `README.md`.

---

## Pre-flight (start 45 minutes before recording)

**Infra**
- [ ] `cd capstone/infra && terraform apply -var db_snapshot_identifier=propertylite-seed -var enable_bastion=true` (the bastion is needed for the restore demo)
- [ ] Confirm the new SNS subscription email (every rebuild recreates it)
- [ ] `capstone/scripts/smoke-test.sh http://$(terraform output -raw alb_dns_name)` passes
- [ ] Prod is on a known color and version: `curl -s http://$ALB/health`
- [ ] Open the GitHub Actions tab on the last green run, so the viewer sees what a run looks like before the live one
- [ ] **Restore pre-run.** A restore takes ~10 to 20 minutes, too long to wait on camera. 30 minutes before recording, run `KEEP_RESTORED=yes capstone/scripts/restore-drill.sh` once, and keep `propertylite-db-restored` and its log. On camera I show the log and the restored instance, then delete a row live and copy it back from the restored copy (Act 5). That last part takes about 30 seconds.
- [ ] Fire an alarm 10 minutes before so the dashboard shows a real ALARM: `python3 capstone/scripts/load.py http://$ALB/properties --concurrency 60 --duration 420`, then let it return to OK
- [ ] Prepare the version bump in the editor (`VERSION = "2.1"` in `propertylite/app.py`) but don't commit it yet

**Screen hygiene**
- [ ] Close every unrelated window. A translucent terminal leaked other apps in an earlier screenshot, so set the terminal opacity to 100%
- [ ] Terminal font size 18+, dark theme, short prompt: `PS1='\W $ '`
- [ ] Hide the account ID: in the console, collapse the account menu and don't open it. Never `cat terraform.tfvars`, never print a secret value, never run `aws sts get-caller-identity` on camera
- [ ] Browser zoom at 125%. Bookmarks: Actions tab, CloudWatch dashboard `training-dashboard`, ECS cluster `training-cluster`, RDS databases, Secrets Manager
- [ ] Notifications off (Windows Focus Assist), phone silent

**Terminals** (Windows Terminal, three panes)
1. **Main:** repo root, `export ALB=<dns>`
2. **Probe:** ready to start `python3 capstone/scripts/probe.py http://$ALB/health --rate 5 --duration 0`
3. **Spare:** for the restore commands

---

## Run of show

### 0:00 to 0:45 Intro
> "This is PropertyLite, a small Flask API over 55,000 real, sanitized property listings from IDX Exchange data. Over twelve weeks I took it from a script on my laptop to what I'd call production: a load-balanced container service in two availability zones, a managed database, a pipeline that is the only way code reaches prod, monitoring that pages me, and recovery steps I've actually measured. Everything you'll see is built by Terraform. I don't click anything into existence."

Show: `curl -s http://$ALB/properties/R100001 | jq` and `curl -s "http://$ALB/properties?city=Fresno" | jq length`.

### 0:45 to 2:30 Architecture
Show `capstone/docs/architecture.png` full screen. Trace one request with the mouse:
- "The request comes into the **ALB** in the public subnets. Port 80 is prod and points at either the **blue** or the **green** target group. Port 8080 is a test door to the other color."
- "Tasks run on **ECS Fargate** in private subnets across **us-east-1a and 1b**, with no public IPs. The only way in is from the ALB's security group."
- "They pull images from **ECR** through a single **NAT gateway**. That's a known single point of failure for egress, which I tested in the DR drill."
- "The DB password is never in code or in the task definition. **Secrets Manager** holds it, and ECS injects it when the task starts."
- "Data lives in **RDS MySQL 8.4** in isolated subnets with no internet route, with automated backups and point-in-time restore."
- "CloudWatch collects logs and metrics, and alarms go to **SNS** and then my email."
- "Top left is the delivery path: **GitHub Actions** assumes an AWS role over **OIDC**, so there are no stored keys."

### 2:30 to 3:30 Terraform tour
In VS Code, show `capstone/` tree:
- "Two roots. **bootstrap** is applied once: state bucket, ECR, the GitHub OIDC role, which I **imported** because I clicked it in Week 10, and a budget. **infra** is everything with an hourly cost. I destroy it after every session."
- Open `backend.tf`: "Remote state in S3, versioned and encrypted, with S3-native locking."
- Open `ecs.tf` at `secrets = [...]`: "This is the only place the password is referenced: a pointer, not a value."
- Run `terraform plan` in `capstone/infra`: "No changes, so what's running matches the code exactly." (The ignore_changes on the listener and services is why a deploy doesn't show up as drift.)
- Mention: "A full destroy takes about 7 minutes, and a rebuild from nothing to a passing smoke test took 11 minutes 50 seconds. The database restore is most of that."

### 3:30 to 5:30 Live deploy with blue/green (depth item 1)
1. Start the **probe** pane: `python3 capstone/scripts/probe.py http://$ALB/health --rate 5 --duration 0`. "This hits prod five times a second and prints any failure and every version change."
2. Main pane: `git diff` shows `VERSION = "2.1"`. Then `git commit -am "release 2.1" && git push`.
3. Browser, Actions tab: open the run. Narrate the steps as they go green: **test**, then **build and push :sha**, then **find live and idle**. "Prod is on blue, so green gets the new build." Then **deploy to idle**, "waiting for green tasks to pass ALB health checks", then **smoke test through :8080**, "real traffic hasn't touched it yet", then **cutover** (point at the timestamp), then **prod smoke**, then **old color to 1-task standby**.
4. Back to the probe: the line `now answering: 2.1/<sha>`. Press Ctrl-C and point at **non-200: 0**.
5. "If the smoke test on 8080 had failed, prod would never have moved. I tested exactly that with a broken build. It's in the write-up: prod stayed on the old version the whole time. And `rollback.sh` flips back in about a second because the old color is still warm."
6. Optional if ahead of time: `capstone/scripts/rollback.sh --yes`.

### 5:30 to 7:30 Backup and restore drill (depth item 2)
1. "Now I'll lose data on purpose." Spare pane:
   `capstone/scripts/db.sh "DELETE FROM rets_property WHERE L_ListingID='R100001'"`
2. `curl -s -w ' %{http_code}\n' http://$ALB/properties/R100001`, which shows **404**. "That listing is gone from prod."
3. "Recovery means restoring from a snapshot, and RDS always restores into a **new** instance. That took about 5 minutes when I measured it, so I ran it before recording." Show the RDS console with `propertylite-db-restored` **Available**, and the drill log with its timestamps (`docs/evidence/restore-drill-*.log`).
4. Copy the row back from the restored instance (from the restore-drill script, the copy step):
   `capstone/scripts/copy-row-back.sh R100001` (reads the row from `propertylite-db-restored`, writes it into prod, prints a checksum and the API status).
5. `curl` the row again and get **200**. "Back. Measured end to end it was 5 minutes 47 seconds from the incident to the API serving the row again, with an RPO of zero for this row because the snapshot was taken just before."
6. "I copied one row back instead of pointing the app at the restored database, because repointing would throw away every write made after the snapshot."

### 7:30 to 8:30 Observability
- CloudWatch dashboard `training-dashboard`: CPU for blue vs green (the deploy is visible as the color swap), ALB requests and 5xx, p95 latency, healthy hosts per color, RDS CPU and connections.
- Alarms: `high-cpu-property-api` in its ALARM history from the load test. "It watches MAX(blue, green), so it follows whichever color is live."
- Gmail: the ALARM email and the OK email.

### 8:30 to 9:30 Secrets and DR, with numbers
- Secrets: show the task definition JSON in the ECS console. "`DB_PASSWORD` is a `valueFrom` ARN, not a value. The execution role can read exactly one secret." Rotation result: "RDS rotates this password every 7 days. My first test showed the app would return errors for almost 3 minutes after each rotation, because ECS only injects the secret at task start. I fixed the app to re-read the secret, including the pending version mid-rotation, and the last run had zero errors."
- DR: "I killed every task in AZ a: back to full capacity in 77 seconds with one failed request. Then I cut AZ a off the network with a deny-all NACL: the ALB stopped sending traffic there in 23 seconds, and after evacuating to AZ b we were at full capacity in 261 seconds. The honest part: the database is single-AZ, so a real AZ a outage takes the data tier down. RPO is about 5 minutes with point-in-time restore, and the fix is Multi-AZ RDS for about $12 more a month."

### 9:30 to 10:00 Teardown and next steps
- `terraform destroy` in `capstone/infra` (let it run). Then `capstone/scripts/audit.sh` shows only the bootstrap survivors.
- "What I'd do next: HTTPS with ACM and WAF on the ALB, Multi-AZ RDS, VPC endpoints instead of NAT, a read-only DB user for the app, and Fargate Spot for the standby color."
- "Thanks for watching."

---

## If something breaks on camera
- **Pipeline stuck on wait services-stable:** open ECS, then the service's Events tab, and narrate it. That's real operations. Fall back to the last green run's summary.
- **Smoke test fails:** that is the demo. Prod didn't move. Show the probe still at 0 errors.
- **SNS email not there:** show `aws cloudwatch describe-alarm-history --alarm-name high-cpu-property-api` instead.
- **Restore instance not ready:** use the pre-recorded log and the RDS console events.
