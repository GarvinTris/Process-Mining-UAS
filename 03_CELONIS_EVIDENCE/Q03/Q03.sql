-- ============================================================================
-- 1. BOTTLENECK EFFECT ON DELIVERED ORDERS (SURGE VS NORMAL)
-- Membandingkan throughput, waktu tunggu, biaya, kontribusi, dan korelasi
-- waiting time vs biaya pada order Delivered antara hari lonjakan (2025-04-28)
-- dan hari normal.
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

WITH
  f AS (
    SELECT
      k.*,
      CASE
        WHEN CAST(case_start AS DATE) = DATE '2025-04-28' THEN 'Surge'
        ELSE 'Normal'
      END AS grp
    FROM
      case_kpi k
    WHERE
      outcome = 'Completed (Delivered)'
  )
SELECT
  grp,
  COUNT(*) AS delivered,
  ROUND(AVG(throughput_hours) / 24.0, 2) AS avg_throughput_days,
  ROUND(MEDIAN (throughput_hours) / 24.0, 2) AS median_days,
  ROUND(AVG(wait_hours), 1) AS avg_wait_hours,
  ROUND(AVG(cost_eur), 2) AS avg_cost_eur,
  ROUND(AVG(contribution_eur), 2) AS avg_contribution_eur,
  ROUND(CORR(wait_hours, cost_eur), 3) AS corr_wait_vs_cost
FROM
  f
GROUP BY
  grp
ORDER BY
  grp;

-- ============================================================================
-- 2. ACTIVITY WAITING, PROCESSING & SLA LEADERBOARD
-- Menampilkan 12 aktivitas dengan total jam tunggu tertinggi beserta durasi
-- pemrosesan rata-rata, waktu tunggu rata-rata, serta jumlah dan rasio SLA.
-- ============================================================================
SELECT
  activity,
  COUNT(*) AS executions,
  ROUND(AVG(activity_duration_minutes), 1) AS avg_processing_min,
  ROUND(AVG(waiting_time_minutes), 1) AS avg_wait_min,
  ROUND(SUM(waiting_time_minutes) / 60.0, 1) AS total_wait_hours,
  COUNT(*) FILTER (
    WHERE
      sla_violation
  ) AS sla_violations,
  ROUND(
    100.0 * COUNT(*) FILTER (
      WHERE
        sla_violation
    ) / COUNT(*),
    1
  ) AS sla_rate_pct
FROM
  ev
GROUP BY
  activity
HAVING
  SUM(waiting_time_minutes) > 0
ORDER BY
  total_wait_hours DESC
LIMIT
  12;

-- ============================================================================
-- 3. PRODUCTION STAGES SUMMARY (STAMPING, WELDING, PAINTING, ASSEMBLY)
-- Merekap eksekusi, durasi pemrosesan rata-rata, total jam tunggu, dan
-- pelanggaran SLA per tahapan utama produksi kendaraan.
-- ============================================================================
SELECT
  CASE
    WHEN activity = 'Body Panels Stamped' THEN '1 Stamping'
    WHEN activity IN (
      'Body Welding Completed',
      'Body Dimensional Inspection'
    ) THEN '2 Welding'
    WHEN activity IN (
      'Surface Preparation Completed',
      'Primer Application Completed',
      'Color Coat Applied',
      'Paint Curing Completed',
      'Paint Defect Inspection',
      'Paint Rework Completed'
    ) THEN '3 Painting'
    WHEN activity IN (
      'Chassis Assembly Completed',
      'Powertrain Installed',
      'Electrical Harness Installed',
      'Interior Assembly Completed',
      'Software Configuration Loaded',
      'ADAS Calibration Completed',
      'Final Torque Verification'
    ) THEN '4 Assembly'
    ELSE NULL
  END AS stage,
  COUNT(*) AS executions,
  ROUND(AVG(activity_duration_minutes), 1) AS avg_processing_min,
  ROUND(SUM(waiting_time_minutes) / 60.0, 1) AS total_wait_hours,
  COUNT(*) FILTER (
    WHERE
      sla_violation
  ) AS sla_violations
FROM
  ev
GROUP BY
  1
HAVING
  stage IS NOT NULL
ORDER BY
  1;

-- ============================================================================
-- 4. SURGE VS OTHER DAYS WAITING & SLA CONTRIBUTION
-- Membandingkan kontribusi total jam tunggu dan pelanggaran SLA antara order
-- yang masuk pada tanggal lonjakan (28 Apr 2025) dengan hari lainnya.
-- ============================================================================
WITH
  f AS (
    SELECT
      case_id,
      CASE
        WHEN CAST(case_start AS DATE) = DATE '2025-04-28' THEN 'Surge 28 Apr 2025'
        ELSE 'Other days'
      END AS grp
    FROM
      case_kpi
  )
SELECT
  f.grp,
  COUNT(DISTINCT f.case_id) AS orders,
  ROUND(SUM(e.waiting_time_minutes) / 60.0, 1) AS wait_hours,
  ROUND(
    100.0 * SUM(e.waiting_time_minutes) / SUM(SUM(e.waiting_time_minutes)) OVER (),
    1
  ) AS pct_wait,
  COUNT(*) FILTER (
    WHERE
      e.sla_violation
  ) AS sla_violations,
  ROUND(
    100.0 * COUNT(*) FILTER (
      WHERE
        e.sla_violation
    ) / SUM(
      COUNT(*) FILTER (
        WHERE
          e.sla_violation
      )
    ) OVER (),
    1
  ) AS pct_sla
FROM
  f
  JOIN ev e USING (case_id)
GROUP BY
  f.grp
ORDER BY
  orders DESC;