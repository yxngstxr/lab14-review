#!/bin/sh
# Backup loop (Task 4): pg_dump -Fc of the "app" database every INTERVAL seconds into
# /backups, keep only the newest KEEP dumps. Reads db_host and the password on every
# run, so it follows a failover and a password rotation.
INTERVAL=${INTERVAL:-120}
KEEP=${KEEP:-5}
while true; do
  host=$(cat /config/db_host)
  f=/backups/app_$(date -u +%Y%m%dT%H%M%SZ).dump
  if PGPASSWORD=$(cat /run/secrets/app_db_password) \
       pg_dump -h "$host" -U app -d app -Fc -f "$f.part"; then
    mv "$f.part" "$f"            # only complete dumps get the .dump name
    echo "$(date -u +%T) dump ok   $f ($(wc -c < "$f") bytes) from $host"
  else
    rm -f "$f.part"
    echo "$(date -u +%T) dump FAILED from $host"
  fi
  ls -1t /backups/app_*.dump 2>/dev/null | tail -n +$((KEEP + 1)) | xargs -r rm -f
  sleep "$INTERVAL"
done
