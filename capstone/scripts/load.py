#!/usr/bin/env python3
"""Simple concurrent HTTP load generator (stdlib only) to push task CPU up.

    load.py http://<host>/properties --concurrency 40 --duration 300

Uses keep-alive connections, one per thread. Prints requests/s every 10s.
"""
import argparse, http.client, threading, time, urllib.parse


def main():
    p = argparse.ArgumentParser()
    p.add_argument("url")
    p.add_argument("--concurrency", type=int, default=40)
    p.add_argument("--duration", type=float, default=300)
    a = p.parse_args()
    u = urllib.parse.urlsplit(a.url)
    path = u.path + ("?" + u.query if u.query else "")
    port = u.port or 80
    stop = time.monotonic() + a.duration
    count = [0, 0]  # ok, errors
    lock = threading.Lock()

    def worker():
        conn = None
        while time.monotonic() < stop:
            try:
                if conn is None:
                    conn = http.client.HTTPConnection(u.hostname, port, timeout=5)
                conn.request("GET", path)
                r = conn.getresponse(); r.read()
                with lock:
                    count[0 if r.status == 200 else 1] += 1
            except Exception:
                with lock:
                    count[1] += 1
                conn = None
                time.sleep(0.2)

    ts = [threading.Thread(target=worker, daemon=True) for _ in range(a.concurrency)]
    for t in ts:
        t.start()
    last, t0 = 0, time.monotonic()
    while time.monotonic() < stop:
        time.sleep(10)
        with lock:
            ok, err = count
        print(f"{time.strftime('%H:%M:%S', time.gmtime())}Z  {(ok - last) / 10:.0f} req/s  ok={ok} err={err}", flush=True)
        last = ok
    for t in ts:
        t.join(timeout=6)
    print(f"done: {count[0]} ok, {count[1]} errors in {time.monotonic() - t0:.0f}s")


if __name__ == "__main__":
    main()
