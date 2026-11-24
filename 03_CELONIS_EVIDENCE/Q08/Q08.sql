-- ============================================================================
-- 1. CAPACITY OPTIONS COMPARISON (RESCHEDULING, OVERTIME & EQUIPMENT)
-- Membandingkan skenario kapasitas (S0, A60, B2, C1, C3) dari hasil simulasi
-- terhadap jam tunggu, pelanggaran SLA, pengurangan waiting/SLA, dan biaya 24 bulan.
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
OR REPLACE TABLE emp AS
SELECT
  *
FROM
  read_csv ('**/01_DATA/employee_master.csv', header = true);

CREATE
OR REPLACE TABLE sim AS
SELECT
  *
FROM
  read_csv (
    '**/05_FINANCIAL/capacity_simulation_results.csv',
    header = true
  );

WITH
  ot AS (
    SELECT
      50 * 1.5 * (
        2 * AVG(hourly_cost_eur) FILTER (
          WHERE
            employee_role = 'Paint Technician'
        ) + AVG(hourly_cost_eur) FILTER (
          WHERE
            employee_role = 'Press Operator'
        ) + AVG(hourly_cost_eur) FILTER (
          WHERE
            employee_role = 'Assembly Technician'
        )
      ) AS overtime_cost
    FROM
      emp
  ),
  cost AS (
    SELECT
      'S0' AS scenario_id,
      0.0 AS add_cost_24m
    UNION ALL
    SELECT
      'A60',
      3000 + 1000
    UNION ALL
    SELECT
      'B2',
      (
        SELECT
          overtime_cost
        FROM
          ot
      )
    UNION ALL
    SELECT
      'C1',
      1500000 * 2 / 10.0
    UNION ALL
    SELECT
      'C3',
      (1500000 + 2500000 + 1800000) * 2 / 10.0
  )
SELECT
  s.scenario_id,
  s.option_group,
  s.description,
  s.wait_hours,
  s.sla_violations,
  ROUND(100.0 * (2967 - s.wait_hours) / 2967, 1) AS wait_reduction_pct,
  316 - s.sla_violations AS sla_violations_avoided,
  ROUND(c.add_cost_24m, 0) AS additional_cost_24m_eur
FROM
  sim s
  JOIN cost c USING (scenario_id)
ORDER BY
  s.scenario_id;

-- ============================================================================
-- 2. COST EFFICIENCY PER SLA VIOLATION AVOIDED
-- Menghitung efisiensi biaya 24 bulan per pelanggaran SLA yang berhasil dihindari
-- untuk tiap opsi kapasitas beserta catatan terkait incremental revenue.
-- ============================================================================
WITH
  ot AS (
    SELECT
      50 * 1.5 * (
        2 * AVG(hourly_cost_eur) FILTER (
          WHERE
            employee_role = 'Paint Technician'
        ) + AVG(hourly_cost_eur) FILTER (
          WHERE
            employee_role = 'Press Operator'
        ) + AVG(hourly_cost_eur) FILTER (
          WHERE
            employee_role = 'Assembly Technician'
        )
      ) AS c
    FROM
      emp
  ),
  x AS (
    SELECT
      'A60 Rescheduling (takt 60 mnt)' AS option,
      4000.0 AS cost,
      316 - 0 AS avoided
    UNION ALL
    SELECT
      'B2 Overtime staffing',
      (
        SELECT
          c
        FROM
          ot
      ),
      316 - 317
    UNION ALL
    SELECT
      'C1 +1 Paint Booth',
      300000.0,
      316 - 289
    UNION ALL
    SELECT
      'C3 +Press +Paint +Chassis',
      1160000.0,
      316 - 244
  )
SELECT
  option,
  ROUND(cost, 0) AS additional_cost_24m_eur,
  avoided AS sla_violations_avoided,
  CASE
    WHEN avoided > 0 THEN ROUND(cost / avoided, 0)
  END AS eur_per_sla_avoided,
  'incremental revenue = 0 (tidak ada bukti demand tak terlayani di dataset)' AS note
FROM
  x;