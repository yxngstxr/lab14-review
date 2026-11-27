# Lab Work 14 — High Availability, Security and Cost Optimization

**Student:** Boranbai Zangar · **Variant:** Local Alternative (no AWS) · **Date:** 2026-11-27
(all times are UTC) · **Repository:** `lab14-review`

## Setup and what the Local variant is

The practice-14 `lab14ha/` project was not on this machine, so the Compose "region" was
rebuilt from the lab text. The Compose project name is still `lab14ha`. It has:

- `lb`: HAProxy 2.9 with health checks and the B4 retry lines (`retries 2`,
  `option redispatch`, `retry-on all-retryable-errors`)
- `web-a`, `web-b` (and `web-c` from Task 2): Python, one line per page:
  `zone=… db=ok|DOWN notes=N dbhost=…`
- `writer`: one order per second, logs `wrote id=N` after each commit
- `db-primary` → `db-replica`: PostgreSQL 16, asynchronous streaming replication
- secrets as files in `secrets/`, the DB address in `config/db_host`
- `watch.sh`: one request every 0.5 s. `ok`, `FAIL` (no answer / not 200) or
  `DOWN` (page loaded, `db=DOWN`)

Started fresh, as the Starter asks:
`docker compose down -v && echo db-primary > config/db_host && docker compose up -d --build`.

<!-- fig: s00_secrets | Starter: the three DB passwords are generated as files in secrets/ -->
<!-- fig: s01_starter | Starter: all services up, HAProxy round-robin to zones a/b, the writer commits one row per second, the replica is streaming -->

Learner Lab: not used (Local variant), so there were no `AccessDenied` errors.

Screenshots are real terminal output from this VM (`zangar@zangar-VirtualBox`).
Each one has a caption in the PDF.

---

## Task 1 — The Audit Nobody Passed

**Incident.** The external audit found the DB reachable from untrusted networks,
credentials in plain text, admin access open, and secrets in Git. The previous engineer's
`compose.override.yaml` (merged automatically by Compose) and the "working config"
commit were reproduced exactly.

<!-- fig: t1_01_legacy | Task 1: the previous engineer's compose.override.yaml, .env and the "working config" commit with secrets/ forced past .gitignore -->

**Findings, each proven with a command:**

| # | Finding | Command that proves it | Output |
|---|---|---|---|
| 1 | DB port published on **all interfaces** | `docker compose port db-primary 5432` | `0.0.0.0:5432` |
| 2 | DB reachable from outside the Compose network with the leaked password | `docker run --network host postgres psql "host=127.0.0.1 … password=<from .env>"` | `current_user = app`, 58 rows |
| 3 | Password in a container's environment | `docker inspect … {{json .Config.Env}}` | `DB_PASSWORD=c11c…` on web-b |
| 4 | web-b runs as **root** (admin access inside the fleet) | `docker compose exec web-b id` | `uid=0(root)`, and it could write into `/app` |
| 5 | All 3 DB passwords in Git | `git log --all --oneline -- .env secrets/`, `git show HEAD:secrets/app_db_password.txt` | commit `556861b` has the plain password |
| 6 | Password in plain text in `.env` (and in `docker compose config`) | `cat .env` | `APP_DB_PASSWORD=c11c…` |

<!-- fig: t1_02_find_port | Findings 1-2: the merged config publishes 5432 on 0.0.0.0, and the DB accepts a login from outside the Compose network with the leaked password -->
<!-- fig: t1_03_find_env_root | Findings 3-4: DB_PASSWORD in web-b's environment; web-b runs as root and can write into /app -->
<!-- fig: t1_04_find_git | Findings 5-6: secrets/ in the Git history, the password readable with git show, and in plain text in .env -->
<!-- fig: t1_05_audit_before | audit.sh before the fix: 6 FAIL, exit code 1 -->

`audit.sh` before: **6 FAIL, exit 1**.

**Fixes, and whether removing was enough:**

| Finding | Fix | Enough to remove? |
|---|---|---|
| Published port 5432 | delete `compose.override.yaml`, `up -d` | Removing closes the door. But the `app` password was usable through it, and it leaked anyway → **rotate** |
| Password in env (web-b) | same, and delete `.env` | No: the value was readable by anyone with `docker inspect` → **rotate** |
| web-b as root | same (image runs as uid 10001) | Yes. Nothing secret was taken from it in this lab (in real life: rebuild the container, check the image) |
| `secrets/` in Git | `rm -rf .git`, new repo with `.gitignore` (`secrets/`, `backups/`, `.env`) | No: a leaked password stays leaked → **rotate all three** (`app`, `replicator`, `postgres`) |

