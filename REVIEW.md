# Narxoz Shop — availability, security and cost review

For: Head of IT · Author: Boranbai Zangar · Date: 2026-11-27 · Variant: **Local**
(Docker Compose "region", priced as if built on AWS us-east-1)

**Summary.** After the review the shop survives the loss of any one zone with no
failed requests, fails over the database automatically in about 11 s with no data
lost, loses at most 2 minutes of orders to a bad `DELETE` (measured 46 s, restored in 10 s), and passes its own security audit
(`audit.sh`: 7/7 PASS after the Task 1 fix, 8/8 at the end with web-c). Built on AWS, next month would cost about **$106 instead of
$212.97**: the biggest savings are a forgotten load-test database, an empty NAT gateway
and an unattached disk.

## 1. Architecture as it is now

```
                         users
                           │  http://localhost:8080
                    ┌──────▼──────┐
                    │  lb HAProxy │  health check /health every 1 s, retries + redispatch
                    └──┬────┬────┬┘
            ┌──────────┘    │    └──────────┐
       ┌────▼────┐     ┌────▼────┐     ┌────▼────┐
       │ web-a   │     │ web-b   │     │ web-c   │   non-root (uid 10001), read
       │ zone a  │     │ zone b  │     │ zone c  │   db_host + password per request
       └────┬────┘     └────┬────┘     └────┬────┘
            └───────────────┼───────────────┘          writer (1 order/s)
                            │ config/db_host ◄──────── failover.sh rewrites it
                  ┌─────────▼─────────┐  streaming  ┌──────────────┐
                  │ db-primary  PG 16 │────async───►│ db-replica   │
                  │ no host port      │             │ hot standby  │
                  └─────────▲─────────┘             └──────────────┘
                            │ pg_dump -Fc every 2 min, keep 5
                  ┌─────────┴─────────┐
                  │ backup → backups/ │      secrets/*.txt (files, not in git,
                  └───────────────────┘      rotated after the leak)
```

On AWS the same picture is: ALB → ASG of 3 × t3.micro in 3 AZs → RDS PostgreSQL
Multi-AZ (+ automated backups / PITR), `db_host` and the password in SSM Parameter Store.

## 2. Game-day table (all drills, expected vs measured)

| # | Drill (Task) | Expected | Measured | Verdict |
|---|---|---|---|---|
| 1 | Rotate the app DB password (T1) | 0 failed; app re-reads the file | 21/21 ok, 0 failed, 0 db_down; 6 ms between ALTER and file write | ✅ |
| 2 | Writer reconnects after the rotation (T1) | reconnects | **failed**: `password authentication failed` until the fix (writer cached the password at start). After the fix: reconnects at once | ❌ → fixed |
| 3 | Kill zone a, then zone b (T2) | 0 failed, the shop answers from c | 42/42 ok, 0 failed; 3 requests 1.5 s slow (1 s connect timeout + redispatch) | ✅ |
| 4 | Kill the load balancer (T2) | shop down (SPOF) | `curl: (7) Couldn't connect`, web-a was still healthy | ⚠️ accepted |
| 5 | Kill db-primary, run 1 (T3) | RTO ≈ 3 s detection + promote | RTO **21.4 s**: each check took ~6 s (DNS of a dead container); RPO 0 | ❌ → fixed |
| 6 | Kill db-primary, run 2 (T3) | RTO < 15 s, RPO 0 | RTO **10.9 s** (detect 6.1 s, promote 4.3 s), 19 db_down, 0 failed, RPO 0/43 rows | ✅ |
| 7 | Kill db-primary, run 3 (T3) | same as run 2 | RTO **11.1 s** (detect 6.5 s, promote 4.2 s), 15 db_down, 1 failed, RPO 0/39 rows | ✅ |
| 8 | `DELETE FROM notes;` + restore (T4) | RPO ≤ 2 min, RTO a few minutes | DELETE 645 rows at 16:47:09.62 → newest dump (16:46:23) restored, 599 rows; **46 rows lost** (+9 written after the DELETE, kept in `app_broken`); users saw the data again after **10.0 s**. `watch.sh` showed "ok" the whole time with an empty shop | ✅ (RPO 46 s) |

## 3. Security audit (Task 1)

`./audit.sh` before the fix (exit 1) and after the fix (exit 0):

```
before                                                       after
FAIL  db-primary publishes no port ({"5432/tcp":[…"5432"}])   PASS
FAIL  host port 5432 is closed (got: open)                    PASS
FAIL  no PASSWORD= in any container's environment (got: 1)    PASS
PASS  web-a does not run as root                              PASS
FAIL  web-b does not run as root (got: 0)                     PASS
FAIL  secrets/ and .env not tracked by git (got: 3)           PASS
FAIL  secrets/ and .env never in git history (got: 1)         PASS
```

