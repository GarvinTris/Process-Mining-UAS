# 03_CELONIS_EVIDENCE — Pengganti Celonis (SQL DuckDB)

Celonis sedang error, jadi evidence Process Map / Variants / Performance / Q01–Q10 dibuat dengan SQL DuckDB di atas
`01_DATA/cleaned/celonis_event_log_clean.csv` (5.750 event, 205 case). Logika sama dengan Celonis:
Case = `case_id`, Activity = `activity`, urutan = `timestamp`. Variant = urutan activity persis per case.

## Cara pakai (VERSI MANDIRI)
**Update:** setiap file SQL sekarang berisi bagian setup otomatis di atasnya, sehingga bisa dijalankan SENDIRI-SENDIRI
(tidak perlu menjalankan `00_setup_evidence.sql` lebih dulu, dan tidak masalah bila editor memakai koneksi/session baru tiap run).
Path CSV memakai pola `**/01_DATA/...` sehingga bekerja dari folder kerja mana pun (root repo, folder induk, atau di atasnya).
Bagian di bawah ini hanya relevan bila kamu tetap ingin menjalankan berurutan.

1. Buka DuckDB (VS Code) dari **ROOT folder proyek** (yang berisi `01_DATA`, `02_SQL`, ...).
   Bila VS Code membuka folder induk, tambahkan prefix `UAS Process Data Mining/` pada path CSV di setiap file.
2. Jalankan **`00_setup_evidence.sql`** sekali (membuat tabel `ev` dan view `case_kpi`, `variant_rank`, dll.).
3. Jalankan file lain **sesuai urutan di bawah**, screenshot tabel hasilnya, simpan di folder yang sama
   dengan nama = nama file SQL + `.png` (bila satu file punya beberapa hasil: `_a`, `_b`, ...).
4. Di tiap `Qnn.../` hanya perlu screenshot hasil bertanda `<-- SCREENSHOT`; sisanya pelengkap.

## Urutan & dependensi
| Urutan | File | Catatan |
|---|---|---|
| 1 | `00_setup_evidence.sql` | wajib pertama |
| 2 | `process_map/PM01` → `PM02` → `PM03` | PM01 membuat `pm_edges` (dipakai PM03 dan Q05_shortage_variants) |
| 3 | `process_variants/PV01` → `PV02` → `PV03` | PV03 membuat `standard_routing` |
| 4 | `performance_analysis/PA01` … `PA04` | independen |
| 5 | `Q01` … `Q06` | independen (Q04_duplicate dan Q06_facility membaca CSV tambahan) |
| 6 | `Q07/Q07_rework_baseline` **lebih dulu**, lalu scenario & sensitivity | baseline membuat `q07_baseline` |
| 7 | `Q08/Q08_capacity_options_comparison` **lebih dulu**, lalu cost_per_avoided | membuat `emp`, `sim` |
| 8 | `Q09`, `Q10` | Q10 membaca `05_FINANCIAL/*.csv` |

## Pemetaan: gambar Celonis → hasil SQL
| Bukti Celonis | Pengganti SQL |
|---|---|
| Process Map | `PM01` (edge DFG) + `PM02` (node) + **`PM03` → tempel ke mermaid.live = gambar diagram** |
| Process Variants | `PV01`, `PV02`, `PV03` |
| Performance Analysis | `PA01`–`PA04` |
| Q01 | `Q01_top3_variants_vs_standard_kpi`, `Q01_business_variants_financials`, `Q01_variant_coverage` |
| Q02 | `Q02_outcome_cost_revenue`, `Q02_non_revenue_orders_cost_share`, `Q02_scrap_cost_by_component`, `Q02_scrap_by_model_complexity` |
| Q03 | `Q03_bottleneck_leaderboard`, `Q03_stage_...`, `Q03_surge_28apr2025_share`, `Q03_bottleneck_effect_on_delivery_cost` |
| Q04 | `Q04_rework_by_activity`, `Q04_rework_total_incidence`, `Q04_rework_flag_consistency`, `Q04_duplicate_vs_genuine`, `Q04_rework_by_model_complexity`, `Q04_failed_first_pass_proxy` |
| Q05 | `Q05_shortage_vs_no_shortage`, `Q05_shortage_cost_and_frequency`, `Q05_shortage_by_complexity_model`, `Q05_materials_to_kitting_leadtime`, `Q05_shortage_variants` |
| Q06 | `Q06_facility_wait_vs_processing`, `Q06_waiting_vs_processing_total`, `Q06_resource_wait_top`, `Q06_parallel_overlap_vs_conflict`, `Q06_station_queue_surge_hourly` |
| Q07 | `Q07_rework_baseline`, `Q07_scenario_minus20pct_rework`, `Q07_sensitivity` |
| Q08 | `Q08_capacity_options_comparison`, `Q08_cost_per_avoided_sla_violation` |
| Q09 | `Q09_shortage_baseline_by_complexity`, `Q09_lead_time_distribution`, `Q09_cost_benefit_material_flow` |
| Q10 | `Q10_scenarios_eur_idr`, `Q10_scenario_arithmetic_check`, `Q10_decision_matrix` |

## Catatan transparansi (sebutkan saat Q&A)
- Ini replikasi SQL, **bukan** screenshot Celonis asli. Tulis jelas di slide: "Evidence: DuckDB SQL (Celonis tidak dapat diakses)".
- Throughput = `activity_start_time` pertama → `timestamp` terakhir per case (angka median Q05 bisa sedikit berbeda dari
  `04_JAWABAN/Q05` karena definisi lead time berbeda; pilih satu definisi dan konsisten).
- Skenario R1/R2 dan asumsi biaya = ASSUMPTION kelompok; simulasi kapasitas dari `capacity_simulation_results.csv`.
- Skor risk/feasibility di `Q10_decision_matrix` = penilaian kelompok, bukan hasil data.
