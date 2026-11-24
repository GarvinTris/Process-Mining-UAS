-- ============================================================================
-- 1. REWORK BASELINE & AVOIDABLE COST
-- Menyusun tabel baseline biaya rework tercatat per komponen korektif beserta
-- asumsi porsi avoidable dan estimasi biaya avoidable dalam EUR.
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
OR REPLACE TABLE q07_baseline AS
SELECT
  'Paint Rework Completed' AS component,
  ROUND(SUM(activity_total_cost), 2) AS recorded_cost_eur,
  0.70 AS avoidable_share
FROM
  ev
WHERE
  activity = 'Paint Rework Completed'
UNION ALL
SELECT
  'Vehicle Defect Rectified',
  ROUND(SUM(activity_total_cost), 2),
  0.50
FROM
  ev
WHERE
  activity = 'Vehicle Defect Rectified'
UNION ALL
SELECT
  'Repeated Dynamic Road Test',
  ROUND(SUM(activity_total_cost), 2),
  0.50
FROM
  ev
WHERE
  activity = 'Dynamic Road Test'
  AND rework_flag;

SELECT
  *,
  ROUND(recorded_cost_eur * avoidable_share, 2) AS avoidable_cost_eur
FROM
  q07_baseline;

-- ============================================================================
-- 2. LEAN VS FULL PROGRAM CONTRIBUTION IMPACT (20% REDUCTION)
-- Mensimulasikan penurunan 20% rework avoidable untuk program LEAN dan FULL,
-- menghitung penghematan langsung, biaya program, net benefit (EUR & IDR),
-- serta proyeksi profit contribution (as-is vs to-be).
-- ============================================================================
WITH
  base AS (
    SELECT
      SUM(revenue_allocated) - SUM(activity_total_cost) AS as_is_contribution
    FROM
      ev
  ),
  sav AS (
    SELECT
      0.20 * SUM(recorded_cost_eur * avoidable_share) AS gross_savings
    FROM
      q07_baseline
  ),
  insp AS (
    SELECT
      8 * 196 * SUM(labor_cost + equipment_cost + overhead_cost) / SUM(activity_duration_minutes) AS extra_inspection_cost
    FROM
      ev
    WHERE
      activity = 'Paint Defect Inspection'
  ),
  opt AS (
    SELECT
      'LEAN: standard work + checklist + Pareto' AS program,
      2500.0 AS impl_cost,
      1000.0 AS opex
    FROM
      sav
    UNION ALL
    SELECT
      'FULL: SPC / inline paint checkpoint',
      15000.0,
      (
        SELECT
          extra_inspection_cost
        FROM
          insp
      )
  )
SELECT
  o.program,
  ROUND(s.gross_savings, 2) AS direct_savings_eur,
  o.impl_cost,
  ROUND(o.opex, 2) AS additional_opex_eur,
  ROUND(s.gross_savings - o.impl_cost - o.opex, 2) AS net_benefit_eur,
  ROUND(b.as_is_contribution, 2) AS as_is_contribution_eur,
  ROUND(
    b.as_is_contribution + s.gross_savings - o.impl_cost - o.opex,
    2
  ) AS to_be_contribution_eur,
  ROUND(
    (s.gross_savings - o.impl_cost - o.opex) * 20052.255,
    0
  ) AS net_benefit_idr
FROM
  opt o
  CROSS JOIN sav s
  CROSS JOIN base b;

-- ============================================================================
-- 3. SENSITIVITY ANALYSIS (10%, 20%, 30% REDUCTION)
-- Menguji sensitivitas penghematan biaya rework pada tingkat reduksi 10%, 20%,
-- dan 30% (berbasis porsi avoidable vs 100%) serta net benefit program LEAN.
-- ============================================================================
WITH
  r AS (
    SELECT
      SUM(recorded_cost_eur) AS tot,
      SUM(recorded_cost_eur * avoidable_share) AS av
    FROM
      q07_baseline
  )
SELECT
  t.red AS reduction_rate,
  ROUND(0.0 + t.red * r.av, 2) AS savings_base_shares,
  ROUND(t.red * r.tot, 2) AS savings_if_100pct_avoidable,
  ROUND(t.red * r.av - 3500, 2) AS net_lean_eur
FROM
  r,
  (
    VALUES
      (0.10),
      (0.20),
      (0.30)
  ) AS t (red)
ORDER BY
  1;