#!/usr/bin/env bash
# What a user sees: one request every 0.5 s, one line per request.
#   ./watch.sh http://localhost:8080/          (Ctrl-C prints the totals)
# A request is "ok" only if the shop answered 200 AND the page says db=ok.
#   failed  = no answer / not 200 (the user sees an error page)
#   db_down = the page loaded but says db=DOWN (the user can't order)
URL=${1:-http://localhost:8080/}
ok=0; failed=0; dbdown=0
summary() {
  echo "--- requests=$((ok + failed + dbdown)) ok=$ok failed=$failed db_down=$dbdown"
  exit 0
}
trap summary INT TERM
while true; do
  ts=$(date -u +%T.%N | cut -c1-12)
  out=$(curl -s -m 2 -w ' HTTP=%{http_code}' "$URL")
  code=${out##*HTTP=}
  line=$(grep -o 'zone=[^ ]* host=[^ ]* db=[^ ]* notes=[^ ]* dbhost=[^ ]*' <<<"$out")
  if [ "$code" != "200" ]; then
    failed=$((failed + 1)); echo "$ts FAIL http=$code"
  elif [[ "$out" == *"db=ok"* ]]; then
    ok=$((ok + 1)); echo "$ts ok   $line"
  else
    dbdown=$((dbdown + 1)); echo "$ts DOWN $line"
  fi
  sleep 0.5
done
