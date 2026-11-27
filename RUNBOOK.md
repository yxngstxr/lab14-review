# RUNBOOK — the database primary is down

Narxoz Shop, local "region" (`lab14ha`). Nobody has to "call Aidar": this page and
`failover.sh` are enough.

| | |
|---|---|
| **Symptom** | pages show `db=DOWN`, the writer logs `write failed`, `watch.sh` shows `DOWN` lines |
| **Automatic part** | `failover.sh`: 3 failed checks in a row (one per ~2 s) → `pg_promote` on `db-replica` → `config/db_host` = `db-replica` |
| **Measured** | RTO 10.9 s and 11.1 s, RPO 0 rows (runs 2 and 3, 2026-11-27, see REPORT.md) |
| **Human part** | rebuild the old primary as a replica (below), then decide if you switch back |

## 0. Is the failover watcher running?

`failover.sh` only works if it is running. Start it in its own terminal (or under
`systemd`/`tmux`) right after `docker compose up -d`:

```bash
cd lab14-review && ./failover.sh | tee -a failover.log
```

## 1. What happens automatically

1. `failover.sh` checks `db-primary` every second with a **hard 1 s timeout**
   (`timeout 1 … pg_isready`). A dead container's DNS name takes 5–10 s to fail,
   so `pg_isready -t 1` alone is not enough (finding from run 1: RTO 21 s).
2. After **3 failures in a row** it runs `SELECT pg_promote(true, 30)` on
   `db-replica`. It stops and does **not** repoint if the promote fails.
3. It rewrites `config/db_host` in place. `web-a/b/c` read it on every request;
   the writer reads it on every reconnect. No restart is needed.

## 2. Check that it worked (2 minutes)

```bash
cat config/db_host                                   # db-replica
docker compose exec -T db-replica psql -U postgres -tAc "SELECT pg_is_in_recovery()"   # f
curl -s http://localhost:8080/                       # db=ok dbhost=db-replica
docker compose logs --tail 3 writer                  # "wrote id=…" again
./watch.sh http://localhost:8080/                    # only "ok" lines
```

If `db=DOWN` stays: check `failover.log` for `ERROR`, then do the steps by hand:

```bash
docker compose exec -T db-replica psql -U postgres -tAc "SELECT pg_promote(true, 30)"
echo db-replica > config/db_host
```

## 3. What a human must still do

**Never start the old primary as it is.** It still thinks it is the primary.
Docker won't restart it on its own after a `kill`/`stop`, but `docker compose up -d`
or `docker compose start db-primary` **will**. Then two databases accept writes
(split brain). Only the new primary (`db_host`) gets traffic, but rows written to
the old one are lost.

Rebuild the old primary as an empty replica of the new primary:

```bash
docker compose rm -sf db-primary            # remove the dead container
docker volume rm lab14ha_pgprimary          # its data diverged: throw it away
# same script the replica uses, but clone the NEW primary (tested 2026-11-27):
docker compose run -d --no-deps --name lab14ha-db-primary-1 --user postgres \
  -v ./db:/db:ro -e PRIMARY_HOST=db-replica --entrypoint /bin/sh \
  db-primary /db/start-replica.sh
```

Then:

- Check that the new standby is streaming:
  `docker compose exec -T db-replica psql -U postgres -c "SELECT state FROM pg_stat_replication"`
  (expect `streaming`) and
  `docker exec lab14ha-db-primary-1 psql -U postgres -tAc "SELECT pg_is_in_recovery()"` (expect `t`).
- To go back to the normal layout in a quiet hour, either do a planned switch-over,
  or reset the region:
  `docker compose down -v && echo db-primary > config/db_host && docker compose up -d`
  (lab only: `-v` deletes the data). The rebuilt standby was started with
  `compose run`, and `docker compose down` does **not** remove such a container:
  run `docker rm -f lab14ha-db-primary-1` first, or `up -d` fails with
  "container name already in use".
- Restart `failover.sh`. It watches `db-primary`, so after the swap it must watch
  the **new** primary. Swapping roles back is a planned, quiet-hour switch-over.
- Write the incident down: time of failure, RTO, RPO (writer log vs. table).

## 4. Known limits (accepted)

- **Asynchronous replication.** Rows committed on the primary in the last moment
  before it dies can be missing on the replica. Measured RPO was 0 at 1 row/s;
  under heavy load it could be more than 0.
- **No fencing.** If the primary is only *unreachable* (network blip) and not dead,
  `failover.sh` still promotes the replica. The old primary keeps running and
  accepting writes from anyone who still uses it (split brain). Fix ideas are in
  REVIEW.md: `docker compose stop db-primary` before the promote (STONITH), or a
  quorum (Patroni/etcd).
- `failover.sh` and `lb` run on one laptop. If the laptop dies, nothing fails over.

## On AWS (RDS Multi-AZ)

All of section 1 is done by RDS: synchronous standby in another AZ, automatic
failover in ~60–120 s, the **endpoint DNS name stays the same** (RDS points it at
the new primary). The human does **nothing** to the database. The application
must still reconnect: drop dead connections, retry, and keep a short DNS TTL.
Check: `aws rds describe-events --source-identifier <prefix>-db --duration 30`.