<!-- fig: t1_06_fix_override | Fix: compose.override.yaml and .env removed; db-primary has no host port, web-b runs as uid 10001 -->

**Rotation without downtime** (`rotate.sh`: `ALTER ROLE` on the primary first, then
rewrite the secret file in place, with the same inode, so the bind mount sees it at once):

| | Expected | Measured |
|---|---|---|
| Pages during the `app` rotation | 0 failed (the app reads the file per request, no restart needed) | 21/21 ok, 0 failed, 0 db_down. ALTER at 16:22:14.169, file at 16:22:14.175 (6 ms window) |
| Writer after the rotation | keeps working | keeps its **old** connection, so it looked fine. After a reconnect (forced with `pg_terminate_backend`) it **failed** with `password authentication failed`: it read the password **once at start-up**. Fixed: `writer.py` reads the file on every reconnect. Retest: reconnected at once |
| `replicator` rotation | standby keeps streaming | `primary_conninfo` updated on the standby with `ALTER SYSTEM` + reload. The walreceiver reconnected at 16:23:06 with the new password |
| Old password from Git | rejected | `FATAL: password authentication failed for user "app"` |

<!-- fig: t1_07_rotate_app | Rotation of the app password: ALTER ROLE, then the file rewritten in place (same inode); watch.sh saw 21/21 ok -->
<!-- fig: t1_08_writer_old_pw | Finding: after a reconnect the writer fails, because it read the password once at start-up -->
<!-- fig: t1_09_writer_fix | Fix: writer.py reads the password on every (re)connect; the writer writes again -->
<!-- fig: t1_10_rotate_others | Retest of the writer, rotation of replicator (standby reconnected at 16:23:06) and postgres -->
<!-- fig: t1_11_old_pw_dead | The old password from Git is rejected; the throwaway repository is deleted and lab14-review is started with .gitignore -->

Why the order is ALTER first, file second: between the two steps, new logins use the
old file against the new role password and fail. The other order fails the same way.
What matters is that the window is milliseconds, and the app reads the file per request.
A program that **caches** the password (our writer) breaks later, on its next
reconnect. That is the dangerous case, because it can be hours after the rotation.

`audit.sh` after: **7 PASS, exit 0**.
<!-- fig: t1_12_audit_after | audit.sh after the fix: 7 PASS, exit code 0 -->
 The old repository was deleted (`rm -rf .git`) and
`lab14-review` was started with the `.gitignore` before the first commit.

### Explain

**Was the "0.0.0.0/0 on 5432" rule exploitable from the internet, if the DB subnet has no
internet route and `publicly_accessible = false`?** On AWS: no. The DB has no public
IP and its subnet has no route to an internet gateway, so packets from the internet can't
reach it. We remove the rule anyway because (1) it lets **every** host that can reach the
VPC in: a compromised web instance, a peered VPC, a VPN, a future misconfiguration;
(2) one later change (a public subnet, `publicly_accessible = true`) would turn it into
an open door with no extra warning; (3) least privilege: only the web security group
needs 5432. Locally it **was** exploitable: Docker published 5432 on `0.0.0.0`, so
anyone on the same Wi-Fi/LAN could log in with the leaked password. We proved it from
the host.

**Least privilege instead of the master user.** The app should log in as its own role
(here `app`, on AWS not `dbadmin`) that can only `SELECT`/`INSERT`/`UPDATE` its own tables.
No DDL, no `CREATEROLE`, no other databases. A separate migration role owns the tables.
The master password is kept only for administrators (Secrets Manager), not on web servers.
With the master password an attacker can do what an app role can't: read and dump
**every** database, `DROP` databases and tables, create users and backdoor roles,
change other passwords (lock the owners out), grant themselves anything, turn off
auditing, and on self-managed PostgreSQL run OS commands through `COPY … TO PROGRAM`.
(Our `app` role still **owns** `notes`, so it could drop it. That is listed as an
accepted risk / next step in REVIEW.md.)

