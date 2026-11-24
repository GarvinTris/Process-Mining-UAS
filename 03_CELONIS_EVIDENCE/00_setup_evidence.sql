-- ============================================================================
-- 1. CLEANED EVENT LOG TABLE
-- Memuat data event log yang sudah dibersihkan (hasil 02_cleaning.sql) ke
-- tabel DuckDB `ev` sebagai fondasi seluruh analisis process mining.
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

-- ============================================================================
-- 2. EVENT SEQUENCE PER CASE
-- Mengurutkan event di tiap case berdasarkan timestamp, waktu mulai aktivitas,
-- dan event_id untuk membentuk nomor langkah (`step_no`).
-- ============================================================================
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

-- ============================================================================
-- 3. CASE OUTCOME CLASSIFICATION
-- Menentukan status akhir tiap case ke dalam kategori Scrapped, Cancelled,
-- Completed (Delivered), atau Other berdasarkan aktivitas yang terjadi.
-- ============================================================================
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

-- ============================================================================
-- 4. CASE KPI SUMMARY
-- Menghitung metrik kinerja per case (throughput jam, jumlah event, biaya,
-- revenue, kontribusi, jam tunggu, pelanggaran SLA, serta atribut case).
-- ============================================================================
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

-- ============================================================================
-- 5. EXACT PROCESS VARIANTS
-- Menyusun urutan aktivitas persis per case (`case_path`), meranking variasi
-- (`variant_rank`), dan memetakan kembali ke tiap case (`case_variant`).
-- ============================================================================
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

-- ============================================================================
-- 6. BUSINESS VARIANT GROUPING
-- Mengelompokkan tiap case ke dalam kategori bisnis eksklusif (standard full
-- delivery, shortage, rework, sales credit, scrap, cancel, atau QC bypass).
-- ============================================================================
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

-- ============================================================================
-- 7. SANITY CHECK LOG
-- Memverifikasi jumlah baris event, jumlah case unik, serta rentang timestamp
-- awal dan akhir pada tabel `ev`.
-- ============================================================================
SELECT
  COUNT(*) AS events,
  COUNT(DISTINCT case_id) AS cases,
  MIN("timestamp") AS first_ts,
  MAX("timestamp") AS last_ts
FROM
  ev;