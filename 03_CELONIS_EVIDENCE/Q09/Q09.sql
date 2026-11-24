-- ============================================================================
-- 1. MATERIAL PLANNING COST-BENEFIT (LEAN VS BUFFER)
-- Mengevaluasi estimasi pengurangan shortage High complexity ke target 12%
-- (hard savings vs upper-bound savings), biaya program, dan net benefit.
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
  hi AS (
    SELECT
      COUNT(*) AS orders,
      COUNT(*) FILTER (
        WHERE
          k.case_id IN (
            SELECT
              case_id
            FROM
              ev
            WHERE
              activity = 'Supplier Shortage Resolved'
          )
      ) AS shortage
    FROM
      case_kpi k
    WHERE
      k.case_complexity = 'High'
      AND k.case_id IN (
        SELECT
          case_id
        FROM
          ev
        WHERE
          activity = 'Materials Availability Checked'
      )
  ),
  avoid AS (
    SELECT
      orders * (1.0 * shortage / orders - 0.12) AS avoided_cases
    FROM
      hi
  ),
  unit AS (
    SELECT
      (
        SELECT
          SUM(activity_total_cost) / COUNT(*)
        FROM
          ev
        WHERE
          activity = 'Supplier Shortage Resolved'
      ) AS hard_per_case,
      (
        SELECT
          AVG(cost_eur) FILTER (
            WHERE
              case_id IN (
                SELECT
                  case_id
                FROM
                  ev
                WHERE
                  activity = 'Supplier Shortage Resolved'
              )
          ) - AVG(cost_eur) FILTER (
            WHERE
              case_id NOT IN (
                SELECT
                  case_id
                FROM
                  ev
                WHERE
                  activity = 'Supplier Shortage Resolved'
              )
          )
        FROM
          case_kpi
        WHERE
          outcome = 'Completed (Delivered)'
      ) AS upper_per_case
  ),
  opt AS (
    SELECT
      'LEAN: BOM pre-check + alert pemasok' AS program,
      3000.0 AS impl,
      1000.0 AS opex
    UNION ALL
    SELECT
      'BUFFER: kontrak call-off + stok pengaman',
      8000.0,
      60000 * 0.12 * 2
  )
SELECT
  o.program,
  ROUND(a.avoided_cases, 1) AS avoided_shortage_cases,
  ROUND(a.avoided_cases * u.hard_per_case, 0) AS hard_savings_eur,
  ROUND(a.avoided_cases * u.upper_per_case, 0) AS upper_bound_savings_eur,
  o.impl + o.opex AS program_cost_eur,
  ROUND(
    a.avoided_cases * u.hard_per_case - o.impl - o.opex,
    0
  ) AS net_hard_eur,
  ROUND(
    a.avoided_cases * u.upper_per_case - o.impl - o.opex,
    0
  ) AS net_upper_eur
FROM
  opt o
  CROSS JOIN avoid a
  CROSS JOIN unit u;

-- ============================================================================
-- 2. DELIVERED LEAD TIME DISTRIBUTION BY SHORTAGE
-- Membandingkan persentil lead time (p25, median, p75, p90 dalam jam) pada
-- order Delivered antara kelompok yang mengalami shortage dan yang tidak.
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
  COUNT(*) AS delivered,
  ROUND(QUANTILE_CONT (k.throughput_hours, 0.25), 1) AS p25_h,
  ROUND(MEDIAN (k.throughput_hours), 1) AS median_h,
  ROUND(QUANTILE_CONT (k.throughput_hours, 0.75), 1) AS p75_h,
  ROUND(QUANTILE_CONT (k.throughput_hours, 0.9), 1) AS p90_h
FROM
  case_kpi k
WHERE
  k.outcome = 'Completed (Delivered)'
GROUP BY
  1
ORDER BY
  1 DESC;

-- ============================================================================
-- 3. SHORTAGE BASELINE BY CASE COMPLEXITY
-- Menghitung jumlah order, order shortage, dan tingkat insidensi shortage per
-- tingkat kompleksitas pada order yang melewati Materials Availability Checked.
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
      ev
    WHERE
      activity = 'Materials Availability Checked'
  )
GROUP BY
  1
ORDER BY
  shortage_rate_pct DESC;