All three database passwords (`app`, `replicator`, `postgres`) were in a Git commit,
so all three were **rotated**. Deleting the files was not enough. The old `app`
password from the history now fails with `password authentication failed`.

## 4. Cost

**Last month: $212.97.** **Next month, today's architecture: ≈ $105.85** (−50 %).

| # | Line | Last month | Action | Next month | Why |
|---|---|---:|---|---:|---|
| 1 | EC2 t3.micro shop-web | 7.59 | **replace** → ASG 3 × t3.micro (3 AZs) | 22.78 | Task 2: survive a zone loss without launching |
| 2 | EBS gp2 8 GB | 0.80 | **resize/replace** → 3 × 8 GB gp3 | 1.92 | gp3 is 20 % cheaper than gp2 |
| 3 | EBS gp2 100 GB "old-db-disk", unattached | 10.00 | **delete** (snapshot first if unsure) | 0.00 | nobody uses it; a copy of old data is a risk too |
| 4 | Public IPv4: shop-web + unattached EIP | 7.30 | **delete** the EIP; 3 instance IPs + 3 ALB IPs | 21.90 | $3.65 per public IPv4 per month, also when idle |
| 5 | NAT gateway "nat-test", empty subnet | 33.75 | **delete** | 0.00 | $32.85/month just for existing |
| 6 | RDS db.m5.large "loadtest-db" | 129.94 | **delete** (final snapshot) | 0.00 | load test is over; biggest line |
| 7 | RDS db.t3.micro "shop-db" + 20 GB | 15.44 | **keep, resize to Multi-AZ** | 30.88 | Task 3: automatic failover, RPO 0 |
| 8 | RDS backup storage beyond free | 2.85 | **keep**, 7-day retention | 0.95 | most of it belonged to loadtest-db |
| 9 | CloudWatch Logs 10 GB | 5.30 | **keep**, 14-day retention | 5.15 | storage stops growing |
| – | **new:** ALB (1 LCU) | – | add | 22.27 | Task 2: one entry point for 3 zones |
| | **Total** | **212.97** | | **105.85** | |

Prices: us-east-1 list prices (t3.micro $0.0104/h, gp3 $0.08/GB, public IPv4 $0.005/h,
ALB $0.0225/h + $0.008/LCU-h, RDS db.t3.micro $0.018/h single-AZ / $0.036/h Multi-AZ,
RDS gp2 $0.115/GB single-AZ / $0.23/GB Multi-AZ, backup storage $0.095/GB,
CloudWatch Logs $0.50/GB ingested + $0.03/GB stored), 730 h/month.

**Three biggest savings:** loadtest-db **−$129.94**, NAT gateway **−$33.75**,
old-db-disk **−$10.00** (and the idle Elastic IP −$3.65).

**Hidden costs** (lecture): the unattached EBS volume, the unattached Elastic IP (and
public IPv4 in general), the NAT gateway with nothing behind it, the forgotten load-test
database, backup storage above the free amount, logs with no retention.

**This Compose region on AWS** (what replaces each container):

| Container / file | AWS service | $/month |
|---|---|---:|
| `lb` (HAProxy) | Application Load Balancer, 3 AZs (+3 public IPv4) | 22.27 + 10.95 |
| `web-a/b/c` | ASG, 3 × t3.micro in 3 AZs, gp3 8 GB, public IPv4 | 22.78 + 1.92 + 10.95 |
| `db-primary` + `db-replica` + `failover.sh` | RDS PostgreSQL db.t3.micro **Multi-AZ** (standby + automatic failover) | 30.88 |
| `backup` + `backups/` | RDS automated backups / PITR, 7 days | 0.95 |
| `secrets/*.txt` | SSM Parameter Store SecureString (standard) | 0.00 |
| `config/db_host` | SSM parameter `/<prefix>/db/host` (String) | 0.00 |
| `writer` | part of the application on the fleet | 0.00 |
| container logs | CloudWatch Logs, 14-day retention | 5.15 |
| Terraform state (the laptop) | S3 bucket + DynamoDB lock table | ≈ 0.05 |
| **Total** | | **≈ 105.90** |

## 5. Architecture decisions (ADRs)

