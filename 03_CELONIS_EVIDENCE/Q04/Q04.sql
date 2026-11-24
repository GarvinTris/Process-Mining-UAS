-- ============================================================================
-- 1. DUPLICATE SOURCE VS GENUINE REWORK
-- Membandingkan pasangan case+activity berulang pada data RAW vs CLEAN, jumlah
-- baris duplikat sumber yang dibuang, serta memastikan keunikan event_id.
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
OR REPLACE TABLE raw_ev AS
SELECT
  *
FROM
  read_csv (
    '**/01_DATA/raw/raw_event_log.csv',
    header = true,
    all_varchar = true
  );

SELECT
  'RAW: case+activity berulang (belum dibersihkan)' AS basis,
  COUNT(*) AS n
FROM
  (
    SELECT
      UPPER(TRIM(case_id)) AS c,
      LOWER(TRIM(activity)) AS a
    FROM
      raw_ev
    GROUP BY
      1,
      2
    HAVING
      COUNT(*) > 1
  )
UNION ALL
SELECT
  'CLEAN: case+activity berulang = rework sah',
  COUNT(*)
FROM
  (
    SELECT
      case_id,
      activity
    FROM
      ev
    GROUP BY
      1,
      2
    HAVING
      COUNT(*) > 1
  )
UNION ALL
SELECT
  'Baris duplikat sumber yang dibuang (event_id sama)',
  COUNT(*)
FROM
  read_csv (
    '**/01_DATA/validation/dq_removed_duplicates.csv',
    header = true
  );

SELECT
  COUNT(*) AS rows_clean,
  COUNT(DISTINCT event_id) AS unique_event_id
FROM
  ev;

-- ============================================================================
-- 2. FIRST-PASS QUALITY PROXY
-- Menghitung proksi tingkat kegagalan dan first-pass pada checkpoint inspeksi
-- cat dan uji jalan pertama berdasarkan transisi langsung ke aktivitas rework.
-- ============================================================================
WITH
  s AS (
    SELECT
      case_id,
      activity,
      rework_flag,
      LEAD (activity) OVER (
        PARTITION BY
          case_id
        ORDER BY
          "timestamp",
          activity_start_time,
          event_id
      ) AS nxt
    FROM
      ev
  )
SELECT
  'Paint Defect Inspection' AS checkpoint,
  COUNT(*) AS inspections,
  COUNT(*) FILTER (
    WHERE
      nxt = 'Paint Rework Completed'
  ) AS failed_to_rework,
  ROUND(
    100.0 * COUNT(*) FILTER (
      WHERE
        nxt = 'Paint Rework Completed'
    ) / COUNT(*),
    1
  ) AS fail_rate_pct,
  ROUND(
    100.0 - 100.0 * COUNT(*) FILTER (
      WHERE
        nxt = 'Paint Rework Completed'
    ) / COUNT(*),
    1
  ) AS first_pass_proxy_pct
FROM
  s
WHERE
  activity = 'Paint Defect Inspection'
UNION ALL
SELECT
  'Dynamic Road Test (percobaan pertama)',
  COUNT(*) FILTER (
    WHERE
      NOT rework_flag
  ),
  COUNT(*) FILTER (
    WHERE
      nxt = 'Vehicle Defect Rectified'
  ),
  ROUND(
    100.0 * COUNT(*) FILTER (
      WHERE
        nxt = 'Vehicle Defect Rectified'
    ) / COUNT(*) FILTER (
      WHERE
        NOT rework_flag
    ),
    1
  ),
  ROUND(
    100.0 - 100.0 * COUNT(*) FILTER (
      WHERE
        nxt = 'Vehicle Defect Rectified'
    ) / COUNT(*) FILTER (
      WHERE
        NOT rework_flag
    ),
    1
  )
FROM
  s
WHERE
  activity = 'Dynamic Road Test';