**Why is deleting `.env` from the latest commit not enough?** Git keeps every old
commit. `git log --all -- .env secrets/` and `git show <commit>:<file>` still print the
password. Everyone who cloned, forked, or cached the repository (CI, GitHub, a
teammate's laptop) has a copy that we can't delete. Even rewriting history
(`git filter-repo`) only cleans *our* copy. So a password that was ever in Git has
leaked and must be **rotated**. Here all three were rotated before anything was pushed.

---

## Task 2 — The Zone Outage at Registration

**Incident.** With 2 zones × 1 server, losing one zone left one server with 100 % of
the traffic, and students gave up. Rule: after losing **any** one zone, 2 servers must
still run **without launching anything**.

**Change.** A third zone `web-c` (`ZONE: c`) in `compose.yaml` and a third `server` line
in `haproxy.cfg`. HAProxy then sends requests round-robin to a, b, c.

<!-- fig: t2_01_add_zone_c | Task 2: web-c added to compose.yaml and haproxy.cfg; requests go round-robin to a, b, c -->

**Drill** (`drill-zones.sh`: `watch.sh` the whole time, kill zone a, 10 s later kill zone b):

| | Expected | Measured |
|---|---|---|
| Failed requests | 0 (health checks + retry/redispatch) | **0 of 42** (0 db_down) |
| Who answered | a+b+c → b+c → c | all up: a=3 b=3 c=4 · zone a killed: b=9 c=8 · a+b killed: c=15 |
| Slow requests | a few, about 1 s | 3 requests of **1.56 s** right after each kill: the 1 s `timeout connect` to the dead server, then a redispatch. After 2 failed health checks (`fall 2`, `inter 1s`) HAProxy stopped trying the dead server |

(Run 1 of the same drill without the script: 57/57 ok, 3 slow requests of 1.55 s.)

<!-- fig: t2_02_zone_drill | Zone drill: kill zone a, then zone b; 42/42 requests ok, the shop answers from zone c only -->

**The component with no copy at all:** the load balancer `lb`. We killed it: `curl:
(7) Couldn't connect to server`, while `web-a` itself was still healthy. On AWS its place
is taken by the **Application Load Balancer**, a managed service with nodes in every
enabled AZ.

<!-- fig: t2_03_spof_lb | The load balancer is the component with no copy: killed, the shop is unreachable although web-a is healthy -->

### SPOF table

| Component | Copies | What happens when it fails | Fixed here / accepted |
|---|---|---|---|
| Load balancer (`lb`) | **1** | whole shop down (measured) | **accepted** locally (one host). AWS: ALB in 3 AZs |
| Web servers | 3 (a, b, c) | −1 zone: 2 left, 0 failed (measured) | **fixed** (Task 2) |
| Database primary | 1 + async replica | `db=DOWN` ≈ 11 s, then the replica takes over (measured) | **fixed** (Task 3, `failover.sh`) |
| Database replica | 1 | no standby: the next primary failure is a long outage | **accepted**. Check `pg_stat_replication`; rebuild per RUNBOOK |
| DB address `config/db_host` | 1 file | wrong/empty → every page `db=DOWN` | **accepted** (simple, in Git, `failover.sh` is the only writer). AWS: SSM parameter (regional, HA) |
| `failover.sh` | 1 process | not running → back to "call Aidar" | **accepted**. RUNBOOK step 0 + manual steps. AWS: RDS does it |
| Backups `backups/` | same disk as the DB | lose the disk → lose DB **and** backups | **accepted** for the lab. AWS: RDS backups in S3 |
| The laptop / Docker host | **1** | everything is gone | **accepted**: it *is* the "region" in this lab |
| The region | 1 | everything is gone | **accepted**: a second region ≈ 2× the cost; hours of RTO are OK for a university shop |

### Explain

**Capacity after losing a zone.** 2 AZs × 1: one server is left, which is **50 %** of the 2
servers needed at peak (the incident: 120 % CPU, timeouts). 3 AZs × 1: two servers are
left, which is **100 %** of the peak need. The rule "2 left after losing any one zone"
costs 3 servers with 3 zones and **4** with 2 zones × 2. So 3×1 is 25 % cheaper for the
same rule (the more zones, the smaller the share each one holds).

**What "statically stable" buys in a real AZ outage.** We don't need to *do* anything
when the zone dies. The capacity is already running. In a real outage every other
customer's auto-scaling groups launch instances in the same remaining zones at the same
time: capacity errors (`InsufficientInstanceCapacity`), API throttling, minutes of boot
and health-check time, and the EC2 control plane itself may be impaired. A design that
only works if it can launch during the outage fails exactly when it is needed.
(On AWS the ASG may **still** launch a replacement for the lost zone's instance in the
other zones, because `desired_capacity = 3`. That isn't a problem: it is extra capacity on
top of the 2 we already have, and nothing depends on it. When the zone comes back,
AZ rebalancing will terminate one instance.)

**Extra cost per month.** One more t3.micro $7.59 + 8 GB gp3 $0.64 + its public IPv4
$3.65 + the ALB's IPv4 in the third AZ $3.65 ≈ **+$15.53/month**. 2 AZs × 2 would be
2 extra instances ≈ +$23.76.

---

## Task 3 — The Failover Only Aidar Knows

**Incident.** The primary died at 18:40 and the runbook said "call Aidar". 47 minutes of
`db=DOWN`.

**Change.** `failover.sh`: checks the primary every second. After **3 failed checks in a
row** it promotes the replica (`SELECT pg_promote(true, 30)`, which waits until it
accepts writes), rewrites `config/db_host`, and prints a timestamp after each step.
`drill-failover.sh` runs `watch.sh` + `failover.sh`, kills `db-primary`, and measures
RTO and RPO. The **RPO** check takes every id the writer logged as committed before the
kill and counts how many are missing in the new primary.

| Run | Kill | Detected (3 fails) | Promoted | Repointed | First `db=ok` | **RTO** | Users saw | **RPO** |
|---|---|---|---|---|---|---|---|---|
| 1 (first version) | 16:29:04.07 | 16:29:23.44 (+19.4 s) | 16:29:24.72 | 16:29:25.04 | 16:29:25.46 | **21.4 s** | 39 × `db=DOWN`, 0 failed | **0** of 300 rows |
| 2 | 16:31:12.73 | 16:31:18.79 (+6.1 s) | 16:31:23.06 | 16:31:23.35 | 16:31:23.59 | **10.9 s** | 19 × `db=DOWN`, 0 failed | **0** of 43 rows |
| 3 | 16:33:32.94 | 16:33:39.42 (+6.5 s) | 16:33:43.58 | 16:33:43.84 | 16:33:44.05 | **11.1 s** | 15 × `db=DOWN`, **1 failed** | **0** of 39 rows |

(Reset between runs: `docker compose down -v`, `echo db-primary > config/db_host`, `up -d`.)

<!-- fig: t3_01_failover_run1 | Failover run 1 (first version of failover.sh): RTO 21.4 s, RPO 0 -->
<!-- fig: t3_02_why_slow | Why run 1 was slow: pg_isready -t 1 takes 5.3 s, and resolving the dead container's name takes 10.3 s -->
<!-- fig: t3_04_fix_line | The fix: a hard 'timeout 1' around the check -->
<!-- fig: t3_03_reset | Reset between runs (failover.sh as committed, fresh region, replication streaming) -->
<!-- fig: t3_05_failover_run2 | Failover run 2: RTO 10.9 s, 0 failed requests, RPO 0 of 43 rows -->
<!-- fig: t3_06_failover_run3 | Failover run 3: RTO 11.1 s, 1 failed request, RPO 0 of 39 rows -->

**Finding (run 1).** Each "1 s" check took about **6 s**. `pg_isready -t 1` limits
only the TCP connect, **not the DNS lookup**, and the name of a dead container took
5–10 s to fail (`time getent hosts db-primary` = 10.3 s). Fix: `timeout 1` around the
check. Detection went from 19.4 s to about 6 s (3 × [1 s timeout + 1 s sleep]), and the
RTO was halved. The same DNS delay explains the **1 failed request** in run 3: the web
server's `connect_timeout=1` also doesn't cover DNS, so that page took more than
`watch.sh`'s 2 s limit.

Other observations: the promote itself took 4.2–4.3 s on this 1-CPU VM. The id gap
(writer: last id 43 before, first id 68 after) is **not** data loss. PostgreSQL logs
sequences 32 values ahead, so a promoted replica continues from a higher number. The
RPO check compares actual rows.

Rebuilding the old primary as a standby of the new primary was tested too (RUNBOOK §3).
Afterwards it streamed with `pg_is_in_recovery() = t`.

<!-- fig: t3_07_rebuild_old_primary | RUNBOOK §3 tested: the old primary rebuilt as a standby of the new primary -->

`RUNBOOK.md` covers what happens automatically, what a human must still do, and how to
check that it worked.

### Explain

**Synchronous vs asynchronous.** RDS Multi-AZ is **synchronous**: a commit returns only
after the standby has the change, so a failover loses **no** committed data (RPO 0).
Our replica is **asynchronous**: the primary confirms the commit first and streams the
WAL afterwards. Anything committed in the last moment before the crash, the WAL that
had not been sent yet, can be lost. Usually that is milliseconds of writes. Under heavy
load or a slow network it can be seconds and many rows. We measured 0 lost rows at
1 order/s, but that is not a guarantee.

**Network blip → split brain.** If the checks fail because of the network and not
because the primary died, `failover.sh` promotes the replica **while the old primary is
still running**. Now two databases accept writes. Our web servers read `db_host` on
every request and move over. Anything that still holds a connection to the old primary
(or a pool, a cron job, a person in DBeaver) keeps writing there. Those rows are lost or
conflict when the old primary is rebuilt. **Fencing** prevents it: before promoting,
make sure the old primary *can't* accept writes. Kill or stop it through the Docker API
(`docker compose stop db-primary`, i.e. STONITH), cut its network, or set it read-only.
Better still, decide by quorum (Patroni + etcd, or checks from several vantage points),
so that one isolated watcher can't decide alone. Also: never let it restart as a primary
(RUNBOOK §3).

**Why the AWS endpoint name stays the same, and what the app must still do.** The RDS
endpoint is a DNS name (CNAME) that AWS owns. On failover AWS points it at the standby,
which is now the primary, so no configuration changes. The application must still:
notice that its connections died, **reconnect** (not cache the old IP; respect a short
DNS TTL, e.g. the JVM's DNS cache), **retry** the failed transaction (or report the
failure), and validate pooled connections. A program that holds one connection forever
and never reconnects stays broken after a "successful" failover.

---

## Task 4 — The Backup Nobody Has Restored

**Incident.** At 14:12 a support script ran `DELETE FROM notes;` without a `WHERE`.
Multi-AZ copied the delete to the standby. "We have backups", but nobody had ever
restored one.

**Change.** A `backup` service (`db/backup.sh` on `postgres:16-alpine`): `pg_dump -Fc`
of the `app` database every **2 minutes** into `backups/`, keeping only the **last 5**.
It logs in as the `app` role, not the superuser, and re-reads `db_host` and the
password on every run, so it follows a failover and a rotation. `restore.sh` restores
the newest dump and switches the app over, printing a timestamp after each step.

<!-- fig: t4_01_start | Task 4: fresh region with the backup service; the first dump is written at once -->

**Drill.** The writer wrote rows for 10.5 minutes (first row 16:36:23). The backups kept
rotating: the 16:36 dump had been removed, so 5 were left. Then `DELETE FROM notes;` ran
at **16:47:09.62 UTC** (`DELETE 645`). The newest dump (16:46:23) was restored into a new
database `app_restored`, which was then renamed to `app`.

<!-- fig: t4_02_before_delete | Before: 5 dumps, one every 2 minutes; 644 rows written over 10.5 minutes -->
<!-- fig: t4_03_delete | The DELETE at 16:47:09.62 UTC (645 rows); 3 s later the shop shows notes=3 -->
<!-- fig: t4_04_restore | restore.sh: restore into app_restored (1.4 s), then switch app -> app_broken, app_restored -> app -->
<!-- fig: t4_05_after | After: the writer reconnects and goes on; the 9 rows written after the DELETE are kept in app_broken; watch.sh saw 46/46 "ok" -->

| Restore point | Rows before the DELETE | Rows after the restore | **Rows lost** | DELETE → users see the data again |
|---|---:|---:|---:|---|
| dump `app_20261127T164623Z` (newest row 16:46:23) | 645 | 599 | **46** (16:46:23 → 16:47:09 = 46 s of orders) **+ 9** rows written after the DELETE (kept in `app_broken`, recoverable) | 16:47:09.62 → 16:47:19.60 = **10.0 s** (0.17 min) |

The 10 s break down as: noticing and starting the restore 7.6 s (in this drill the
restore started right away; in real life this is minutes or hours), `pg_restore` into
the new database 1.4 s, switch 0.8 s.

**Choice: restore into `app_restored`, then rename** (not `DROP DATABASE app` +
`CREATE DATABASE app` + restore). (1) The broken database is **kept** as `app_broken`.
It holds the 9 orders written after the DELETE and the evidence for the post-mortem,
and a `DROP` would destroy both. (2) The app has no data only during the switch itself
(0.4 s: block new connections, kick the old ones, two renames), not during the whole
restore. (3) If the restore fails, nothing has been changed yet. The cost is twice the
disk space for a while.

**What users saw.** `watch.sh` counted **46/46 "ok"**. For 10 seconds the shop answered
`db=ok` with `notes=0…9`. The data was gone, but the page looked healthy. Availability
monitoring can't see a logical error; a check on the number of rows (or orders per
minute) would.

