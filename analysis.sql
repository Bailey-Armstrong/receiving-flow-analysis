-- Brightline Refurb receiving flow, Sep-Oct 2026 (synthetic data). SQLite.
-- Each block starts with "-- Q:" (the business question); run.py runs them in order and saves the results.

-- ============================================================================================================
-- STEP 1. DATA QUALITY AUDIT (what is wrong with the raw data before trusting any number)
-- ============================================================================================================

-- Q: audit | How dirty is the raw data?
SELECT 'stage events logged twice (same device, stage, time)' AS issue,
       (SELECT COUNT(*) FROM (SELECT device_id, stage, at, COUNT(*) c FROM stage_events
                              WHERE at IS NOT NULL GROUP BY 1, 2, 3 HAVING c > 1)) AS rows_affected
UNION ALL SELECT 'stage events with no timestamp', (SELECT COUNT(*) FROM stage_events WHERE at IS NULL)
UNION ALL SELECT 'devices with no serial', (SELECT COUNT(*) FROM devices WHERE serial = '' OR serial IS NULL)
UNION ALL SELECT 'serials used by more than one device',
       (SELECT COUNT(*) FROM (SELECT serial FROM devices WHERE serial <> '' GROUP BY serial HAVING COUNT(*) > 1))
UNION ALL SELECT 'distinct model spellings (raw)', (SELECT COUNT(DISTINCT model_raw) FROM devices);

-- ============================================================================================================
-- STEP 2. CLEAN VIEWS
-- ============================================================================================================

-- Q: clean | Clean views: one row per device per stage; model names normalised
DROP VIEW IF EXISTS events_clean;
CREATE VIEW events_clean AS
SELECT device_id, stage, MIN(at) AS at              -- double submits collapse to the first scan
FROM stage_events
WHERE at IS NOT NULL
GROUP BY device_id, stage;

DROP VIEW IF EXISTS devices_clean;
CREATE VIEW devices_clean AS
WITH k AS (
  SELECT d.*, REPLACE(REPLACE(REPLACE(REPLACE(LOWER(model_raw), ' ', ''), '-', ''), '(i5)', ''), 'sff', '') AS key
  FROM devices d)
SELECT device_id, po_number, category, scanned_by,
       NULLIF(serial, '') AS serial,
       CASE
         WHEN key LIKE '%thinkbook14%'            THEN 'ThinkBook 14 G4'
         WHEN key LIKE '%5430%'                   THEN 'Latitude 5430'
         WHEN key LIKE '%840%'                    THEN 'EliteBook 840 G8'
         WHEN key LIKE '%optiplex7090%'           THEN 'OptiPlex 7090'
         WHEN key LIKE '%surfacepro8%'            THEN 'Surface Pro 8'
         WHEN key LIKE '%iphone12%'               THEN 'iPhone 12'
         WHEN key LIKE '%p2422h%'                 THEN 'P2422H'
         ELSE model_raw END AS model
FROM k;
SELECT COUNT(DISTINCT model_raw) AS raw_spellings, COUNT(DISTINCT model) AS clean_models FROM devices_clean
JOIN devices USING (device_id);

-- ============================================================================================================
-- STEP 3. QUESTIONS
-- ============================================================================================================

-- Q: discrepancy_by_vendor | Which vendors' deliveries don't match the purchase order?
WITH counted AS (
  SELECT p.po_number, p.vendor, p.expected_count, COUNT(d.device_id) AS counted
  FROM purchase_orders p LEFT JOIN devices d USING (po_number)
  GROUP BY p.po_number)
SELECT vendor,
       COUNT(*)                                                    AS pos,
       SUM(counted <> expected_count)                              AS pos_off,
       ROUND(100.0 * SUM(counted <> expected_count) / COUNT(*), 1) AS pct_pos_off,
       SUM(ABS(counted - expected_count))                          AS devices_off
FROM counted
GROUP BY vendor
ORDER BY pct_pos_off DESC;

-- Q: data_errors_by_vendor | Where do missing and duplicate serials come from?
WITH dup AS (SELECT serial FROM devices_clean WHERE serial IS NOT NULL GROUP BY serial HAVING COUNT(*) > 1)
SELECT p.vendor,
       COUNT(*)                                                                   AS devices,
       ROUND(100.0 * SUM(d.serial IS NULL) / COUNT(*), 2)                         AS pct_no_serial,
       ROUND(100.0 * SUM(d.serial IN (SELECT serial FROM dup)) / COUNT(*), 2)     AS pct_dup_serial,
       ROUND(100.0 * SUM(raw.model_raw <> d.model) / COUNT(*), 1)                 AS pct_misspelled_model
FROM devices_clean d JOIN devices raw USING (device_id) JOIN purchase_orders p USING (po_number)
GROUP BY p.vendor
ORDER BY pct_no_serial DESC;