-- ============================================================================
-- 3. REWORK COST PER ACTIVITY
-- Merinci jumlah event, jumlah case unik, total biaya tercatat, dan rata-rata
-- biaya per aktivitas terkait rework (paint rework, defect rectification, road test ulang).
-- ============================================================================
SELECT
  CASE
    WHEN activity = 'Dynamic Road Test' THEN 'Repeated Dynamic Road Test'
    ELSE activity
  END AS rework_activity,
  COUNT(*) AS events,
  COUNT(DISTINCT case_id) AS cases,
  ROUND(SUM(activity_total_cost), 2) AS recorded_cost_eur,
  ROUND(AVG(activity_total_cost), 2) AS avg_cost_eur
FROM
  ev
WHERE
  activity IN (
    'Paint Rework Completed',
    'Vehicle Defect Rectified'
  )
  OR (
    activity = 'Dynamic Road Test'
    AND rework_flag
  )
GROUP BY
  1
ORDER BY
  recorded_cost_eur DESC;

-- ============================================================================
-- 4. REWORK RATE BY MODEL & COMPLEXITY
-- Mengidentifikasi tingkat kejadian rework per model kendaraan dan kompleksitas
-- case untuk mengevaluasi pola akar masalah (root cause).
-- ============================================================================
WITH
  rc AS (
    SELECT DISTINCT
      case_id
    FROM
      ev
    WHERE
      activity IN (
        'Paint Rework Completed',
        'Vehicle Defect Rectified'
      )
      OR (
        activity = 'Dynamic Road Test'
        AND rework_flag
      )
  )
SELECT
  k.model_name,
  k.case_complexity,
  COUNT(*) AS cases,
  COUNT(*) FILTER (
    WHERE
      k.case_id IN (
        SELECT
          case_id
        FROM
          rc
      )
  ) AS rework_cases,
  ROUND(
    100.0 * COUNT(*) FILTER (
      WHERE
        k.case_id IN (
          SELECT
            case_id
          FROM
            rc
        )
    ) / COUNT(*),
    1
  ) AS rework_rate_pct
FROM
  case_kpi k
GROUP BY
  1,
  2
ORDER BY
  rework_rate_pct DESC,
  cases DESC;

-- ============================================================================
-- 5. DATA GOVERNANCE CHECK (ACTIVITY VS REWORK_FLAG)
-- Memeriksa konsistensi nilai rework_flag pada aktivitas terkait rework
-- dan uji jalan dinamis sebagai bagian dari tata kelola kualitas data.
-- ============================================================================
SELECT
  activity,
  rework_flag,
  COUNT(*) AS events
FROM
  ev
WHERE
  activity IN (
    'Paint Rework Completed',
    'Vehicle Defect Rectified',
    'Dynamic Road Test'
  )
GROUP BY
  1,
  2
ORDER BY
  1,
  2;

-- ============================================================================
-- 6. TOTAL REWORK COST & INCIDENCE
-- Menghitung ringkasan dampak rework secara keseluruhan: jumlah event, case,
-- insidensi rework, total biaya tercatat (EUR & IDR), dan porsinya dari total biaya.
-- ============================================================================
WITH
  r AS (
    SELECT
      *
    FROM
      ev
    WHERE
      activity IN (
        'Paint Rework Completed',
        'Vehicle Defect Rectified'
      )
      OR (
        activity = 'Dynamic Road Test'
        AND rework_flag
      )
  )
SELECT
  COUNT(*) AS rework_events,
  COUNT(DISTINCT case_id) AS rework_cases,
  ROUND(100.0 * COUNT(DISTINCT case_id) / 205, 2) AS rework_incidence_pct,
  ROUND(SUM(activity_total_cost), 2) AS recorded_rework_cost_eur,
  ROUND(
    100.0 * SUM(activity_total_cost) / (
      SELECT
        SUM(activity_total_cost)
      FROM
        ev
    ),
    2
  ) AS pct_of_total_cost,
  ROUND(SUM(activity_total_cost) * 20052.255, 0) AS recorded_rework_cost_idr
FROM
  r;