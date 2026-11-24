-- ============================================================================
-- 1. MATERIALS TO PARTS KITTED GAP (WITH VS WITHOUT SHORTAGE)
-- Membandingkan jeda waktu (median & rata-rata jam) dari 'Materials Availability Checked'
-- ke 'Parts Kitted' antara order yang mengalami supplier shortage dan yang tidak.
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
OR REPLACE TABLE pm_edges AS
WITH
  s AS (
    SELECT
      case_id,
      activity,
      "timestamp",
      activity_start_time,
      LEAD (activity) OVER w AS next_activity,
      LEAD (activity_start_time) OVER w AS next_start,
      LEAD ("timestamp") OVER w AS next_end
    FROM
      ev
    WINDOW
      w AS (
        PARTITION BY
          case_id
        ORDER BY
          "timestamp",
          activity_start_time,
          event_id
      )
  )
SELECT
  activity AS from_activity,
  next_activity AS to_activity,
  COUNT(*) AS frequency,
  COUNT(DISTINCT case_id) AS cases,
  ROUND(
    AVG(DATE_DIFF ('minute', "timestamp", next_end)) / 60.0,
    2
  ) AS avg_hours_end_to_end,
  ROUND(
    AVG(
      GREATEST (DATE_DIFF ('minute', "timestamp", next_start), 0)
    ) / 60.0,
    2
  ) AS avg_gap_hours_end_to_next_start
FROM
  s
WHERE
  next_activity IS NOT NULL
GROUP BY
  1,
  2;

WITH
  m AS (
    SELECT
      case_id,
      MAX("timestamp") FILTER (
        WHERE
          activity = 'Materials Availability Checked'
      ) AS t_mat,
      MAX("timestamp") FILTER (
        WHERE
          activity = 'Parts Kitted'
      ) AS t_kit,
      BOOL_OR (activity = 'Supplier Shortage Resolved') AS shortage
    FROM
      ev
    GROUP BY
      case_id
  )
SELECT
  CASE
    WHEN shortage THEN 'With shortage'
    ELSE 'Without shortage'
  END AS grp,
  COUNT(*) AS orders,
  ROUND(
    MEDIAN (DATE_DIFF ('minute', t_mat, t_kit)) / 60.0,
    2
  ) AS median_hours_mat_to_kit,
  ROUND(AVG(DATE_DIFF ('minute', t_mat, t_kit)) / 60.0, 2) AS avg_hours_mat_to_kit
FROM
  m
WHERE
  t_mat IS NOT NULL
  AND t_kit IS NOT NULL
GROUP BY
  1
ORDER BY
  1 DESC;

-- ============================================================================
-- 2. SHORTAGE RATE BY COMPLEXITY & MODEL
-- Menganalisis tingkat kejadian supplier shortage per kompleksitas case dan
-- model kendaraan pada order yang melewati pemeriksaan ketersediaan material.
-- ============================================================================
WITH
  sh AS (
    SELECT DISTINCT
      case_id
    FROM
      ev
    WHERE
      activity = 'Supplier Shortage Resolved'
  ),
  pass_mat AS (
    SELECT DISTINCT
      case_id
    FROM
      ev
    WHERE
      activity = 'Materials Availability Checked'
  )
SELECT
  k.case_complexity,
  COUNT(*) AS orders,
  COUNT(*) FILTER (
    WHERE
      k.case_id IN (
        SELECT
          case_id
        FROM
          sh
      )
  ) AS shortage_orders,
  ROUND(
    100.0 * COUNT(*) FILTER (
      WHERE
        k.case_id IN (
          SELECT
            case_id
          FROM
            sh
        )
    ) / COUNT(*),
    1
  ) AS shortage_rate_pct
FROM
  case_kpi k
WHERE
  k.case_id IN (
    SELECT
      case_id
    FROM
      pass_mat
  )
GROUP BY
  1
ORDER BY
  shortage_rate_pct DESC;

WITH
  sh AS (
    SELECT DISTINCT
      case_id
    FROM
      ev
    WHERE
      activity = 'Supplier Shortage Resolved'
  )
SELECT
  k.model_name,
  COUNT(*) AS orders,
  COUNT(*) FILTER (
    WHERE
      k.case_id IN (
        SELECT
          case_id
        FROM
          sh
      )
  ) AS shortage_orders,
  ROUND(
    100.0 * COUNT(*) FILTER (
      WHERE
        k.case_id IN (
          SELECT
            case_id
          FROM
            sh
        )
    ) / COUNT(*),
    1
  ) AS shortage_rate_pct
FROM
  case_kpi k
WHERE
  k.case_id IN (
    SELECT
      case_id
    FROM
      ev
    WHERE
      activity = 'Materials Availability Checked'
  )
GROUP BY
  1
ORDER BY
  shortage_rate_pct DESC;

-- ============================================================================
-- 3. DIRECT SHORTAGE RESOLUTION COST & FREQUENCY
-- Menghitung frekuensi kejadian, jumlah case terdampak, insidensi dari 205 order,
-- durasi rata-rata, serta biaya langsung penyelesaian shortage (EUR & IDR).
-- ============================================================================
SELECT
  COUNT(*) AS shortage_events,
  COUNT(DISTINCT case_id) AS shortage_cases,
  ROUND(100.0 * COUNT(DISTINCT case_id) / 205, 1) AS shortage_incidence_pct,
  ROUND(SUM(activity_total_cost), 2) AS direct_resolution_cost_eur,
  ROUND(AVG(activity_duration_minutes), 1) AS avg_resolution_min,
  ROUND(SUM(activity_total_cost) * 20052.255, 0) AS direct_cost_idr
FROM
  ev
WHERE
  activity = 'Supplier Shortage Resolved';

-- ============================================================================
-- 4. SHORTAGE VARIANT EDGES
-- Menampilkan transisi proses masuk dan keluar dari 'Supplier Shortage Resolved'
-- beserta frekuensi dan rata-rata durasi end-to-end pada jalur shortage.
-- ============================================================================
SELECT
  from_activity,
  to_activity,
  frequency,
  avg_hours_end_to_end
FROM
  pm_edges
WHERE
  from_activity = 'Supplier Shortage Resolved'
  OR to_activity = 'Supplier Shortage Resolved'
ORDER BY
  frequency DESC;

-- ============================================================================
-- 5. DELIVERED LEAD TIME & COST WITH VS WITHOUT SHORTAGE
-- Membandingkan lead time (median & rata-rata jam), biaya rata-rata, dan
-- kontribusi per case pada order Delivered berdasarkan status supplier shortage.
-- ============================================================================
WITH
  sh AS (
    SELECT DISTINCT
      case_id
    FROM
      ev
    WHERE
      activity = 'Supplier Shortage Resolved'
  )
SELECT
  CASE
    WHEN k.case_id IN (
      SELECT
        case_id
      FROM
        sh
    ) THEN 'With shortage'
    ELSE 'Without shortage'
  END AS grp,
  COUNT(*) AS delivered_cases,
  ROUND(MEDIAN (k.throughput_hours), 2) AS median_lead_time_h,
  ROUND(AVG(k.throughput_hours), 2) AS avg_lead_time_h,
  ROUND(AVG(k.cost_eur), 2) AS avg_cost_per_case_eur,
  ROUND(AVG(k.contribution_eur), 2) AS avg_contribution_eur
FROM
  case_kpi k
WHERE
  k.outcome = 'Completed (Delivered)'
GROUP BY
  1
ORDER BY
  1 DESC;