**Findings.**
- After the restore the sequence is back at its value from the dump time, so the writer
  wrote **id=600, 601, …** again. Ids 600–645 were used before the DELETE, and 646–654
  are in `app_broken`. Copying those 9 rows back needs new ids (insert without `id`),
  or the sequence has to be moved past 654 **before** the app writes again
  (`SELECT setval('notes_id_seq', 1000)`).
- `pg_restore --no-owner --role=app` was needed. Otherwise the restored table belongs
  to `postgres` and the app can't write to it.

**Cleanup of the restore.** `app_broken` stays until the 9 rows are copied back, then
`DROP DATABASE app_broken`. (AWS: delete `<prefix>-db-restored` and run
`terraform apply`. Terraform shows a change because we changed the SSM parameter
`/<prefix>/db/host` by hand, so the real value no longer matches the state. `apply` puts
the old endpoint back.)

### Explain

**Why didn't Multi-AZ (Task 3) protect us?** Multi-AZ (and our streaming replica) copies
**every** committed change to the standby, and the `DELETE` is a committed change. It is
replicated in milliseconds, so both copies are empty. High availability protects against
losing a *machine or zone*, not against a *wrong command*. Only a copy from the past
(backup, PITR, a delayed replica) can undo a logical error.

**What decides the RPO?** With **PITR** (AWS): RDS keeps daily snapshots plus the
transaction logs, uploaded to S3 every ~5 minutes, so you can restore to **any second**
up to `LatestRestorableTime`. Choose one minute (or one second) before the `DELETE` and
you lose almost nothing written before it. The RPO is decided by how precisely you know
the time of the mistake, plus anything written *after* it, which is still in the old
instance. With **dumps every 2 minutes** the RPO is the time since the last dump
*started* (`pg_dump` takes a consistent snapshot at its start). That is up to 2 minutes,
plus the dump duration, plus anything if the last dump failed. We measured **46 s =
46 orders**.

