#!/usr/bin/env python3
"""Synthetic data for a fictional refurbished-electronics company ("Brightline Refurb"): purchase orders from
vendors, devices received and moved through stages, and the people who scanned them. Entirely made up: no real
company, person, vendor or record. Built to be realistically messy (inconsistent model names, missing and duplicate
serials, late stage records) so the cleaning step is part of the project.

    python3 generate.py            -> data/receiving.db (SQLite) + data/raw_*.csv
"""
import csv
import os
import random
import sqlite3
from datetime import datetime, timedelta

import numpy as np

SEED = 1129
rng = np.random.default_rng(SEED)
random.seed(SEED)
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "data")

START = datetime(2026, 9, 1)
DAYS = 61                                     # Sep 1 - Oct 31
VENDORS = {                                   # name: (share of POs, true discrepancy rate, sloppy labels)
    "Apex ITAD": (0.30, 0.010, False),
    "Cobalt Recovery": (0.25, 0.015, False),
    "Delta Lease Returns": (0.20, 0.060, True),   # planted: counts off far more often, messy serials
    "Evergreen Asset": (0.15, 0.020, False),
    "Fulton Surplus": (0.10, 0.030, False),
}
MODELS = [("Laptop", "ThinkBook 14 G4", 0.22), ("Laptop", "Latitude 5430", 0.20), ("Laptop", "EliteBook 840 G8", 0.15),
          ("Desktop", "OptiPlex 7090", 0.12), ("Tablet", "Surface Pro 8", 0.10), ("Phone", "iPhone 12", 0.12),
          ("Monitor", "P2422H", 0.09)]
MESSY_NAMES = {"ThinkBook 14 G4": ["Thinkbook 14 gen 4", "THINKBOOK14G4", "ThinkBook14 G4"],
               "Latitude 5430": ["latitude 5430", "Lat 5430", "LATITUDE-5430"],
               "EliteBook 840 G8": ["Elitebook 840g8", "HP 840 G8"],
               "OptiPlex 7090": ["Optiplex 7090 SFF", "OPTIPLEX 7090"],
               "Surface Pro 8": ["surface pro8", "Surface Pro 8 (i5)"],
               "iPhone 12": ["IPHONE 12", "Iphone12"], "P2422H": ["Dell P2422H", "P2422-H"]}
STAGES = ["received", "sorted", "scanned", "graded", "stocked"]
WORKERS = {  # code: (start day index, base devices/hour when scanning)
    "W01": (0, 150), "W02": (0, 140), "W03": (0, 160), "W04": (0, 135), "W05": (0, 145),
    "W06": (25, 150), "W07": (25, 145),       # planted: two new hires start Sep 26, slow for ~2 weeks
}
GRADERS = 2                                   # planted bottleneck: grading capacity is fixed and lower


def pick(weights):
    return rng.choice(len(weights), p=np.array(weights) / sum(weights))


def worker_rate(code, day):
    start, base = WORKERS[code]
    weeks_in = (day - start) / 7
    ramp = 0.55 + 0.45 * min(1.0, max(0.0, weeks_in / 2.0))   # new people reach full speed after ~2 weeks
    return base * ramp


