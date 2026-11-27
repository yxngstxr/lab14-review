#!/bin/sh
# Runs once, on an empty data directory: app role, replication role, the notes table.
set -e
APP_PW=$(cat /run/secrets/app_db_password)
REPL_PW=$(cat /run/secrets/replicator_password)

psql -v ON_ERROR_STOP=1 -U postgres -d app <<SQL
CREATE ROLE app LOGIN PASSWORD '$APP_PW';
CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD '$REPL_PW';
CREATE TABLE notes (
  id         bigserial PRIMARY KEY,
  body       text        NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE notes OWNER TO app;
SQL

# the standby connects with the replication protocol
echo "host replication replicator all scram-sha-256" >> "$PGDATA/pg_hba.conf"
