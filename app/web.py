"""Narxoz Shop web server (one per zone).

GET /        -> one line: zone, db state, number of notes, which DB host, time
GET /health  -> 200 "ok" (the load balancer only checks that the web process is alive)

The DB address (/config/db_host) and the password (/run/secrets/app_db_password)
are read from files on EVERY request, so a repoint or a password rotation needs
no restart.
"""
import os
import socket
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import psycopg

ZONE = os.environ.get("ZONE", "?")
HOST = socket.gethostname()


def read(path: str) -> str:
    with open(path) as f:
        return f.read().strip()


def db_state():
    db_host = read("/config/db_host")
    try:
        with psycopg.connect(host=db_host, dbname="app", user="app",
                             password=read("/run/secrets/app_db_password"),
                             connect_timeout=1) as conn:
            n = conn.execute("SELECT count(*) FROM notes").fetchone()[0]
        return db_host, "ok", n, ""
    except Exception as e:  # noqa: BLE001 - the page shows any DB error
        return db_host, "DOWN", "-", str(e).splitlines()[0][:120]


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/health":
            body = "ok\n"
        else:
            db_host, state, n, err = db_state()
            now = datetime.now(timezone.utc).strftime("%H:%M:%S")
            body = (f"Narxoz Shop | zone={ZONE} host={HOST} db={state} notes={n} "
                    f"dbhost={db_host} checked {now}")
            if err:
                body += f" error={err}"
            body += "\n"
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):  # keep the container log quiet
        pass


if __name__ == "__main__":
    print(f"web zone={ZONE} listening on :8000", flush=True)
    ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