def main():
    os.makedirs(OUT, exist_ok=True)
    pos, devices, events = [], [], []
    po_n, dev_n = 16000, 0
    vendor_names = list(VENDORS)
    vendor_w = [VENDORS[v][0] for v in vendor_names]
    model_w = [m[2] for m in MODELS]
    grade_backlog = []                        # (ready_time, device_id)
    for day in range(DAYS):
        date = START + timedelta(days=day)
        if date.weekday() >= 5:
            continue
        # Mondays bring weekend deliveries: more POs (planted)
        n_po = int(rng.poisson(9 if date.weekday() == 0 else 5))
        working = [w for w, (s, _b) in WORKERS.items() if day >= s and rng.random() > 0.06]   # some absence
        for _ in range(n_po):
            po_n += 1
            vendor = vendor_names[pick(vendor_w)]
            expected = int(rng.integers(20, 160))
            disc_rate = VENDORS[vendor][1]
            # actual delivered count: usually equal; sometimes off by a few
            actual = expected
            if rng.random() < disc_rate * 6:
                actual = max(1, expected + int(rng.choice([-4, -3, -2, -1, 1, 2, 3])))
            arrive = date + timedelta(hours=7 + float(rng.uniform(0, 6)))
            pos.append({"po_number": "P%05d" % po_n, "vendor": vendor, "expected_count": expected,
                        "arrived_at": arrive.strftime("%Y-%m-%d %H:%M")})
            for i in range(actual):
                dev_n += 1
                cat, model, _w = MODELS[pick(model_w)]
                name = model
                sloppy = VENDORS[vendor][2]
                if rng.random() < (0.25 if sloppy else 0.06):
                    name = random.choice(MESSY_NAMES[model])
                serial = "S%09d" % int(rng.integers(10 ** 8, 10 ** 9))
                if rng.random() < (0.05 if sloppy else 0.008):
                    serial = ""                                   # missing serial
                elif devices and rng.random() < (0.012 if sloppy else 0.002):
                    serial = random.choice(devices[-200:])["serial"] or serial   # duplicate serial (data error)
                # work goes to people in proportion to their speed (faster scanners clear more)
                worker = random.choices(working, weights=[worker_rate(w, day) for w in working])[0] \
                    if working else "W01"
                # stage times: received -> sorted -> scanned depend on the scanner's speed and the hour
                t = arrive + timedelta(minutes=float(rng.exponential(25)))
                times = {"received": arrive, "sorted": t}
                scan_gap = 60.0 / worker_rate(worker, day) * float(rng.uniform(40, 120))
                t = t + timedelta(minutes=scan_gap)
                if t.hour >= 15:                                  # shift ends 15:00: waits for next morning
                    t = t + timedelta(hours=16)
                while t.weekday() >= 5:                           # nobody works weekends: Monday morning
                    t = t + timedelta(days=1)
                times["scanned"] = t
                grade_backlog.append((t, dev_n))
                devices.append({"device_id": dev_n, "po_number": "P%05d" % po_n, "category": cat,
                                "model_raw": name, "serial": serial, "scanned_by": worker})
                for stage in ("received", "sorted", "scanned"):
                    events.append({"device_id": dev_n, "stage": stage, "at": times[stage]})
        # grading: fixed capacity per day (planted bottleneck); oldest first
        grade_backlog.sort()
        capacity = int(GRADERS * 8 * rng.normal(31, 3))
        graded_today = 0
        keep = []
        for ready, dev in grade_backlog:
            if ready.date() <= date.date() and graded_today < capacity:
                g = max(ready, date + timedelta(hours=7)) + timedelta(minutes=float(rng.uniform(0, 470)))
                events.append({"device_id": dev, "stage": "graded", "at": g})
                stock = g + timedelta(hours=float(rng.exponential(5)))
                events.append({"device_id": dev, "stage": "stocked", "at": stock})
                graded_today += 1
            else:
                keep.append((ready, dev))
        grade_backlog = keep
    # messy: ~1.5% of events logged twice (scanner double-submit), a few with no timestamp
    dupes = [dict(e) for e in events if rng.random() < 0.015]
    events += dupes
    for e in events:
        if rng.random() < 0.002:
            e["at"] = None

    def iso(v):
        return v.strftime("%Y-%m-%d %H:%M:%S") if isinstance(v, datetime) else v

    for name, rows in (("purchase_orders", pos), ("devices", devices), ("stage_events", events)):
        with open(os.path.join(OUT, "raw_%s.csv" % name), "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0]))
            w.writeheader()
            for r in rows:
                w.writerow({k: iso(v) for k, v in r.items()})
    db = os.path.join(OUT, "receiving.db")
    if os.path.exists(db):
        os.remove(db)
    con = sqlite3.connect(db)
    con.executescript("""
    CREATE TABLE purchase_orders (po_number TEXT PRIMARY KEY, vendor TEXT, expected_count INTEGER, arrived_at TEXT);
    CREATE TABLE devices (device_id INTEGER PRIMARY KEY, po_number TEXT, category TEXT, model_raw TEXT,
                          serial TEXT, scanned_by TEXT);
    CREATE TABLE stage_events (device_id INTEGER, stage TEXT, at TEXT);
    """)
    con.executemany("INSERT INTO purchase_orders VALUES (:po_number,:vendor,:expected_count,:arrived_at)", pos)
    con.executemany("INSERT INTO devices VALUES (:device_id,:po_number,:category,:model_raw,:serial,:scanned_by)",
                    devices)
    con.executemany("INSERT INTO stage_events VALUES (:device_id,:stage,:at)",
                    [{"device_id": e["device_id"], "stage": e["stage"], "at": iso(e["at"])} for e in events])
    con.commit()
    print("POs %d, devices %d, stage events %d -> %s" % (len(pos), len(devices), len(events), db))


if __name__ == "__main__":
    main()
