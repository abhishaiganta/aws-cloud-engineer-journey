#!/usr/bin/env python3
"""Steady request loop for measuring downtime during cutovers and drills.

    probe.py http://<alb>/health --rate 5 --duration 600 --out run.csv

Every request is logged (UTC time, HTTP status, latency, version/commit from
/health). At the end it prints: total, non-200 count, error windows, and when
the answering build changed. Stdlib only. Ctrl-C stops early and still prints
the summary.
"""
import argparse, csv, json, signal, sys, threading, time, urllib.request, urllib.error
from datetime import datetime, timezone


def now():
    return datetime.now(timezone.utc)


def one(url, timeout):
    t0 = time.perf_counter()
    build = ""
    try:
        with urllib.request.urlopen(url, timeout=timeout) as r:
            body = r.read()
            code = r.status
            try:
                j = json.loads(body)
                if isinstance(j, dict) and "version" in j:
                    build = f'{j.get("version")}/{j.get("commit", "")}'
            except ValueError:
                pass
    except urllib.error.HTTPError as e:
        code = e.code
    except Exception as e:  # timeouts, resets, DNS
        code = 0
        build = type(e).__name__
    return code, (time.perf_counter() - t0) * 1000, build


def main():
    p = argparse.ArgumentParser()
    p.add_argument("url")
    p.add_argument("--rate", type=float, default=5, help="requests per second")
    p.add_argument("--duration", type=float, default=300, help="seconds (0 = until Ctrl-C)")
    p.add_argument("--timeout", type=float, default=3)
    p.add_argument("--out", default=None)
    p.add_argument("--quiet", action="store_true")
    a = p.parse_args()

    rows, lock, stop = [], threading.Lock(), threading.Event()
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    signal.signal(signal.SIGTERM, lambda *_: stop.set())

    def worker(t):
        code, ms, build = one(a.url, a.timeout)
        with lock:
            rows.append((t, code, ms, build))
        if not a.quiet and code != 200:
            print(f"{t.isoformat(timespec='milliseconds')} {code} {build}", flush=True)

    start = time.monotonic()
    i = 0
    last_build = None
    while not stop.is_set():
        if a.duration and time.monotonic() - start >= a.duration:
            break
        threading.Thread(target=worker, args=(now(),), daemon=True).start()
        i += 1
        with lock:
            if rows and rows[-1][3] and rows[-1][1] == 200 and rows[-1][3] != last_build:
                if not a.quiet:
                    print(f"{rows[-1][0].isoformat(timespec='seconds')} now answering: {rows[-1][3]}", flush=True)
                last_build = rows[-1][3]
        time.sleep(max(0, start + i / a.rate - time.monotonic()))
    time.sleep(a.timeout + 0.5)

    rows.sort()
    if a.out:
        with open(a.out, "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["utc", "status", "latency_ms", "build"])
            for t, c, ms, b in rows:
                w.writerow([t.isoformat(timespec="milliseconds"), c, f"{ms:.1f}", b])

    bad = [r for r in rows if r[1] != 200]
    print("\n==== probe summary ====")
    print(f"url        {a.url}")
    if rows:
        print(f"window     {rows[0][0].isoformat(timespec='seconds')} -> {rows[-1][0].isoformat(timespec='seconds')}")
    print(f"requests   {len(rows)}")
    print(f"non-200    {len(bad)} ({(100 * len(bad) / max(1, len(rows))):.2f}%)")
    if bad:
        # group consecutive failures into windows
        wins, cur = [], [bad[0]]
        for r in bad[1:]:
            if (r[0] - cur[-1][0]).total_seconds() <= 2.5 / a.rate + 1:
                cur.append(r)
            else:
                wins.append(cur); cur = [r]
        wins.append(cur)
        for w in wins:
            secs = (w[-1][0] - w[0][0]).total_seconds()
            codes = sorted({str(r[1]) for r in w})
            print(f"  errors   {w[0][0].isoformat(timespec='seconds')} -> {w[-1][0].isoformat(timespec='seconds')}"
                  f"  ({len(w)} req, {secs:.1f}s, codes {','.join(codes)})")
    lat = sorted(r[2] for r in rows if r[1] == 200)
    if lat:
        print(f"latency    p50 {lat[len(lat)//2]:.0f} ms, p95 {lat[int(len(lat)*0.95)-1]:.0f} ms, max {lat[-1]:.0f} ms")
    builds = []
    for t, c, _, b in rows:
        if c == 200 and b and (not builds or builds[-1][1] != b):
            builds.append((t, b))
    for t, b in builds:
        print(f"build      {t.isoformat(timespec='milliseconds')} first answered by {b}")
    sys.exit(0)


if __name__ == "__main__":
    main()
