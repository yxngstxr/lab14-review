#!/usr/bin/env bash
# Restore the newest dump (Task 4) and switch the app to it, with timestamps.
#   1) restore the dump into a NEW database app_restored (owned by the app role)
#   2) count rows, show the newest row (= the restore point)
#   3) switch: block new connections to app, kick old ones, then
#      app -> app_broken (kept for forensics), app_restored -> app
# Usage: ./restore.sh [backups/app_XXXX.dump]   (default: the newest dump)
set -euo pipefail
dump=${1:-$(ls -1t backups/app_*.dump | head -1)}
db=$(cat config/db_host)
t() { date -u +%T.%N | cut -c1-12; }
psqlp() { docker compose exec -T "$db" psql -U postgres -v ON_ERROR_STOP=1 "$@"; }

echo "$(t) restoring $dump into $db/app_restored"
psqlp -q -c "DROP DATABASE IF EXISTS app_restored" -c "CREATE DATABASE app_restored OWNER app"
docker compose exec -T "$db" pg_restore -U postgres -d app_restored --no-owner --role=app < "$dump"
echo "$(t) restore done: $(psqlp -d app_restored -tA -c \
  "SELECT count(*) || ' rows, newest row ' || coalesce(max(created_at)::time(0)::text, '-') || ' UTC' FROM notes")"

echo "$(t) switching app -> app_broken, app_restored -> app"
psqlp -q <<'SQL'
ALTER DATABASE app ALLOW_CONNECTIONS false;
SELECT count(pg_terminate_backend(pid, 5000)) AS kicked FROM pg_stat_activity
 WHERE datname = 'app' AND pid <> pg_backend_pid();
ALTER DATABASE app RENAME TO app_broken;
ALTER DATABASE app_restored RENAME TO app;
SQL
echo "$(t) switched: the app now reads the restored data"
