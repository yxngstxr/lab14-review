#!/usr/bin/env bash
# Automatic failover: 3 failed checks of the primary in a row = promote the replica.
#   1) check db-primary every second (pg_isready from the replica, hard 1 s timeout)
#   2) after 3 failures in a row: promote db-replica (pg_promote, waits until done)
#   3) repoint the fleet: rewrite config/db_host in place (web + writer read it)
# Every step prints a UTC timestamp. Run it from the project directory.
set -uo pipefail
t() { date -u +%T.%N | cut -c1-12; }

fails=0
echo "$(t) watching db-primary"
while true; do
  # 'timeout 1' is needed: pg_isready -t 1 limits the connect, NOT the DNS lookup,
  # and the name of a dead container takes 5-10 s to fail (found in run 1)
  if timeout 1 docker compose exec -T db-replica pg_isready -h db-primary -t 1 -q; then
    fails=0
  else
    fails=$((fails + 1))
    echo "$(t) primary check failed ($fails/3)"
  fi
  if [ "$fails" -ge 3 ]; then
    echo "$(t) DECISION: primary is down, promoting db-replica"
    # pg_promote(wait => true) returns only when the replica accepts writes
    if [ "$(docker compose exec -T db-replica psql -U postgres -tAc 'SELECT pg_promote(true, 30)')" != "t" ]; then
      echo "$(t) ERROR: promote failed, NOT repointing"; exit 1
    fi
    echo "$(t) promoted: db-replica in recovery = $(docker compose exec -T db-replica \
      psql -U postgres -tAc 'SELECT pg_is_in_recovery()')"
    echo db-replica > config/db_host
    echo "$(t) repointed: config/db_host = $(cat config/db_host)"
    echo "$(t) done. The old primary must NOT come back as a primary (see RUNBOOK.md)"
    break
  fi
  sleep 1
done
