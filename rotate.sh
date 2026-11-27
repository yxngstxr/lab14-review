#!/usr/bin/env bash
# Rotate a database password with no restart:
#   1) ALTER ROLE on the current primary (new logins need the new password)
#   2) rewrite the secret file IN PLACE (same inode -> the bind mount sees it at once)
# Usage: ./rotate.sh app|replicator|postgres
# The value is never printed.
set -euo pipefail
role=${1:?usage: ./rotate.sh app|replicator|postgres}
case $role in
  app)        file=secrets/app_db_password.txt ;;
  replicator) file=secrets/replicator_password.txt ;;
  postgres)   file=secrets/postgres_password.txt ;;
  *) echo "unknown role $role"; exit 2 ;;
esac
db=$(cat config/db_host)
t() { date -u +%T.%N | cut -c1-12; }

new=$(openssl rand -hex 16)
echo "$(t) rotating '$role' on $db (inode of $file: $(stat -c %i "$file"))"
docker compose exec -T "$db" psql -q -U postgres -v ON_ERROR_STOP=1 \
  -c "ALTER ROLE $role PASSWORD '$new'"
echo "$(t) step 1 done: ALTER ROLE"
printf '%s\n' "$new" > "$file"        # '>' truncates and rewrites the same file
echo "$(t) step 2 done: $file rewritten (inode: $(stat -c %i "$file"))"

if [ "$role" = replicator ]; then
  # the standby keeps its connection; a reconnect would need the new password
  other=$([ "$db" = db-primary ] && echo db-replica || echo db-primary)
  conninfo=$(docker compose exec -T "$other" psql -tA -U postgres -c "SHOW primary_conninfo" \
    | sed -E "s/password=[^ ]*/password=$new/")
  docker compose exec -T "$other" psql -q -U postgres \
    -c "ALTER SYSTEM SET primary_conninfo = '${conninfo//\'/\'\'}'" -c "SELECT pg_reload_conf()" >/dev/null
  echo "$(t) step 3 done: primary_conninfo on $other updated and reloaded"
fi
