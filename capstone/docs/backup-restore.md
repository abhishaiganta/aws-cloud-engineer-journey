# Depth item 3: backup and restore drill

**Goal (handbook):** take an RDS snapshot, deliberately delete a row, actually restore from the snapshot, confirm the data is back, and record the real elapsed time.

**Result (2026-12-15):** I did it twice, once from a **manual snapshot** and once with **point-in-time restore (PITR)**. Both times the deleted listing went from 404 back to 200 through the live API. The whole drill is one script: [`scripts/restore-drill.sh`](../scripts/restore-drill.sh). Logs: `evidence/restore-drill-*.log`.

| | Snapshot drill | PITR drill |
|---|---|---|
| Row "lost" | `R100001` | `R100002` |
| Backup taken / restore point | manual snapshot, **183s** to create | 1 second before the delete, from automated backups + transaction logs |
| Restore to a new instance | **307s (5m07s)** | **576s (9m36s)**, plus 171s waiting for `LatestRestorableTime` to pass the target |
| Incident → API 200 again | **347s (5m47s)** | **792s (13m12s)** |
| Data loss for that row (RPO) | 0 (snapshot finished 2 seconds before the delete) | 0 (restored to 1s before) |
| Cleanup | restored instance deleted (no final snapshot, no retained backups), drill snapshot deleted | same |

## Snapshot drill, step by step (UTC)

| Time | Step | Elapsed |
|---|---|---|
| 05:59:55 | `GET /properties/R100001` → **200**. Table has 55,212 rows | |
| 06:00:06 | `create-db-snapshot propertylite-drill-20261215T055948Z` | |
| 06:03:08 | snapshot **available** | 3m02s |
| **06:03:10** | **Incident:** `DELETE FROM rets_property WHERE L_ListingID='R100001'` (1 row) | t = 0 |
| 06:03:23 | `GET /properties/R100001` → **404** `{"error":"not found"}` | +13s |
| 06:03:29 | `restore-db-instance-from-db-snapshot` → `propertylite-db-restored` (same subnet group, same db-sg, db.t4g.micro, private, single-AZ, backups off) | +19s |
| 06:08:33 | restored instance **available** | +5m23s (restore itself 5m07s) |
| 06:08:33 | on the restored copy: `R100001` is there with all its columns (values masked in the log: licensed data) | |
| 06:08:55 | that one row copied back into prod (`mysqldump --where` from the restored instance, piped into prod: 1,934 bytes) | +5m45s |
| **06:08:57** | `GET /properties/R100001` → **200** | **+5m47s** |
| 06:08:59 to 06:10:32 | restored instance deleted (`--skip-final-snapshot --delete-automated-backups`), drill snapshot deleted | |

Every DB command runs through the SSM bastion (`scripts/db.sh`): no SSH, no open port, and the password never leaves the instance.

## PITR drill (UTC)

| Time | Step | Elapsed |
|---|---|---|
| 06:11:14 | `GET /properties/R100002` → **200** | |
| **06:11:27** | **Incident:** `DELETE ... WHERE L_ListingID='R100002'` | t = 0 |
| 06:11:39 | `GET /properties/R100002` → **404** | +12s |
| 06:11:43 | restore target = **06:11:26** (1s before the delete). `LatestRestorableTime` was still behind it | |
| 06:14:34 | `LatestRestorableTime` = 06:13:58, past the target (waited **171s**) | +3m07s |
| 06:14:37 | `restore-db-instance-to-point-in-time --restore-time 2026-12-15T06:11:26Z` | |
| 06:24:13 | restored instance **available** (**9m36s**) | +12m46s |
| 06:24:13 | on the restored copy: `R100002` is there | |
| 06:24:37 | row copied back into prod | +13m10s |
| **06:24:39** | `GET /properties/R100002` → **200** | **+13m12s** |
| 06:24:40 to 06:26:12 | restored instance deleted | |

PITR took almost twice as long as the snapshot restore. It restores the most recent automated snapshot and then replays the transaction logs up to the chosen second. It also ran while the DR drill was hammering the same account, which may have added a little. The upside: **no manual snapshot needed**, and it can go back to any second in the retention window, which is what you want when you only notice the mistake afterwards. A manual snapshot only helps if you happened to take one right before.

## Why I copied one row back instead of repointing the app

RDS **always restores into a new instance**. The original stays as it is. That leaves two ways back:

| | Copy the lost rows back (what I did) | Repoint the app at the restored instance |
|---|---|---|
| How | `mysqldump --where=...` from restored → prod | change `DB_HOST` (Terraform var / task def), redeploy, then rename instances |
| Writes made after the snapshot | **kept** | **lost** (everything since the snapshot) |
| Time | ~20s once the restore is up | redeploy ~4 to 5 min, plus DNS/endpoint changes |
| Good for | "someone deleted or changed some rows" | "the whole database is corrupt or gone" |

PropertyLite is read-only from the API's point of view, so no data was lost either way. But for an app that takes writes, copying rows back is the safer default for a partial loss.

## What this tells me about RTO and RPO for the data tier

- **Restore time on this setup is about 5 minutes** for a 20 GB gp3 db.t4g.micro holding a 55,212-row table (132 MB data + 12 MB indexes). AWS's own guidance is to expect longer for bigger databases, because restored volumes load lazily from S3 (the first reads are slow).
- **RPO with automated backups:** PITR can restore to any second up to `LatestRestorableTime`, which lags real time by **up to ~5 minutes** (transaction logs are shipped to S3 every 5 minutes). So if the whole instance were lost, the worst case is about 5 minutes of writes.
- **Backup retention is 1 day**, kept short on purpose because the environment is destroyed after every session and longer retention only adds backup storage. In a real account I would set 7 to 14 days, so a mistake found on Monday that happened on Friday can still be undone.
- Snapshots of the original survive deleting the instance only if they're **manual**. Automated backups are deleted with the instance because I set `delete_automated_backups = true` (on purpose: retained automated backups kept billing after Week 4).

## Seed snapshot = fast rebuilds

The one-time data load ended with a manual snapshot, `propertylite-seed`. `terraform apply -var db_snapshot_identifier=propertylite-seed` builds the DB straight from it, so a full teardown and rebuild doesn't need the dump file or the bastion. It costs about $0.095/GB-month for the snapshot's size (a few cents a month here).

## Run it yourself

```bash
cd capstone/infra && terraform apply -var enable_bastion=true   # the drill needs the bastion
../scripts/restore-drill.sh                         # snapshot path, row R100001
MODE=pitr ROW=R100002 ../scripts/restore-drill.sh   # point-in-time path
KEEP_RESTORED=yes ../scripts/restore-drill.sh       # keep the restored instance (for the video)
```
