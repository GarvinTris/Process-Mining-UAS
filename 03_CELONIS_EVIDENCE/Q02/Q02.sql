-- ============================================================================
-- 1. NON-DELIVERED COST SUMMARY (EUR & IDR)
-- Menghitung total biaya order tanpa penjualan kendaraan (Scrapped + Cancelled),
-- porsinya terhadap total biaya, serta konversi biaya Scrap ke IDR (kurs 20.052,255).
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

SELECT
  ROUND(
    SUM(cost_eur) FILTER (
      WHERE
        outcome IN ('Scrapped', 'Cancelled')
    ),
    2
  ) AS cost_no_sales_eur,
  ROUND(SUM(cost_eur), 2) AS total_cost_eur,
  ROUND(
    100.0 * SUM(cost_eur) FILTER (
      WHERE
        outcome IN ('Scrapped', 'Cancelled')
    ) / SUM(cost_eur),
    2
  ) AS pct_of_total_cost,
  ROUND(
    SUM(cost_eur) FILTER (
      WHERE
        outcome = 'Scrapped'
    ),
    2
  ) AS scrap_cost_eur,
  ROUND(
    SUM(cost_eur) FILTER (
      WHERE
        outcome = 'Cancelled'
    ),
    2
  ) AS cancel_cost_eur,
  ROUND(
    SUM(cost_eur) FILTER (
      WHERE
        outcome = 'Scrapped'
    ) * 20052.255,
    0
  ) AS scrap_cost_idr
FROM
  case_kpi;

-- ============================================================================
-- 2. FINANCIAL PERFORMANCE BY OUTCOME
-- Membandingkan jumlah order, total biaya, porsi biaya, revenue, kontribusi,
-- dan rata-rata biaya per order untuk Completed, Scrapped, dan Cancelled.
-- ============================================================================
SELECT
  outcome,
  COUNT(*) AS orders,
  ROUND(SUM(cost_eur), 2) AS total_cost_eur,
  ROUND(
    100.0 * SUM(cost_eur) / SUM(SUM(cost_eur)) OVER (),
    2
  ) AS pct_of_total_cost,
  ROUND(SUM(revenue_eur), 2) AS total_revenue_eur,
  ROUND(SUM(contribution_eur), 2) AS contribution_eur,
  ROUND(AVG(cost_eur), 2) AS avg_cost_per_order
FROM
  case_kpi
GROUP BY
  outcome
ORDER BY
  total_cost_eur DESC;

-- ============================================================================
-- 3. SCRAP COST BY MODEL & COMPLEXITY
-- Menguraikan jumlah order Scrapped dan akumulasi biaya scrap berdasarkan
-- kombinasi model kendaraan serta tingkat kompleksitas case.
-- ============================================================================
SELECT
  k.model_name,
  k.case_complexity,
  COUNT(*) AS scrapped_orders,
  ROUND(SUM(k.cost_eur), 2) AS scrap_cost_eur
FROM
  case_kpi k
WHERE
  outcome = 'Scrapped'
GROUP BY
  1,
  2
ORDER BY
  scrap_cost_eur DESC;

-- ============================================================================
-- 4. SCRAPPED COST STRUCTURE BREAKDOWN
-- Merinci komposisi biaya hangus pada order Scrapped (material, labor,
-- equipment, overhead, total, dan persentase biaya material).
-- ============================================================================
SELECT
  ROUND(SUM(e.material_cost), 2) AS material,
  ROUND(SUM(e.labor_cost), 2) AS labor,
  ROUND(SUM(e.equipment_cost), 2) AS equipment,
  ROUND(SUM(e.overhead_cost), 2) AS overhead,
  ROUND(SUM(e.activity_total_cost), 2) AS total,
  ROUND(
    100.0 * SUM(e.material_cost) / SUM(e.activity_total_cost),
    1
  ) AS material_pct
FROM
  ev e
  JOIN case_outcome o USING (case_id)
WHERE
  o.outcome = 'Scrapped';