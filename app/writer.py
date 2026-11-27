"""The writer: inserts one note per second and logs every committed id.

The log line "wrote id=N" is printed only AFTER the commit returned, so the log is
the list of rows the application believes are safely stored (used for the RPO).

Both the DB host and the password are read again on every (re)connect, so a
repoint of config/db_host and a password rotation need no restart.
(Lab 14, Task 1: the practice version read the password once at start-up and
could not reconnect after a rotation.)
"""
import time
from datetime import datetime, timezone

import psycopg


def read(path: str) -> str:
    with open(path) as f:
        return f.read().strip()


def ts() -> str:
    return datetime.now(timezone.utc).strftime("%H:%M:%S.%f")[:12]


def connect():
    host = read("/config/db_host")
    conn = psycopg.connect(host=host, dbname="app", user="app", password=read("/run/secrets/app_db_password"),
                           connect_timeout=1, autocommit=True,
                           application_name="writer")
    print(f"{ts()} connected to {host}", flush=True)
    return conn


def main():
    conn = None
    while True:
        try:
            if conn is None:
                conn = connect()
            row = conn.execute("INSERT INTO notes (body) VALUES (%s) RETURNING id",
                               (f"order at {ts()}",)).fetchone()
            print(f"{ts()} wrote id={row[0]}", flush=True)
        except Exception as e:  # noqa: BLE001
            print(f"{ts()} write failed: {str(e).splitlines()[0][:120]}", flush=True)
            try:
                if conn is not None:
                    conn.close()
            except Exception:  # noqa: BLE001
                pass
            conn = None
        time.sleep(1)


if __name__ == "__main__":
    main()
