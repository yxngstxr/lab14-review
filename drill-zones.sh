#!/usr/bin/env bash
# Zone drill (Task 2): watch.sh runs the whole time; kill zone a, then zone b.
# Prints the events, what users saw around each kill, and the totals.
set -uo pipefail
log=${LOG:-/tmp/lab14-zone-drill.log}
t() { date -u +%T.%N | cut -c1-12; }

docker compose start web-a web-b web-c >/dev/null 2>&1; sleep 4
./watch.sh http://localhost:8080/ > "$log" 2>&1 &
w=$!
sleep 5
ta=$(t); echo "$ta EVENT kill zone a"; docker compose kill web-a >/dev/null 2>&1
sleep 10
tb=$(t); echo "$tb EVENT kill zone b"; docker compose kill web-b >/dev/null 2>&1
sleep 10
kill $w; wait $w 2>/dev/null

echo "--- slow requests (> 0.9 s since the previous one):"
LC_ALL=C awk 'NR>1 && $1 ~ /^[0-9]/ {split(p,a,":"); split($1,b,":");
  d=(b[2]*60+b[3])-(a[2]*60+a[3]); if (d>0.9) printf "    %s -> %s  %.2fs  %s\n", p, $1, d, $3}
  $1 ~ /^[0-9]/ {p=$1}' "$log"
echo "--- who answered (requests per zone):"
LC_ALL=C awk -v ta="$ta" -v tb="$tb" '$1 ~ /^[0-9]/ && match($0, /zone=[a-c]/) {
  ph = ($1 < ta) ? "1 all zones up    " : ($1 < tb) ? "2 zone a killed   " : "3 zones a+b killed"
  z[ph] = z[ph] " " substr($0, RSTART+5, 1); n[ph]++ }
  END { for (ph in n) { split(z[ph], l, " "); delete c; s = "";
          for (i in l) c[l[i]]++; for (k in c) s = s " " k "=" c[k];
          print "    " ph ":" s } }' "$log" | sort
tail -1 "$log"
echo "--- web containers now:"
docker compose ps -a --format '    {{.Service}}: {{.State}}' | grep web
