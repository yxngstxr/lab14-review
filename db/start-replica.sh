#!/bin/sh
# Streaming replica: on an empty volume, clone the primary with pg_basebackup -R
# (writes standby.signal + primary_conninfo), then start as a hot standby.
set -e
PRIMARY_HOST=${PRIMARY_HOST:-db-primary}   # after a failover: the new primary
if [ ! -s "$PGDATA/PG_VERSION" ]; then
  echo "replica: waiting for $PRIMARY_HOST"
  until pg_isready -h "$PRIMARY_HOST" -U replicator -q; do sleep 1; done
  PGPASSWORD=$(cat /run/secrets/replicator_password) \
    pg_basebackup -h "$PRIMARY_HOST" -U replicator -D "$PGDATA" -R -X stream -c fast
  chmod 700 "$PGDATA"
  echo "replica: base backup done"
fi
exec postgres -c hot_standby=on
