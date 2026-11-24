-- ============================================================================
-- 1. FACILITY TYPE WAITING VS PROCESSING
-- Membandingkan jam pemrosesan, jam tunggu, rasio wait-to-process, dan rata-rata
-- tunggu per tipe fasilitas produksi untuk mengidentifikasi hambatan sel kerja.
-- ============================================================================
CREATE
OR REPLACE TABLE ev AS
SELECT
  *
FROM
  read_csv (
    '**/01_DATA/cleaned/celonis_event_log_clean.csv',
    header = true
  );

CREATE
OR REPLACE VIEW ev_seq AS
SELECT
  *,
  ROW_NUMBER() OVER (
    PARTITION BY
      case_id
    ORDER BY
      "timestamp",
      activity_start_time,
      event_id
  ) AS step_no
FROM
  ev;

CREATE
OR REPLACE VIEW case_outcome AS
SELECT
  case_id,
  CASE
    WHEN BOOL_OR (activity = 'Production Scrapped') THEN 'Scrapped'
    WHEN BOOL_OR (activity = 'Order Cancelled') THEN 'Cancelled'
    WHEN BOOL_OR (activity = 'Vehicle Delivered') THEN 'Completed (Delivered)'
    ELSE 'Other'
  END AS outcome
FROM
  ev
GROUP BY
  case_id;

CREATE
OR REPLACE VIEW case_kpi AS
SELECT
  e.case_id,
  o.outcome,
  MIN(e.activity_start_time) AS case_start,
  MAX(e."timestamp") AS case_end,
  DATE_DIFF (
    'minute',
    MIN(e.activity_start_time),
    MAX(e."timestamp")
  ) / 60.0 AS throughput_hours,
  COUNT(*) AS n_events,
  SUM(e.activity_total_cost) AS cost_eur,
  SUM(e.revenue_allocated) AS revenue_eur,
  SUM(e.revenue_allocated) - SUM(e.activity_total_cost) AS contribution_eur,
  SUM(e.waiting_time_minutes) / 60.0 AS wait_hours,
  COUNT(*) FILTER (
    WHERE
      e.sla_violation
  ) AS sla_violations,
  MAX(e.case_complexity) AS case_complexity,
  MAX(e.model_name) AS model_name,
  MAX(e.case_priority) AS case_priority
FROM
  ev e
  JOIN case_outcome o USING (case_id)
GROUP BY
  e.case_id,
  o.outcome;

CREATE
OR REPLACE VIEW case_path AS
SELECT
  case_id,
  LIST (
    activity
    ORDER BY
      "timestamp",
      activity_start_time,
      event_id
  ) AS path
FROM
  ev
GROUP BY
  case_id;

CREATE
OR REPLACE VIEW variant_rank AS
SELECT
  ROW_NUMBER() OVER (
    ORDER BY
      COUNT(*) DESC,
      MIN(case_id)
  ) AS variant_no,
  path,
  COUNT(*) AS n_cases
FROM
  case_path
GROUP BY
  path;

CREATE
OR REPLACE VIEW case_variant AS
SELECT
  c.case_id,
  v.variant_no,
  v.n_cases AS variant_cases
FROM
  case_path c
  JOIN variant_rank v USING (path);

CREATE
OR REPLACE VIEW case_business_variant AS
SELECT
  case_id,
  CASE
    WHEN BOOL_OR (activity = 'Order Cancelled') THEN '6. Cancelled after validation'
    WHEN BOOL_OR (activity = 'Production Scrapped') THEN '5. Scrapped after test'
    WHEN NOT BOOL_OR (activity = 'Final Quality Gate Approved')
    AND BOOL_OR (activity = 'Vehicle Delivered') THEN '7. Delivered WITHOUT Final Quality Gate (control breach)'
    WHEN BOOL_OR (activity = 'Authorized Sales Credit') THEN '4. Delivered + Sales Credit'
    WHEN BOOL_OR (
      activity IN (
        'Paint Rework Completed',
        'Vehicle Defect Rectified'
      )
    ) THEN '3. Delivered with genuine rework'
    WHEN BOOL_OR (activity = 'Supplier Shortage Resolved') THEN '2. Delivered with supplier shortage'
    ELSE '1. Standard full delivery'
  END AS business_variant
FROM
  ev
GROUP BY
  case_id;

CREATE
OR REPLACE TABLE facility_master AS
SELECT
  *
FROM
  read_csv ('**/01_DATA/facility_master.csv', header = true);

