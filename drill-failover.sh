#!/usr/bin/env bash
# Failover drill (Task 3): watch.sh + failover.sh run, then the primary is killed.
# Measures: RTO (kill -> first db=ok in watch.sh), what users saw, and the RPO
# (rows the writer reported as written that are NOT in the new primary).
# Reset before a second run:
#   docker compose down -v && echo db-primary > config/db_host && docker compose up -d
set -uo pipefail
dir=${LOGDIR:-/tmp}; run=${RUN:-1}
wlog=$dir/t3_run${run}_watch.log; flog=$dir/t3_run${run}_failover.log
t() { date -u +%T.%N | cut -c1-12; }

echo "$(t) db_host=$(cat config/db_host); replication: $(docker compose exec -T db-primary \
  psql -U postgres -tAc "SELECT state || '/' || sync_state FROM pg_stat_replication")"
./watch.sh http://localhost:8080/ > "$wlog" 2>&1 & w=$!
./failover.sh > "$flog" 2>&1 & f=$!
sleep 8
tk=$(t); echo "$tk EVENT kill db-primary"; docker compose kill db-primary >/dev/null 2>&1
wait $f
sleep 6
kill $w; wait $w 2>/dev/null
echo "--- failover.sh:"; sed 's/^/    /' "$flog"

echo "--- users (watch.sh) around the failure:"
LC_ALL=C awk -v tk="$tk" '$1 >= tk {print $1, $2, $5, $7}' "$wlog" | uniq -c -f1 \
  | awk '{printf "    %3d x from %s  %s %s %s\n", $1, $2, $3, $4, $5}'
first_ok=$(LC_ALL=C awk -v tk="$tk" '$1 > tk && $2 == "ok" {print $1; exit}' "$wlog")
rto=$(LC_ALL=C awk -v a="$tk" -v b="$first_ok" 'BEGIN{split(a,x,":"); split(b,y,":");
  printf "%.1f", (y[1]*3600+y[2]*60+y[3])-(x[1]*3600+x[2]*60+x[3])}')
tail -1 "$wlog"

# RPO: every id the writer logged as committed BEFORE the kill, checked in the new primary
ids=$(docker compose logs --no-log-prefix writer | LC_ALL=C awk -v tk="$tk" \
  '$1 < tk && /wrote id=/ {sub("id=","",$3); print $3}' | tail -300 | paste -sd, -)
n_rep=$(tr ',' '\n' <<<"$ids" | wc -l)
n_found=$(docker compose exec -T db-replica psql -U postgres -d app -tAc \
  "SELECT count(*) FROM notes WHERE id IN ($ids)")
last_ok=$(docker compose logs --no-log-prefix writer | LC_ALL=C awk -v tk="$tk" '$1 < tk && /wrote/' | tail -1)
first_after=$(docker compose logs --no-log-prefix writer | LC_ALL=C awk -v tk="$tk" '$1 > tk && /wrote/' | head -1)
echo "--- writer: last write before kill: $last_ok"
echo "            first write after:      $first_after"
echo "=== RUN $run: kill=$tk  first db=ok=$first_ok  RTO=${rto}s  RPO: $((n_rep - n_found)) of the last $n_rep reported rows missing in the new primary"
