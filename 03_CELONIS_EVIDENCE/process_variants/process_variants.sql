-- ============================================================================
-- 1. PROCESS VARIANTS RANKING & CONCENTRATION
-- Menganalisis urutan aktivitas persis per case (Top 10 variant, konsentrasi Top 3
-- dan single-case variant, serta urutan path lengkap Top 3) beserta metrik KPI.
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
       v.variant_no,
       v.n_cases,
       ROUND(100.0 * v.n_cases / 205, 1) AS pct_cases,
       ROUND(
              100.0 * SUM(v.n_cases) OVER (
                     ORDER BY
                            v.variant_no
              ) / 205,
              1
       ) AS cumulative_pct,
       ARRAY_LENGTH (v.path) AS n_activities,
       ROUND(AVG(k.throughput_hours) / 24.0, 2) AS avg_throughput_days,
       ROUND(AVG(k.cost_eur), 2) AS avg_cost_eur,
       ROUND(AVG(k.revenue_eur), 2) AS avg_revenue_eur,
       ROUND(AVG(k.contribution_eur), 2) AS avg_contribution_eur
FROM
       variant_rank v
       JOIN case_variant cv USING (variant_no)
       JOIN case_kpi k USING (case_id)
GROUP BY
       v.variant_no,
       v.n_cases,
       v.path
ORDER BY
       v.variant_no
LIMIT
       10;

SELECT
       COUNT(*) AS total_variants,
       SUM(n_cases) FILTER (
              WHERE
                     variant_no <= 3
       ) AS cases_top3,
       SUM(n_cases) FILTER (
              WHERE
                     n_cases = 1
       ) AS single_case_variants
FROM
       variant_rank;

SELECT
       variant_no,
       n_cases,
       ARRAY_TO_STRING (path, ' > ') AS full_path
FROM
       variant_rank
WHERE
       variant_no <= 3
ORDER BY
       variant_no;

-- ============================================================================
-- 2. BUSINESS VARIANTS KPI COMPARISON
-- Mengelompokkan case ke dalam kategori bisnis eksklusif (standard, shortage,
-- rework, credit, scrap, cancel, QC bypass) dan membandingkan durasi, biaya,
-- revenue, serta kontribusi per kelompok.
-- ============================================================================
SELECT
       b.business_variant,
       COUNT(*) AS cases,
       ROUND(100.0 * COUNT(*) / 205, 1) AS pct_cases,
       ROUND(AVG(k.throughput_hours) / 24.0, 2) AS avg_throughput_days,
       ROUND(AVG(k.cost_eur), 2) AS avg_cost_eur,
       ROUND(AVG(k.revenue_eur), 2) AS avg_revenue_eur,
       ROUND(AVG(k.contribution_eur), 2) AS avg_contribution_eur,
       ROUND(SUM(k.cost_eur), 2) AS total_cost_eur,
       ROUND(SUM(k.contribution_eur), 2) AS total_contribution_eur
FROM
       case_business_variant b
       JOIN case_kpi k USING (case_id)
GROUP BY
       b.business_variant
ORDER BY
       b.business_variant;

-- ============================================================================
-- 3. TOP 3 VARIANTS VS STANDARD ROUTING
-- Membandingkan set aktivitas Top 3 variant terhadap 29 aktivitas jalur standar
-- (missing/extra) serta membandingkan performa KPI Top 3 dengan benchmark standard.
-- ============================================================================
CREATE
OR REPLACE TABLE standard_routing AS
SELECT
       *
FROM
       (
              VALUES
                     ('Production Order Received'),
                     ('Production Order Validated'),
                     ('BOM and Routing Released'),
                     ('Materials Availability Checked'),
                     ('Parts Kitted'),
                     ('Body Panels Stamped'),
                     ('Body Welding Completed'),
                     ('Body Dimensional Inspection'),
                     ('Surface Preparation Completed'),
                     ('Primer Application Completed'),
                     ('Color Coat Applied'),
                     ('Paint Curing Completed'),
                     ('Paint Defect Inspection'),
                     ('Chassis Assembly Completed'),
                     ('Powertrain Installed'),
                     ('Electrical Harness Installed'),
                     ('Interior Assembly Completed'),
                     ('Software Configuration Loaded'),
                     ('ADAS Calibration Completed'),
                     ('Final Torque Verification'),
                     ('End-of-Line Electrical Test'),
                     ('Dynamic Road Test'),
                     ('Final Quality Gate Approved'),
                     ('Vehicle Wash and Detailing'),
                     ('Vehicle Dispatch Authorized'),
                     ('Vehicle Delivered'),
                     ('Sales Invoice Posted'),
                     ('Customer Payment Applied'),
                     ('Production Order Closed')
       ) AS t (activity);

SELECT
       v.variant_no,
       v.n_cases,
       (
              SELECT
                     COUNT(*)
              FROM
                     standard_routing s
              WHERE
                     NOT list_contains (v.path, s.activity)
       ) AS missing_vs_standard,
       (
              SELECT
                     COUNT(*)
              FROM
                     UNNEST (v.path) AS u (a)
              WHERE
                     u.a NOT IN (
                            SELECT
                                   activity
                            FROM
                                   standard_routing
                     )
       ) AS extra_vs_standard,
       ARRAY_LENGTH (v.path) AS n_activities
FROM
       variant_rank v
WHERE
       variant_no <= 3
ORDER BY
       variant_no;

WITH
       t AS (
              SELECT
                     CAST(cv.variant_no AS VARCHAR) AS label,
                     k.*
              FROM
                     case_variant cv
                     JOIN case_kpi k USING (case_id)
              WHERE
                     cv.variant_no <= 3
              UNION ALL
              SELECT
                     'STANDARD (all full-delivery cases)',
                     k.*
              FROM
                     case_business_variant b
                     JOIN case_kpi k USING (case_id)
              WHERE
                     b.business_variant = '1. Standard full delivery'
       )
SELECT
       CASE
              WHEN label LIKE 'STANDARD%' THEN label
              ELSE 'Variant #' || label
       END AS variant,
       COUNT(*) AS cases,
       ROUND(AVG(throughput_hours) / 24.0, 2) AS avg_throughput_days,
       ROUND(AVG(cost_eur), 2) AS avg_cost_eur,
       ROUND(AVG(contribution_eur), 2) AS avg_contribution_eur,
       ROUND(AVG(wait_hours), 1) AS avg_wait_hours,
       ROUND(AVG(sla_violations), 2) AS avg_sla_violations
FROM
       t
GROUP BY
       label
ORDER BY
       label;