SELECT
  f.facility_type,
  COUNT(DISTINCT e.facility_id) AS n_units,
  COUNT(*) AS executions,
  ROUND(SUM(e.activity_duration_minutes) / 60.0, 1) AS processing_hours,
  ROUND(SUM(e.waiting_time_minutes) / 60.0, 1) AS waiting_hours,
  ROUND(
    SUM(e.waiting_time_minutes) / NULLIF(SUM(e.activity_duration_minutes), 0),
    2
  ) AS wait_to_process_ratio,
  ROUND(AVG(e.waiting_time_minutes), 1) AS avg_wait_min
FROM
  ev e
  JOIN facility_master f USING (facility_id)
GROUP BY
  f.facility_type
ORDER BY
  waiting_hours DESC
LIMIT
  10;

-- ============================================================================
-- 2. PARALLELISM VS RESOURCE CONFLICTS
-- Memeriksa tumpang tindih waktu aktivitas pada case yang sama (paralelisme sah)
-- serta potensi bentrok pada fasilitas dan slot tugas pegawai yang sama.
-- ============================================================================
SELECT
  COUNT(*) AS overlapping_pairs_same_case
FROM
  ev a
  JOIN ev b ON a.case_id = b.case_id
  AND a.event_id < b.event_id
  AND a.activity_start_time < b.activity_end_time
  AND b.activity_start_time < a.activity_end_time;

SELECT
  COUNT(*) AS overlapping_pairs_same_facility
FROM
  ev a
  JOIN ev b ON a.facility_id = b.facility_id
  AND a.facility_id IS NOT NULL
  AND a.event_id < b.event_id
  AND a.activity_start_time < b.activity_end_time
  AND b.activity_start_time < a.activity_end_time;

SELECT
  COUNT(*) AS overlapping_pairs_same_employee
FROM
  ev a
  JOIN ev b ON a.employee_id = b.employee_id
  AND a.event_id < b.event_id
  AND a.activity_start_time < b.activity_end_time
  AND b.activity_start_time < a.activity_end_time;

-- ============================================================================
-- 3. TOP WAITING RESOURCES LEADERBOARD
-- Menampilkan 10 resource dengan akumulasi menit tunggu tertinggi beserta tipe
-- resource, peran pegawai, jumlah eksekusi, dan rata-rata waktu tunggu.
-- ============================================================================
SELECT
  resource_id,
  MAX(resource_type) AS resource_type,
  MAX(employee_role) AS role,
  COUNT(*) AS executions,
  ROUND(AVG(waiting_time_minutes), 1) AS avg_wait_min,
  ROUND(SUM(waiting_time_minutes), 0) AS total_wait_min
FROM
  ev
GROUP BY
  resource_id
ORDER BY
  total_wait_min DESC
LIMIT
  10;

-- ============================================================================
-- 4. SURGE QUEUE BY TIME SLOT (28-30 APR 2025)
-- Menghitung jumlah order yang masih mengantre (ready <= slot <= start) pada
-- interval 6 jam di stasiun utama saat periode lonjakan 28-30 April 2025.
-- ============================================================================
WITH
  t AS (
    SELECT
      activity,
      activity_ready_time,
      activity_start_time
    FROM
      ev
    WHERE
      waiting_time_minutes > 0
  )
SELECT
  STRFTIME (h.hr, '%Y-%m-%d %H:00') AS hour_slot,
  t.activity,
  COUNT(*) AS queued_orders
FROM
  t,
  (
    SELECT
      UNNEST (
        GENERATE_SERIES (
          TIMESTAMP '2025-04-28 08:00',
          TIMESTAMP '2025-04-30 08:00',
          INTERVAL 6 HOUR
        )
      ) AS hr
  ) AS h
WHERE
  t.activity_ready_time <= h.hr
  AND t.activity_start_time > h.hr
  AND t.activity IN (
    'Body Panels Stamped',
    'Primer Application Completed',
    'Color Coat Applied',
    'Chassis Assembly Completed'
  )
GROUP BY
  1,
  2
ORDER BY
  1,
  3 DESC;

-- ============================================================================
-- 5. OVERALL WAITING VS PROCESSING RATIO
-- Meringkas total menit tunggu dan pemrosesan seluruh event log beserta rasio
-- wait-to-process dan pangsa waktu tunggu terhadap total waktu aktif/tunggu.
-- ============================================================================
SELECT
  ROUND(SUM(waiting_time_minutes), 0) AS total_wait_min,
  ROUND(SUM(activity_duration_minutes), 0) AS total_processing_min,
  ROUND(
    SUM(waiting_time_minutes) / SUM(activity_duration_minutes),
    4
  ) AS wait_to_process_ratio,
  ROUND(
    100.0 * SUM(waiting_time_minutes) / (
      SUM(waiting_time_minutes) + SUM(activity_duration_minutes)
    ),
    2
  ) AS wait_share_pct
FROM
  ev;