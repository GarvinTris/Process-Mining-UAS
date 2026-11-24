-- ============================================================================
-- 1. PROCESS MAP EDGES (DFG, START/END, TOP 45 & RARE PATHS)
-- Membangun Directly-Follows Graph (pm_edges) antar aktivitas berurutan per case,
-- lalu menampilkan aktivitas awal/akhir, top 45 jalur tersering, dan jalur jarang (< 100).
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

SELECT
  'START' AS type,
  activity,
  COUNT(*) AS cases
FROM
  ev_seq
WHERE
  step_no = 1
GROUP BY
  2
UNION ALL
SELECT
  'END',
  activity,
  COUNT(*)
FROM
  ev_seq e
WHERE
  step_no = (
    SELECT
      MAX(step_no)
    FROM
      ev_seq e2
    WHERE
      e2.case_id = e.case_id
  )
GROUP BY
  2;

SELECT
  from_activity,
  to_activity,
  frequency,
  cases,
  ROUND(100.0 * cases / 205, 1) AS pct_of_cases,
  avg_hours_end_to_end,
  avg_gap_hours_end_to_next_start
FROM
  pm_edges
ORDER BY
  frequency DESC,
  from_activity
LIMIT
  45;

SELECT
  from_activity,
  to_activity,
  frequency,
  cases,
  avg_hours_end_to_end
FROM
  pm_edges
WHERE
  frequency < 100
ORDER BY
  frequency DESC,
  from_activity;

-- ============================================================================
-- 2. PROCESS MAP NODES METRICS
-- Meringkas metrik node aktivitas (frekuensi, cakupan case, durasi proses,
-- waktu tunggu, pelanggaran SLA, dan total biaya) untuk melengkapi process map.
-- ============================================================================
SELECT
  activity,
  COUNT(*) AS frequency,
  COUNT(DISTINCT case_id) AS cases,
  ROUND(100.0 * COUNT(DISTINCT case_id) / 205, 1) AS pct_cases,
  ROUND(AVG(activity_duration_minutes), 1) AS avg_processing_min,
  ROUND(AVG(waiting_time_minutes), 1) AS avg_wait_min,
  ROUND(SUM(waiting_time_minutes) / 60.0, 1) AS total_wait_hours,
  COUNT(*) FILTER (
    WHERE
      sla_violation
  ) AS sla_violations,
  ROUND(SUM(activity_total_cost), 2) AS total_cost_eur
FROM
  ev
GROUP BY
  activity
ORDER BY
  frequency DESC,
  total_cost_eur DESC;

-- ============================================================================
-- 3. PROCESS MAP MERMAID EXPORT
-- Menghasilkan skrip flowchart Mermaid (frequency >= 5) dari tabel pm_edges
-- agar transisi aktivitas dapat divisualisasikan langsung sebagai diagram alur.
-- ============================================================================
WITH
  ids AS (
    SELECT
      activity,
      'N' || ROW_NUMBER() OVER (
        ORDER BY
          activity
      ) AS nid
    FROM
      (
        SELECT
          from_activity AS activity
        FROM
          pm_edges
        UNION
        SELECT
          to_activity
        FROM
          pm_edges
      )
  ),
  lines AS (
    SELECT
      a.nid || '["' || e.from_activity || '"] -->|' || e.frequency || '| ' || b.nid || '["' || e.to_activity || '"]' AS l
    FROM
      pm_edges e
      JOIN ids a ON a.activity = e.from_activity
      JOIN ids b ON b.activity = e.to_activity
    WHERE
      e.frequency >= 5
  )
SELECT
  'flowchart TD' || chr (10) || STRING_AGG ('  ' || l, chr (10)) AS mermaid_code
FROM
  lines;