-- Q: stage_hours | How long does a device wait between stages? (median and 90th percentile, hours)
WITH pivot AS (
  SELECT device_id,
         MAX(CASE WHEN stage = 'received' THEN at END) AS received,
         MAX(CASE WHEN stage = 'scanned'  THEN at END) AS scanned,
         MAX(CASE WHEN stage = 'graded'   THEN at END) AS graded,
         MAX(CASE WHEN stage = 'stocked'  THEN at END) AS stocked
  FROM events_clean GROUP BY device_id),
gaps AS (
  SELECT 'received -> scanned' AS step, (julianday(scanned) - julianday(received)) * 24 AS h FROM pivot WHERE scanned IS NOT NULL
  UNION ALL SELECT 'scanned -> graded', (julianday(graded) - julianday(scanned)) * 24 FROM pivot WHERE graded IS NOT NULL
  UNION ALL SELECT 'graded -> stocked', (julianday(stocked) - julianday(graded)) * 24 FROM pivot WHERE stocked IS NOT NULL),
ranked AS (
  SELECT step, h, ROW_NUMBER() OVER (PARTITION BY step ORDER BY h) AS rn, COUNT(*) OVER (PARTITION BY step) AS n
  FROM gaps)
SELECT step,
       ROUND(MAX(CASE WHEN rn = CAST(n * 0.5 AS INT) THEN h END), 1) AS median_h,
       ROUND(MAX(CASE WHEN rn = CAST(n * 0.9 AS INT) THEN h END), 1) AS p90_h,
       MAX(n) AS devices
FROM ranked GROUP BY step
ORDER BY CASE step WHEN 'received -> scanned' THEN 1 WHEN 'scanned -> graded' THEN 2 ELSE 3 END;

-- Q: daily_flow | Scanned vs graded per day, and the grading backlog at the end of each day
WITH days AS (
  SELECT DATE(at) AS day,
         SUM(stage = 'scanned') AS scanned,
         SUM(stage = 'graded')  AS graded
  FROM events_clean WHERE STRFTIME('%w', at) NOT IN ('0', '6') GROUP BY DATE(at))
SELECT day, scanned, graded,
       SUM(scanned - graded) OVER (ORDER BY day ROWS UNBOUNDED PRECEDING) AS backlog_end_of_day
FROM days ORDER BY day;

-- Q: weekday_arrivals | Do some weekdays bring more work?
SELECT CASE STRFTIME('%w', p.arrived_at) WHEN '1' THEN '1 Mon' WHEN '2' THEN '2 Tue' WHEN '3' THEN '3 Wed'
                                         WHEN '4' THEN '4 Thu' WHEN '5' THEN '5 Fri' END AS weekday,
       COUNT(DISTINCT p.po_number)                         AS pos,
       COUNT(d.device_id)                                  AS devices,
       ROUND(1.0 * COUNT(d.device_id) / COUNT(DISTINCT DATE(p.arrived_at)), 0) AS devices_per_day
FROM purchase_orders p JOIN devices d USING (po_number)
GROUP BY 1 ORDER BY 1;

-- Q: scanner_ramp | How fast do the two scanners hired Sep 26 reach full speed? (share of the day's scans, by week)
WITH per_day AS (
  SELECT d.scanned_by, DATE(e.at) AS day, COUNT(*) AS n
  FROM devices_clean d JOIN events_clean e USING (device_id)
  WHERE e.stage = 'scanned' AND DATE(e.at) >= '2026-09-26' GROUP BY 1, 2),
grp AS (
  SELECT scanned_by, CASE WHEN scanned_by IN ('W06', 'W07') THEN 'new hires' ELSE 'experienced' END AS grp
  FROM (SELECT DISTINCT scanned_by FROM per_day))
SELECT g.grp,
       CAST((julianday(p.day) - julianday('2026-09-26')) / 7 AS INT) + 1 AS week_since_sep26,
       ROUND(AVG(p.n), 0) AS avg_devices_per_person_day
FROM per_day p JOIN grp g USING (scanned_by)
GROUP BY 1, 2 HAVING week_since_sep26 <= 5
ORDER BY 1, 2;

-- Q: backlog_age | On Oct 31, how long have the devices waiting for grading been waiting?
WITH waiting AS (
  SELECT s.device_id, s.at AS scanned_at
  FROM events_clean s
  WHERE s.stage = 'scanned'
    AND NOT EXISTS (SELECT 1 FROM events_clean g WHERE g.device_id = s.device_id AND g.stage = 'graded'))
SELECT CASE WHEN julianday('2026-10-31 15:00') - julianday(scanned_at) < 2 THEN '1: under 2 days'
            WHEN julianday('2026-10-31 15:00') - julianday(scanned_at) < 5 THEN '2: 2-5 days'
            WHEN julianday('2026-10-31 15:00') - julianday(scanned_at) < 10 THEN '3: 5-10 days'
            ELSE '4: 10+ days' END AS waiting_for,
       COUNT(*) AS devices
FROM waiting GROUP BY 1 ORDER BY 1;
