-- ============================================================================
-- 1. EXECUTIVE DECISION MATRIX
-- Memeringkat seluruh opsi intervensi (R1, R2, Q07-Q09) berdasarkan net benefit
-- (EUR & IDR), biaya implementasi, skor risiko cacat, dan kelayakan eksekusi.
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
  m AS (
    SELECT
      *
    FROM
      (
        VALUES
          (
            'R1  Scrap containment (relaunch + checkpoint pasca-harness)',
            101975.00,
            17000.0,
            4,
            3,
            'Manfaat +-97% dari kebijakan relaunch & retensi 70%; pilot 3 bln'
          ),
          (
            'R2  Paket lean (release smoothing takt 60 mnt + lean rework)',
            -681.58,
            7500.0,
            5,
            5,
            'Impas; SLA 316 -> 0 (simulasi); tanpa capex; tidak menyentuh quality gate'
          ),
          (
            'Q07 Lean rework saja (-20%)',
            2929.42,
            3500.0,
            5,
            5,
            'Net positif kecil; avoidable share = asumsi'
          ),
          (
            'Q07 Full SPC/inline paint',
            -13547.64,
            19977.06,
            3,
            3,
            'Negatif; biaya > penghematan maks'
          ),
          (
            'Q08 Overtime staffing',
            -13953.00,
            13953.0,
            5,
            4,
            'Tidak efektif: bottleneck = fasilitas, bukan staf (wait 2.967 -> 2.950 jam)'
          ),
          (
            'Q08 +1 Paint Booth (C1)',
            -300000.00,
            300000.0,
            4,
            2,
            'Net sangat negatif; SLA hanya 316 -> 289'
          ),
          (
            'Q09 Lean material pre-check',
            -2747.00,
            4000.0,
            4,
            4,
            'Net hard negatif; manfaat hanya jika asosiasi biaya bersifat kausal'
          )
      ) AS t (
        option,
        net_benefit_eur,
        implementation_cost_eur,
        defect_risk_score,
        feasibility_score,
        comment
      )
  )
SELECT
  RANK() OVER (
    ORDER BY
      net_benefit_eur DESC
  ) AS rank_by_net,
  option,
  net_benefit_eur,
  ROUND(net_benefit_eur * 20052.255, 0) AS net_benefit_idr,
  implementation_cost_eur,
  defect_risk_score,
  feasibility_score,
  comment
FROM
  m
ORDER BY
  rank_by_net;

-- ============================================================================
-- 2. SCENARIO ARITHMETIC & CONSISTENCY AUDIT
-- Memverifikasi konsistensi perhitungan kontribusi antara event log bersih dan
-- tabel scenario_comparison.csv, selisih delta R1, serta implied revenue relaunch.
-- ============================================================================
WITH
  s AS (
    SELECT
      *
    FROM
      read_csv (
        '**/05_FINANCIAL/scenario_comparison.csv',
        header = true
      )
  ),
  d AS (
    SELECT
      SUM(revenue_allocated) AS rev,
      SUM(activity_total_cost) AS cost
    FROM
      ev
  )
SELECT
  ROUND(d.rev - d.cost, 2) AS contribution_from_clean_log,
  (
    SELECT
      ROUND(contribution_eur, 2)
    FROM
      s
    WHERE
      scenario LIKE 'As-Is%'
  ) AS contribution_in_csv,
  (
    SELECT
      ROUND(
        contribution_eur - (
          SELECT
            contribution_eur
          FROM
            s
          WHERE
            scenario LIKE 'No-Action%'
        ) - delta_vs_no_action_eur,
        2
      )
    FROM
      s
    WHERE
      scenario LIKE 'To-Be R1: %'
  ) AS r1_delta_check_should_be_0,
  (
    SELECT
      ROUND(
        (
          revenue_eur - (
            SELECT
              revenue_eur
            FROM
              s
            WHERE
              scenario LIKE 'No-Action%'
          )
        ) / (14 * 0.70),
        2
      )
    FROM
      s
    WHERE
      scenario LIKE 'To-Be R1: %'
  ) AS implied_revenue_per_relaunched_vehicle,
  ROUND(d.rev / 182, 2) AS avg_revenue_per_delivered_vehicle
FROM
  d;

-- ============================================================================
-- 3. SCENARIO COMPARISON (AS-IS VS NO-ACTION VS TO-BE IN EUR & IDR)
-- Membandingkan revenue, biaya, kontribusi, dan selisih terhadap skenario
-- No-Action dalam satuan EUR maupun IDR berdasarkan kurs acuan di exchange_rate.csv.
-- ============================================================================
CREATE
OR REPLACE TABLE fx AS
SELECT
  CAST(reference_idr_per_1_unit AS DOUBLE) AS rate
FROM
  read_csv (
    '**/05_FINANCIAL/exchange_rate.csv',
    header = true,
    all_varchar = true
  )
WHERE
  currency = 'EUR';

SELECT
  scenario,
  ROUND(revenue_eur, 2) AS revenue_eur,
  ROUND(cost_eur, 2) AS cost_eur,
  ROUND(contribution_eur, 2) AS contribution_eur,
  ROUND(delta_vs_no_action_eur, 2) AS delta_vs_no_action_eur,
  ROUND(
    contribution_eur * (
      SELECT
        rate
      FROM
        fx
    ),
    0
  ) AS contribution_idr,
  ROUND(
    delta_vs_no_action_eur * (
      SELECT
        rate
      FROM
        fx
    ),
    0
  ) AS delta_idr
FROM
  read_csv (
    '**/05_FINANCIAL/scenario_comparison.csv',
    header = true
  );