#!/usr/bin/env python3
"""Linux release measurements against a disposable SQLite database and loopback RSS server."""
import argparse
import http.client
import json
import os
from pathlib import Path
import secrets
import signal
import socket
import sqlite3
import subprocess
import tempfile
import threading
import time
from contextlib import closing, contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def rss(port, feed, cycle=0):
    count = 1000 if feed == 101 else 10
    items = "".join(
        f"<item><guid>{feed}-{i}</guid><title>Article {i}</title>"
        f"<link>http://127.0.0.1:{port}/{feed}/{i}</link>"
        "<pubDate>Mon, 01 Jun 2026 00:00:00 GMT</pubDate>"
        "<description>Local test article</description></item>"
        for i in range(cycle, count + cycle)
    )
    return (f'<rss version="2.0"><channel><title>Feed {feed}</title>'
            f'<link>http://127.0.0.1:{port}/</link>{items}</channel></rss>').encode()


class Origin(ThreadingHTTPServer):
    request_queue_size = 128

    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.pages = {f"/{n}": rss(self.server_port, n) for n in range(1, 101)}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        body = self.server.pages.get(self.path, b"")
        self.send_response(200 if body else 404)
        self.send_header("Content-Type", "application/rss+xml")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def seed(db, token, port, feeds):
    with closing(sqlite3.connect(db)) as con, con:
        con.execute("""INSERT INTO users (id, username, password_hash, created_at, updated_at)
                       VALUES (1, 'profile', '', 1, 1)""")
        con.execute("""INSERT INTO categories (id, user_id, title, position, created_at, updated_at)
                       VALUES (1, 1, 'Profile', 0, 1, 1)""")
        con.execute("""INSERT INTO api_keys (user_id, token, description, created_at)
                       VALUES (1, ?, 'Local', 1)""", (token,))
        con.executemany("""INSERT INTO feeds (id, user_id, category_id, url, next_check_at, created_at, updated_at)
                           VALUES (?, 1, 1, ?, ?, 1, 1)""",
                        [(i, f"http://127.0.0.1:{port}/{i}", 1 if i <= 100 else 4102444800)
                         for i in range(1, feeds + 1)])


def corpus(db):
    with closing(sqlite3.connect(db)) as con, con:
        con.execute("""WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<100000)
                       INSERT INTO entries (user_id, feed_id, hash, title, created_at, updated_at, published_at)
                       SELECT 1, 1+i%100, 'seed-'||i,
                           CASE WHEN i%1000=0 THEN 'needle match' WHEN i%10=0 THEN 'match'
                           ELSE 'other' END, 1700000000+i, 1700000000+i, 1700000000+i FROM n""")


def check(db, expected):
    with closing(sqlite3.connect(db)) as con:
        count, hashes = con.execute("SELECT count(*), count(DISTINCT hash) FROM entries").fetchone()
        errors = con.execute("SELECT sum(parsing_error_count) FROM feeds").fetchone()[0]
        if count != expected or hashes != count or errors:
            raise RuntimeError((count, expected, errors))
        if con.execute("PRAGMA quick_check").fetchone() != ("ok",):
            raise RuntimeError("SQLite integrity failure")
        if con.execute("PRAGMA foreign_key_check").fetchone():
            raise RuntimeError("Foreign key failure")
        con.execute("INSERT INTO entries_fts(entries_fts, rank) VALUES('integrity-check', 1)")


def cli(binary, env, command):
    start = time.monotonic()
    p = subprocess.run([binary, command], env=env, capture_output=True, text=True, timeout=120)
    if p.returncode:
        raise RuntimeError(p.stderr[-500:])
    return round(1000 * (time.monotonic() - start), 2)


def cpu(pid):
    fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
    return sum(map(int, fields[11:13])) / os.sysconf("SC_CLK_TCK")


def wal_bytes(db):
    wal = Path(str(db) + "-wal")
    return wal.stat().st_size if wal.exists() else 0


def sample(pid, db):
    lines = Path(f"/proc/{pid}/status").read_text().splitlines()
    fields = dict(line.split(":", 1) for line in lines)
    rss = int(fields["VmRSS"].split()[0])
    peak = int(fields["VmHWM"].split()[0])
    return dict(rss_kib=rss, peak_kib=peak, db_bytes=db.stat().st_size,
                wal_bytes=wal_bytes(db), fds=len(os.listdir(f"/proc/{pid}/fd")))