### ADR-1 — 3 zones × 1 web server, not 2 zones × 2
- **Decision.** One web server in each of 3 zones (`web-a/b/c`; on AWS `desired_capacity = 3`).
- **Alternatives.** 2 zones × 1 (today's incident). 2 zones × 2. Auto-scaling up after a failure.
- **Trade-off.** The rule is "after losing any one zone, 2 servers still run". 2×2 needs 4
  servers to keep 2. 3×1 needs 3. Scaling up after the failure depends on launching
  instances while every other customer is doing the same thing in the same zones.
  3×1 is *statically stable*: nothing has to be launched.
- **Cost.** +1 t3.micro, its disk and IPv4, one more ALB IP: about +$15.50/month. 2×2
  would add about +$23.

### ADR-2 — Automatic failover with a streaming replica (local) / RDS Multi-AZ (AWS)
- **Decision.** Local: async streaming replica + `failover.sh` (3 failed checks →
  `pg_promote` → rewrite `db_host`). AWS: RDS Multi-AZ.
- **Alternatives.** Manual failover from a runbook (47 min in the incident). Patroni + etcd.
- **Trade-off.** `failover.sh` is simple and measured (RTO ≈ 11 s, RPO 0 at 1 row/s). But
  replication is asynchronous (it can lose the last commits), there is **no fencing**
  (split brain after a network blip), and it runs on one host. RDS Multi-AZ is
  synchronous (RPO 0), keeps the endpoint name, and needs no human. Failover there takes
  ~1–2 min.
- **Cost.** Local: one more container. AWS: the database line doubles, $15.44 → $30.88.

### ADR-3 — Backups: `pg_dump` every 2 min (local) vs PITR (AWS)
- **Decision.** Local: `pg_dump -Fc` every 2 minutes, keep 5 (10 minutes of history).
  AWS: automated backups + point-in-time restore, `backup_retention_days = 7`.
- **Alternatives.** WAL archiving (pgBackRest / wal-g) for PITR on the local stack. A
  delayed replica (`recovery_min_apply_delay = 1h`). Daily dumps only.
- **Trade-off.** Dumps are simple and are full logical copies, but the RPO is up to the
  dump interval (measured: 46 s = 46 orders) and 5 dumps cover only 10 minutes. A mistake
  found after 10 minutes can't be undone. PITR restores to any second inside the
  retention window, but the restore creates a **new** instance (10–20 min) and you must
  repoint.
- **Cost.** Local: disk only. AWS: free up to 100 % of the DB size, then $0.095/GB-month.
  7 → 30 days on a 20 GB DB is about $0.70 → $2.85/month.

### ADR-4 — Web servers in public subnets, no NAT gateway
- **Decision.** The fleet runs in public subnets. The security group only allows the ALB
  in; the database is in private subnets with no route to the internet.
- **Alternatives.** Private subnets + a NAT gateway (one per AZ to stay zone-safe).
- **Trade-off.** NAT is a cleaner network design but costs $32.85/month per gateway
  (×3 for zone safety ≈ $99). Public IPv4 per instance is $3.65. The security group,
  not the subnet, is the real control here.
- **Cost.** Saves ≈ $33 (one NAT) to ≈ $99 (three).

### ADR-5 — Secrets as files, read per request
- **Decision.** Passwords are files (`secrets/`, on AWS SSM SecureString). Apps read
  them on every request or reconnect. Never env vars, never Git.
- **Alternatives.** Environment variables (visible in `docker inspect`, need a restart to
  change). Secrets Manager with automatic rotation ($0.40/secret-month).
- **Trade-off.** Rotation without downtime (measured: 0 failed requests). The writer
  showed that *every* reader has to re-read the file, not just the web servers.
- **Cost.** $0.

## 6. Risks we accept (from the SPOF table)

| Risk | Why we accept it |
|---|---|
| **One load balancer** (`lb`): if it dies the shop is down (measured) | Local only. On AWS the ALB is managed and runs in every AZ. Locally, 2 × HAProxy + keepalived would add a VIP and a second host we don't have. |
| **Async replication**: the last commits before a crash can be lost | Measured RPO 0 at 1 order/s. Multi-AZ (sync) is the answer on AWS. Locally, synchronous commit would stop all writes when the replica is down. |
| **No fencing** in `failover.sh` | Documented in RUNBOOK. The old primary is never restarted as a primary. |
| **One host** (laptop): failover.sh, lb, backups/ and both DBs share it | This is a lab "region". On AWS each piece is in another AZ, and backups are in S3. |
| **Backups on the same disk, 10 minutes of history** | On AWS: PITR, 7 days, S3. Locally: copy `backups/` off the host if it matters. |
| **One region** | A second region roughly doubles the cost. For a university shop, hours of RTO in a region-wide outage are acceptable. |
| **`app` owns the `notes` table** (can `DROP` it) | A least-privilege setup (owner = migration role, app = SELECT/INSERT) is the next step. See the Task 1 answers. |