**Our RTO: which step took the longest, and how to make it shorter?** Technically the
restore was fast: 1.4 s for `pg_restore`, 0.8 s for the switch, because the DB is
tiny. The longest step was **noticing** (7.6 s here, only because we knew; in reality
nothing alerted, since the page said `db=ok`). Make it shorter: an alert on a sudden
drop in rows/orders; a ready, tested `restore.sh` (no thinking at 14:12); dumps on fast
local disk; for big databases, physical backups + WAL archiving (pgBackRest) instead of
`pg_restore`, which rebuilds indexes; a **delayed replica** (`recovery_min_apply_delay =
1h`) to recover from a logical error in seconds. On AWS the longest step is creating the
new instance from PITR (10–20 min). Keep that scripted as well, and the repoint
(SSM parameter) too.

**What does `backup_retention_days` (7, 14 or 30) change, and what does it cost?** It is
how far back you can go: the PITR window and how long automated snapshots are kept. With
7 days, a mistake found on day 8 can't be undone. Cost: backup storage up to 100 % of the
provisioned DB storage is free, and above that it is $0.095/GB-month. More days → more
retained changes → more GB above the free amount. For our 20 GB database with about
1 GB of changes per day: 7 days ≈ 27 GB (≈ 7 GB billed, $0.67), 30 days ≈ 50 GB
(≈ 30 GB billed, $2.85, which is exactly line 8 of last month's bill).

---

## Task 5 — The Bill and the Review

The full analysis is in **REVIEW.md** §4. Summary: last month **$212.97**, next month with
today's architecture (3 AZs, Multi-AZ DB, ALB) **≈ $105.85**. The biggest savings are
deleting `loadtest-db` (−$129.94), the empty NAT gateway (−$33.75) and the unattached
100 GB disk (−$10.00). The hidden costs were the unattached EBS volume, the unattached
Elastic IP / public IPv4 charges, the idle NAT gateway, the forgotten load-test DB,
backup storage above the free amount, and logs with no retention.

Local variant: tagging and `schedule.tf` are AWS-only. Instead, REVIEW.md has the
"this Compose region on AWS" estimate (which service replaces each container): **≈ $105.90/month**.

### Explain

**More available *and* more expensive at the same time:** the third web zone
(+$15.53), RDS **Multi-AZ** (the DB line doubles, $15.44 → $30.88), and the ALB with
its public IPs (+$33). Every copy we keep running costs money even when nothing fails.

**Cheaper *and* safer:** deleting `loadtest-db` (−$129.94, and one less database full of
copied data with unknown passwords), deleting the unattached `old-db-disk` (old data
nobody watches), releasing the idle Elastic IP, deleting the empty NAT gateway, log
retention. The Task 1 fixes (closing 5432, removing the env password, non-root) cost
**$0**.

**If the budget were $40/month:** first give up **Multi-AZ** (back to single-AZ + PITR:
RTO grows from ~1 min to ~15–20 min for a restore, RPO stays at minutes), then the
**third zone and the ALB** (one t3.micro + an Elastic IP ≈ $11, RDS single-AZ ≈ $15,
backups + logs ≈ $6 → ≈ $32). That means accepting downtime in a zone outage. **Never**
give up the backups (PITR, and actually testing a restore), the security fixes
(private DB, no secrets in Git or env, rotated passwords, IMDSv2), or the monitoring
(`watch.sh` / alarms). They are cheap, and without them an incident is a disaster
instead of an outage.

---

## Cleanup

```bash
docker compose down -v
docker image rm lab14ha-web
rm -f compose.override.yaml .env
docker ps -a --filter name=lab14ha      # nothing left
```

<!-- fig: f_03_cleanup | Cleanup: containers, volumes, network and the image removed; nothing left -->

## Problems I ran into and how I solved them

1. **Three services built the same image at the same time**
   (`image "lab14ha-web:latest": already exists`). Fixed by building it once first:
   `docker compose build web-a`.
2. **The writer cached the DB password** and could not reconnect after the rotation
   (Task 1). Fixed in `writer.py`.
3. **`pg_isready -t 1` didn't time out in 1 s**: DNS of a dead container takes 5–10 s
   (Task 3, RTO 21.4 s → 10.9 s with `timeout 1`).
4. **`watch.sh` in the background ignored Ctrl-C/SIGINT** (bash ignores SIGINT for
   background jobs), and a background job kept the screenshot pipe open. The drill
   scripts stop it with `kill` (SIGTERM, which the trap handles) and redirect all of
   its output to a file.
5. **`docker compose down` does not remove a container started with `compose run`**
   (the rebuilt standby): `up -d` failed with "container name already in use". Added to
   RUNBOOK.

## Secrets check before pushing

```bash
git log --all --oneline -- secrets .env      # empty: never committed
git ls-files secrets .env                    # empty: not tracked
for f in secrets/*.txt; do git grep -F "$(cat $f)" $(git rev-list --all) | wc -l; done   # 0 0 0
./audit.sh                                   # 8 × PASS (web-a/b/c), exit 0
```

<!-- fig: f_01_final_audit | Final state: all 8 services up, audit.sh 8/8 PASS, exit 0 -->
<!-- fig: f_02_secrets_check | Before pushing: no secret file in any commit, none of the current passwords in the history, the files in the repository, the commits -->

The passwords that were in the throwaway repository (Task 1) were rotated before that
repository was deleted, and the old `app` password is rejected by the database
(`password authentication failed`). The old value appears in this report only
shortened (`c11c…`), and it is dead.
