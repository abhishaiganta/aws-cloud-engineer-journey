# Capstone walkthrough: 10-minute video script

The handbook asks for a 10-minute recording that walks through the architecture, demos **two depth items live** and shows **a real deploy end to end**. My two live depth items are **blue/green** (it's the deploy) and **backup/restore**. I also show the **secrets** proof live, since it takes 30 seconds, and give the **DR** drill's measured numbers.

How to read this: **DO** is what I type or click, **SHOW** is what should be on screen, and **SAY** is what I say. I don't have to read the SAY lines word for word. They're there so I never go blank, and every number in them is a real measured number from `docs/`.

The deploy takes about 4 minutes 45 seconds from push to cutover (measured: tests 20s, build 15s, green becoming healthy about 3m40s, then smoke, cutover and prod smoke in about 20s). So I **push early, at 2:15**, and do the Terraform tour and the secrets proof while green is coming up. By the time I come back to Actions, it's at the smoke test.

Record with **OBS Studio** (free): one Display Capture scene, mic on, 1920x1080, 30 fps, MP4. Upload as **unlisted** on YouTube, then paste the link in `capstone/README.md` and the top-level `README.md`.

---

## Pre-flight (start about 60 minutes before recording)

### 1. Build the stack (about 12 minutes; Claude can run this for me)
```bash
cd ~/aws-cloud-engineer-journey/capstone/infra
terraform apply -var db_snapshot_identifier=propertylite-seed -var enable_bastion=true
```
The DB comes back from the `propertylite-seed` snapshot, so no data load is needed. The bastion is on because the restore demo runs SQL through it. Prod comes up on the image tagged `:latest`, which is **version 2.5**.

### 2. Confirm the alert email
A rebuild recreates the SNS subscription. Open the "AWS Notification - Subscription Confirmation" email for `training-alerts` and click **Confirm subscription**. Without this, no alarm email arrives.

### 3. Check it's healthy
```bash
cd ~/aws-cloud-engineer-journey
capstone/scripts/smoke-test.sh $(capstone/scripts/demo.sh url)
capstone/scripts/demo.sh colors
```
Expect the smoke test to PASS and `prod :80 /health` to say `2.5`. Write down which color is live, because that tells me which color the deploy will go to.

### 4. Pre-run the restore (about 15 minutes, start 45 minutes before)
A restore takes 5 to 13 minutes, which is too long to wait through on camera.
```bash
KEEP_RESTORED=yes capstone/scripts/restore-drill.sh
```
This runs the whole drill once (snapshot, delete R100001, restore into a **new** instance `propertylite-db-restored`, copy the row back) and **keeps** the restored instance. On camera I delete the row again and copy it back from that instance. Check that it ends with `API after recovery: HTTP 200` and note the newest `docs/evidence/restore-drill-snapshot-*.log`.

### 5. Fire the CPU alarm (start 20 minutes before)
```bash
python3 capstone/scripts/load.py $(capstone/scripts/demo.sh url)/properties --concurrency 60 --duration 420
```
Wait for the **ALARM** email, then for **OK** about 5 minutes after the load stops. Now the alarm's history and my inbox show a real cycle.

### 6. Prepare the release (don't commit yet)
In VS Code, change `propertylite/app.py` line 19 to `VERSION = "2.6"` and save. Leave it uncommitted.

### 7. Screen hygiene
- [ ] Close every unrelated window. Terminal opacity at 100% (a translucent terminal leaked other apps in an earlier screenshot). Windows Focus Assist on, phone silent.
- [ ] Terminal font 18 or bigger, dark theme, short prompt: `PS1='\W $ '`
- [ ] Never on screen: `terraform.tfvars`, `aws sts get-caller-identity`, the console's account menu (top right), any secret value. `demo.sh` masks the account ID for me.
- [ ] In Actions, don't expand the **Build and push** or **Assume AWS role** steps. Their logs show the registry address, which includes the account ID.
- [ ] In the RDS console, stay on the **Databases** list. The Configuration tab shows ARNs.
- [ ] In Gmail, search `training-alerts` first so only the alarm emails show.
- [ ] Browser zoom 125%.

### 8. What's open when I hit record
**Windows Terminal, 3 panes**, all at the repo root, with `export ALB=$(capstone/scripts/demo.sh url)` run in each:
1. **Main** (big, left)
2. **Probe** (top right): typed but not run yet: `python3 capstone/scripts/probe.py $ALB/health --rate 5 --duration 0`
3. **Spare** (bottom right)

**VS Code** with the repo open: `capstone/docs/architecture.png` in one tab, the edited `propertylite/app.py` in another.

**Browser tabs, in this order:**
1. GitHub, repo **Actions** tab
2. GitHub Actions run **"release 2.2 (deliberately broken...)"** (the red one)
3. CloudWatch, **Dashboards**, `training-dashboard`, time range 1h
4. CloudWatch, **Alarms**, `high-cpu-property-api`, History tab
5. RDS, **Databases** list
6. Gmail, searched for `training-alerts`

---

## Run of show

### 0:00 to 0:40 Intro
**DO** (main pane):
```bash
capstone/scripts/demo.sh listing R100001
capstone/scripts/demo.sh city Fresno
```
**SHOW:** HTTP 200 with the ID, city and status, then the Fresno count.

**SAY:**
> "Hi, I'm Abhishai, and this is my capstone for the IDX Exchange AWS Cloud Engineer internship. The app is PropertyLite. It's a small Flask API that serves about 55,000 property listings. The data is real IDX data, but I stripped out the personal info first. In week zero it was a script on my laptop reading a CSV. Now it runs in two availability zones behind a load balancer, reads from a managed database, deploys through a pipeline with zero downtime, and emails me when something breaks. All of it is built with Terraform. I didn't click anything into existence. Let me show you how it fits together."

### 0:40 to 2:15 Architecture
**DO:** switch to VS Code, `architecture.png` full screen. Trace a request with the mouse as I talk.

**SAY:**
> "A request comes in at the top, from a user, to the Application Load Balancer in the public subnets. The load balancer has two listeners. Port 80 is production, and it points at either the blue or the green target group. Port 8080 is a test door that points at the other color, so I can test a new version before any real user sees it."

> "The containers run on ECS Fargate in private subnets, across us-east-1a and 1b. They have no public IPs, and their security group only accepts traffic from the load balancer. They pull images from ECR through this NAT gateway. There's only one NAT, in AZ a, and that's a single point of failure I come back to in the DR drill."

> "The database is RDS MySQL 8.4, down here in isolated subnets with no route to the internet at all. Only the app and the bastion can reach port 3306. It has automated backups and point-in-time restore. The bastion has no SSH. I reach it through Systems Manager."

> "The database password never appears in my code, in Terraform or in the image. RDS keeps it in Secrets Manager, and ECS injects it when a task starts. Logs and metrics go to CloudWatch, and six alarms email me through SNS."

> "And up here is how code gets in. GitHub Actions assumes an AWS role over OIDC, so there are no stored access keys anywhere. That pipeline is the only way code reaches production. So let's use it."

### 2:15 to 2:45 Start the live deploy (depth item 1: blue/green)
**DO:**
1. Probe pane: press Enter on `probe.py`. It starts printing nothing, which means every request is a 200.
2. Main pane:
```bash
git diff
git commit -am "release 2.6" && git push
```
3. Browser tab 1, Actions: click the new run.

**SAY:**
> "This window on the right hits production five times a second. It only prints something if a request fails or the version changes. Right now prod is on 2.5. I'm bumping the version to 2.6 and pushing to main. That's the whole release process from my side."

> "First the tests run. If one fails, nothing gets built. Then it builds the image, tags it with the commit hash and pushes it to ECR. Then it asks the load balancer which color is live. Prod is on [blue/green], so the new version goes to [the other one]. Starting those tasks and waiting for them to pass health checks takes about three and a half minutes, so while that happens, here's the Terraform."

### 2:45 to 4:45 Terraform tour and secrets (while green comes up)
**DO:** VS Code, open the `capstone/` folder tree.

**SAY:**
> "There are two Terraform roots. Bootstrap is the stuff that stays up and costs almost nothing: the state bucket, the ECR repo, the GitHub OIDC role and a five-dollar budget alert. I'd clicked that OIDC role together by hand in week 10, so instead of recreating it, I imported it into Terraform. Infra is everything that costs money by the hour, and I destroy it at the end of every session."

**DO:** open `capstone/infra/backend.tf`.
> "State lives in S3, versioned and encrypted, and it uses S3's native locking, so two applies can't run at the same time."

**DO:** main pane:
```bash
capstone/scripts/demo.sh plan
```
**SHOW:** `No changes. Your infrastructure matches the configuration.`
> "And the plan shows no changes, so what's running matches the code exactly. I've timed a full teardown at about 7 minutes, and a rebuild from nothing to a passing smoke test at 11 minutes 50."

**DO:** open `capstone/infra/ecs.tf`, scroll to `secrets = [`.
> "This is the secrets depth item. The only mention of the password in all my code is this line, and it's a pointer to the secret, not the value."

**DO:** main pane:
```bash
capstone/scripts/demo.sh secrets
```
**SHOW:** the environment names (no password), the `DB_PASSWORD` valueFrom, then the policy with one action on one resource.
> "Here's the live task definition. The normal environment variables are the host, port, database name and user. The password only shows up under secrets, as a reference. And the execution role can call exactly one action, GetSecretValue, on exactly one secret."

> "RDS rotates that password every seven days, and when I tested it, it found a real bug. The old version of my app returned errors for almost three minutes after a rotation, because ECS only injects the secret when a task starts. So now the app re-reads the secret if the database rejects its password, and it also tries the pending version in the middle of a rotation. On the last test run, rotation caused zero errors."

*If green still isn't healthy, fill with:* ECS console, `training-cluster`, the idle service's **Events** tab. "You can see the new tasks registering with the target group."

### 4:45 to 6:00 Cutover
**DO:** browser, back to the Actions run.

**SAY** (point at each step as it goes green):
> "Green's healthy now. This step smoke-tests it through port 8080, the test door. It checks the health endpoint reports the new commit, and it pulls a real listing from the database. No real user has touched it yet. It passed, so now it flips port 80 over to green. Here's the timestamp of the cutover. Then it smoke-tests production, and it drops the old color to one task as a warm standby."

**DO:** probe pane: point at the line `now answering: 2.6/<sha>`. Press **Ctrl-C**.
**SHOW:** the summary, `non-200    0 (0.00%)`.
> "There's the moment prod switched to 2.6, and zero failed requests the whole way through."

**DO:** browser tab 2, the red **release 2.2** run. Click the failed smoke step.
> "And this is what happens when a release is bad. On purpose, I shipped a version with the wrong table name. The smoke test on 8080 failed, the pipeline stopped there, and port 80 never moved. My probe saw zero errors during that run too. If a problem turns up later, rollback.sh flips port 80 back to the warm standby in about 10 seconds. I tested that both ways with zero errors."

### 6:00 to 7:45 Backup and restore drill (depth item 2)
**DO:** spare pane:
```bash
capstone/scripts/db.sh "DELETE FROM rets_property WHERE L_ListingID='R100001'"
capstone/scripts/demo.sh status R100001
```
**SHOW:** `HTTP 404`.

**SAY:**
> "Now I'm going to lose some data on purpose. I just deleted listing R100001 from the production database, and the API returns 404. It's gone."

**DO:** browser tab 5, RDS Databases list. Point at `propertylite-db-restored`, status **Available**.
> "To recover, I restore from a backup. RDS always restores into a brand-new instance. It never overwrites the existing one. That takes five to thirteen minutes, so I ran it before I started recording. Here it is, restored from a snapshot I took before the delete."

**DO:** VS Code, open `capstone/docs/evidence/restore-drill-snapshot-20261217T040259Z.log` (the pre-run from today).
> "This is the log from that run, with a timestamp on every step. The snapshot took about 3 minutes, the restore about 5 and a half, and it was 6 minutes 19 seconds from the delete to the API serving the row again. My first measured run was 5 minutes 47, and a point-in-time restore took 13 minutes 12."

**DO:** spare pane:
```bash
capstone/scripts/copy-row-back.sh R100001
```
**SHOW:** `rows in dump: 1`, a checksum, `API: 200`.
> "Now I copy just that one row from the restored copy back into prod. The checksum proves it's the same row, and the API's back to 200. I didn't point the app at the restored database instead, because that would throw away every write made after the snapshot. Copying one row back is the surgical fix."

**DO (off-camera between sentences, or after recording):** nothing. Claude deletes `propertylite-db-restored` after the recording.

### 7:45 to 8:45 Observability
**DO:** browser tab 3, the dashboard.

**SAY:**
> "This is the CloudWatch dashboard, all of it defined in Terraform. CPU and memory for blue and green, so you can actually see the deploy as one color taking over from the other. Request count and 5xx errors from the load balancer, p95 latency, healthy hosts per color, and the database's CPU, connections and free storage."

**DO:** tab 4, alarm history.
> "The CPU alarm watches the max of blue and green, so it always follows whichever one is live. Before recording, I loaded prod hard enough to push CPU past 70 percent. The alarm went into ALARM, and auto scaling added tasks."

**DO:** tab 6, Gmail. Open the ALARM email, then the OK email.
> "And here are the emails: ALARM, and then OK once the load stopped."

### 8:45 to 9:30 DR results
**DO:** VS Code, open `capstone/docs/dr-runbook.md`, top table.

**SAY:**
> "For disaster recovery, I simulated losing availability zone a while my probe kept running. First I killed every task in AZ a. ECS replaced them, and we were back to full capacity in 77 seconds with one failed request. Then I cut AZ a off the network completely with a deny-all network ACL. The load balancer stopped sending it traffic after 23 seconds, and we were back to full capacity in AZ b after 261 seconds."

> "The honest part is the database. It's single-AZ, so losing AZ a for real takes the data tier down. Recovery is a point-in-time restore, about 13 minutes, and I could lose up to 5 minutes of writes. The fix is Multi-AZ RDS, about 12 dollars more a month, and that's the first thing I'd add."

### 9:30 to 10:00 Teardown and what's next
**DO:** main pane:
```bash
cd capstone/infra && terraform destroy
```
Type `yes`. Let it start, then stop recording.

**SAY:**
> "Everything that costs money gets destroyed at the end of every session. Only the state bucket, ECR and the GitHub role stay. Next, I'd add HTTPS with ACM and a WAF on the load balancer, Multi-AZ RDS, VPC endpoints so I don't need the NAT, a read-only database user for the app, and Fargate Spot for the standby color. Thanks for watching."

---

## If something breaks on camera
- **The pipeline is slow at "Deploy new image to the idle color":** open the ECS console, then the idle service's **Events** tab, and narrate what it's doing. That's real operations work. Keep talking about the Terraform.
- **The smoke test fails:** that's the safety net working. Port 80 didn't move. Show the probe still at 0 errors and say so.
- **No alarm email:** the subscription wasn't confirmed. Show the alarm's History tab instead.
- **`copy-row-back.sh` fails:** the restored instance isn't Available yet. Show the restore log from pre-flight and the RDS console instead.
- **I stumble on a line:** pause, then say the sentence again. I'll trim it in Clipchamp.

## After recording
1. Tell Claude it's done. Claude deletes `propertylite-db-restored` and the drill snapshot, finishes `terraform destroy`, and runs `capstone/scripts/audit.sh`.
2. Upload the video as unlisted and add the link to both READMEs.