@contextmanager
def serve(binary, env):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        addr = f"127.0.0.1:{sock.getsockname()[1]}"
    p = subprocess.Popen([binary, "serve"], env=dict(env, LISTEN_ADDR=addr), stdout=subprocess.DEVNULL)
    client = http.client.HTTPConnection(addr, timeout=90)
    try:
        for _ in range(300):
            if p.poll() is not None:
                raise RuntimeError(f"Server exited with {p.returncode}")
            try:
                client.request("GET", "/readiness")
                if client.getresponse().read() == b"OK":
                    break
            except OSError:
                client.close()
            time.sleep(.05)
        else:
            raise TimeoutError("No readiness response")
        yield p.pid, client
    finally:
        client.close()
        p.send_signal(signal.SIGTERM)
        try:
            p.wait(30)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
            raise
    if p.returncode:
        raise RuntimeError(f"Shutdown failed with {p.returncode}")


def request(client, token, path, expected=None):
    start = time.monotonic()
    client.request("PUT" if expected is None else "GET", "/v1/" + path, headers={"X-Auth-Token": token})
    response = client.getresponse()
    body = response.read()
    elapsed = round(1000 * (time.monotonic() - start), 2)
    if response.status != (204 if expected is None else 200):
        raise RuntimeError((path, response.status, body[:200]))
    if path == "entries/1":
        if json.loads(body)["id"] != 1:
            raise RuntimeError((path, response.status, body[:200]))
    elif expected is not None:
        data = json.loads(body)
        entries = data["entries"]
        if data["total"] != expected or len(entries) != 50 or len({e["id"] for e in entries}) != 50:
            raise RuntimeError((path, response.status, data.get("total"), expected))
    return elapsed


def profile(binary, directory, cycles, origin, legacy, feeds):
    token = secrets.token_hex(32)
    db = directory / "reader.db"
    env = dict(DATABASE_URL=str(db), FETCHER_ALLOW_PRIVATE_NETWORKS="true", LOG_LEVEL="error",
               POLLING_FREQUENCY="60", BATCH_SIZE="100", WORKER_POOL_SIZE="16", PATH=os.defpath)
    cli(binary, env, "migrate")
    seed(db, token, origin.server_port, feeds)
    refresh = cli(binary, env, "refresh")
    check(db, 1000)
    empty = cli(binary, env, "refresh")
    corpus(db)
    results = {"binary": binary.name, "feeds": feeds, "bytes": binary.stat().st_size, "refresh_ms": refresh,
               "empty_ms": empty, "cycles": []}
    with serve(binary, env) as (pid, client):
        start = cpu(pid)
        time.sleep(2)
        results["idle_cpu_s"] = round(cpu(pid) - start, 3)
        results["idle"] = sample(pid, db)
        start = cpu(pid)
        wall = time.monotonic()
        for i in range(cycles):
            origin.pages["/101"] = rss(origin.server_port, 101, i)
            row = {"cycle": i, "large_ms": request(client, token, "feeds/101/refresh")}
            row["page_ms"] = request(client, token, "entries?limit=50&status=unread", 102000+i)
            row["single_ms"] = request(client, token, "entries/1", 1)
            row.update(sample(pid, db))
            results["cycles"].append(row)
        results["active_wall_s"] = round(time.monotonic() - wall, 3)
        results["active_cpu_s"] = round(cpu(pid) - start, 3)
        start = cpu(pid)
        results["search"] = []
        for _ in range(5):
            times = {}
            for term, count in [("needle", 100), ("match", 10000)]:
                expected = 102000+cycles-1 if legacy else count
                ms = request(client, token, "entries?limit=50&search="+term, expected)
                if not legacy:
                    times[term] = ms
            if not legacy:
                results["search"].append(times)
        results["search_cpu_s"] = None if legacy else round(cpu(pid) - start, 3)
        results["final"] = sample(pid, db)
    results["shutdown_wal_bytes"] = wal_bytes(db)
    check(db, 102000 + cycles - 1)
    results["closed_bytes"] = db.stat().st_size
    return results


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path, nargs="+")
    parser.add_argument("--cycles", type=int, default=12)
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--legacy", type=Path, help="which binary predates REST search (60641b8)")
    parser.add_argument("--feeds", type=int, default=101, help="subscriptions, including idle feeds")
    args = parser.parse_args()
    if args.feeds < 101:
        parser.error("the workload requires at least 101 feeds")
    if args.cycles < 1 or args.runs < 1:
        parser.error("cycles and runs must be positive")
    with Origin() as origin:
        threading.Thread(target=origin.serve_forever, daemon=True).start()
        for run in range(args.runs):
            offset = run % len(args.binary)
            for binary in args.binary[offset:] + args.binary[:offset]:
                with tempfile.TemporaryDirectory() as temp:
                    result = profile(binary.resolve(), Path(temp), args.cycles, origin, binary == args.legacy, args.feeds)
                    print(json.dumps(result), flush=True)
        origin.shutdown()
