# Capstone video: simple show-and-talk (about 6 to 8 minutes)

Nothing is live in this video. I scroll through my GitHub repo in the browser and talk about what I built. Everything I mention was really run and measured, and the proof is in the repo.

**What I need:** a browser and a screen recorder. That's it. No terminal, no AWS console.

**DO** = what I click. **SAY** = what I say. I don't have to read the SAY lines word for word. I can say it my own way and add more if I want. Every number in them is real.

---

## Before I hit record (5 minutes)

1. Open these 6 tabs in this order (I'm logged into GitHub):
   1. Capstone page: https://github.com/abhishaiganta/aws-cloud-engineer-journey/tree/main/capstone
   2. Pipeline file: https://github.com/abhishaiganta/aws-cloud-engineer-journey/blob/main/.github/workflows/deploy.yml
   3. The good deploy (2.1): https://github.com/abhishaiganta/aws-cloud-engineer-journey/actions/runs/49465615423
   4. The bad deploy that got blocked (2.2): https://github.com/abhishaiganta/aws-cloud-engineer-journey/actions/runs/49466357950
   5. Where the password lives: https://github.com/abhishaiganta/aws-cloud-engineer-journey/blob/main/capstone/infra/ecs.tf
   6. DR runbook: https://github.com/abhishaiganta/aws-cloud-engineer-journey/blob/main/capstone/docs/dr-runbook.md
2. Browser zoom to 125% (Ctrl and +).
3. Close every other window. Turn on Focus Assist so no notifications pop up.
4. Recorder: **Clipchamp** (already on Windows) → Record → Screen and camera (camera optional), or **OBS Studio**. Pick the browser window and turn the mic on.

---

## 1. Intro (30 seconds)
**DO:** Tab 1, top of the capstone page.

**SAY:**
> "Hi, I'm Abhishai. This is my capstone for the IDX Exchange AWS Cloud Engineer internship. The app is called PropertyLite. It's a small API that serves about 55,000 real property listings. In week zero it was a Flask script on my laptop reading a CSV file. For the capstone, I took everything I learned over the twelve weeks and turned it into one production setup on AWS. Everything is built with Terraform, so I can tear it all down and rebuild it from code."

## 2. Architecture (1.5 minutes)
**DO:** Scroll down a little to the diagram. Move the mouse along it as you talk.

**SAY:**
> "Here's how it works. A request comes in from a user at the top and hits the load balancer. The load balancer has two ports. Port 80 is production. Port 8080 is a test door, so I can check a new version before real users see it."

> "The app runs as containers on ECS Fargate, in two availability zones, so if one zone goes down the other one keeps serving. There are two copies of the app, blue and green. Only one is live at a time, and that's how I deploy with zero downtime."

> "The containers are in private subnets with no public IPs. Only the load balancer can talk to them. The data is in an RDS MySQL database, down here, in subnets with no internet access at all. It has automatic backups."

> "The database password isn't in my code or anywhere in GitHub. It lives in Secrets Manager, and AWS hands it to the app when it starts. Logs and metrics go to CloudWatch, and if something goes wrong, an alarm emails me."

> "Up top is GitHub Actions. That's the only way code gets into production."

## 3. Results (1 minute)
**DO:** Scroll down to the **Results at a glance** table. Point at the rows as you go.

**SAY:**
> "The handbook asked for two depth items. I did all four, and I measured each one. This table is the summary."

> "For blue/green deploys, I sent over 3,000 requests during a release, and zero failed. For backup and restore, I deleted a listing on purpose and got it back from a snapshot in under 6 minutes. For disaster recovery, I killed a whole availability zone's worth of containers and the app was back to full strength in 77 seconds. And I can destroy the whole thing and rebuild it from scratch in about 12 minutes."

## 4. The pipeline (1.5 minutes)
**DO:** Tab 2, `deploy.yml`. Scroll slowly through it.

**SAY:**
> "This is the pipeline. When I push code, it runs the tests first. If they pass, it builds a container image and figures out which color is live right now. Say blue is live. Then it deploys the new version to green, the idle one, and tests green through the test port, 8080. Only if that passes does it switch production over to green. Then it tests production again, and if that fails, it switches back on its own."

**DO:** Tab 3, the green 2.1 run.
> "Here's a real deploy. Every step passed, and the whole thing took under 5 minutes."

**DO:** Tab 4, the red 2.2 run. Click the red step.
> "And this is my favorite one. I shipped a broken version on purpose. It had the wrong table name. The unit tests passed and the health checks passed, but the smoke test on port 8080 caught it. The pipeline stopped right there, and production never changed. Users never saw the bad version."

## 5. Secrets (30 seconds)
**DO:** Tab 5, `ecs.tf`. Press Ctrl+F, search `DB_PASSWORD`.

**SAY:**
> "This line is the only place the password shows up in my code, and it's not the password. It's a pointer to the secret in Secrets Manager. The app's role can only read that one secret. RDS also changes the password every seven days. When I tested that, I found my app broke for almost 3 minutes after each change, so I fixed it to re-read the password, and the last test had zero errors."

## 6. Monitoring and cost (1 minute)
**DO:** Tab 1, scroll to **Screenshots**.

**SAY:**
> "This is my CloudWatch dashboard during a load test. You can see the CPU spike, and auto scaling adding containers, from 2 to 4. This next graph is the CPU alarm. It went into ALARM when CPU passed 70 percent and sent me an email, then went back to OK when the load stopped."

> "And this is cost by service. The biggest costs are the NAT gateway, the containers and the database. All of them charge for every hour they're up, so I tear everything down at the end of each session. When it's down, it costs about 10 cents a month."

## 7. Disaster recovery (45 seconds)
**DO:** Tab 6, the table at the top of the DR runbook.

**SAY:**
> "For disaster recovery, I tested losing a whole availability zone. When I cut off its network, the load balancer noticed in 23 seconds and moved all the traffic to the other zone. The weak spot is the database. It's only in one zone to save money, so if that zone really went down, I'd restore from backup and could lose up to 5 minutes of data. The fix is Multi-AZ RDS, which is about 12 dollars more a month, and I wrote that down as the next step."

## 8. Wrap up (30 seconds)
**DO:** Tab 1, scroll back to the top.

**SAY:**
> "So, to sum up: it's all in Terraform, deploys don't cause downtime, bad releases get blocked, the password is never in my code, and I've actually tested the backups and the failover. If I kept going, I'd add HTTPS, Multi-AZ for the database, and a read-only database user for the app. Thanks for watching."

---

## After recording
1. Trim the start and end in Clipchamp. If I messed up a line, cut it out.
2. Upload to YouTube as **Unlisted** (or Google Drive with "anyone with the link").
3. Send the link to Claude to add to both READMEs, or paste it in myself where it says _link goes here after recording_.
