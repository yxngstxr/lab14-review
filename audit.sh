#!/usr/bin/env bash
# Security audit of the lab14ha stack. Exit 1 = at least one check failed.
# Run it from the project directory:  ./audit.sh
set -uo pipefail
fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS  $1"; else echo "FAIL  $1 (got: $2)"; fail=1; fi; }

# 1. the database is not published on the host
check "db-primary publishes no port" "$(docker inspect $(docker compose ps -q db-primary) \
  --format '{{json .HostConfig.PortBindings}}')" "{}"

# 2. nothing on the host answers on 5432 (proof from the outside, not from the config)
if timeout 1 bash -c 'exec 3<>/dev/tcp/127.0.0.1/5432' 2>/dev/null; then open=open; else open=closed; fi
check "host port 5432 is closed" "$open" "closed"

# 3. no password in any container's environment
check "no PASSWORD= in any container's environment" "$(docker inspect $(docker compose ps -q) \
  --format '{{json .Config.Env}}' | grep -c 'PASSWORD=')" 0

# 4. the web servers don't run as root
for svc in $(docker compose ps --services | grep '^web-'); do
  check "$svc does not run as root" "$(docker compose exec -T "$svc" id -u)" "10001"
done

# 5. nothing under secrets/ or .env is tracked by git
check "secrets/ and .env not tracked by git" "$(git ls-files secrets .env 2>/dev/null | wc -l)" 0

# 6. ... and never were: not in any commit of any branch
check "secrets/ and .env never in git history" \
  "$(git log --all --oneline -- secrets .env 2>/dev/null | wc -l)" 0

exit $fail
