# Scenario Assumptions – Q07 sampai Q10 (What-if Analysis)

## 1. Evidence and Data Source

Dokumen ini mencatat seluruh asumsi yang dipakai dalam skenario What-if Q07–Q10 serta pada `scenario_comparison.csv`. Dokumen ini merupakan cermin dari tabel `scenario_assumptions` pada `02_SQL/04_financial_analysis.sql`; apabila angka diubah di SQL, angka pada dokumen ini juga perlu diubah.

Setiap parameter diberi label sumber agar jelas mana yang berasal dari data dan mana yang merupakan asumsi kelompok:

- **DATA:** dihitung langsung dari cleaned event log `celonis_event_log_clean.csv` (5.750 event, 205 case).
- **SOAL:** nilai yang diberikan oleh panduan penugasan.
- **ASSUMPTION:** asumsi kelompok. Nilai ini bukan hasil dataset dan bukan janji penghematan, sehingga perlu direview dan divalidasi.

## 2. Dokumentasi Kurs (FX)

Seluruh nilai dalam dataset berada dalam EUR. Konversi ke IDR menggunakan satu kurs referensi tunggal agar perbandingan As-Is, No-Action, dan To-Be konsisten.

| Item               | Nilai                                                                      |
| ------------------ | -------------------------------------------------------------------------- |
| Sumber             | Bank Indonesia, Kurs Transaksi BI                                          |
| URL                | https://www.bi.go.id/id/statistik/informasi-kurs/transaksi-bi/default.aspx |
| Tanggal referensi  | 13 Oktober 2026                                                            |
| Unit               | IDR per 1 EUR                                                              |
| Kurs jual BI       | Rp 20.154,30                                                               |
| Kurs beli BI       | Rp 19.950,21                                                               |
| Formula            | Reference Rate = (Kurs Jual + Kurs Beli) / 2                               |
| **Reference Rate** | **Rp 20.052,255 per 1 EUR**                                                |
| Konversi           | Nilai IDR = nilai EUR × 20.052,255                                         |

Penentuan kurs ini merupakan _analytical translation_, bukan rekonsiliasi akuntansi historis, dan tidak memodelkan risiko pergerakan kurs. Bukti kurs tersimpan pada `05_FINANCIAL/bank_indonesia_evidence/` dan `exchange_rate.csv`.

## 3. Asumsi Umum

Asumsi berikut berlaku untuk seluruh skenario:

- **Horizon dan volume:** 24 bulan (Oktober 2024 – September 2026) dengan 205 production order. Skenario As-Is dan No-Action memiliki nilai yang sama, sedangkan To-Be dibandingkan pada volume dan horizon yang sama.
- **Profit Contribution:** Σ Revenue Allocated − Σ Activity Total Cost. Angka ini bukan Net Profit perusahaan.
- **ΔContribution:** Avoidable Cost Savings + Incremental Revenue − Implementation Cost − Additional Operating Cost.
- **Waiting time bukan cash savings:** penurunan waiting time tidak dihitung sebagai penghematan kas. Satu-satunya nilai uang yang diambil adalah _WIP carrying cost_ dengan WACC 8% per tahun (**ASSUMPTION**).
- **Kapasitas bukan penjualan:** tambahan kendaraan selesai (sekitar €10.628,55 per unit) tidak dihitung sebagai Incremental Revenue karena dataset tidak memuat bukti _unfulfilled demand_.
- **Quality gate dipertahankan:** tidak ada skenario yang menghapus Quality Inspection, Dynamic Road Test, atau ADAS Calibration.

## 4. Asumsi per Skenario

### 4.1 Q07 – Quality Improvement

Dari total rework tercatat €54.317,11 (70 event pada 44 case), tidak seluruhnya dapat dihindari. Porsi yang dapat dihindari (_avoidable_) ditetapkan sebagai berikut.

| Parameter                                  |      Nilai |   Sumber   | Alasan                                                |
| ------------------------------------------ | ---------: | :--------: | ----------------------------------------------------- |
| Reduction rate Avoidable Rework            |        20% |    SOAL    | Diberikan soal                                        |
| Avoidable share – Paint Rework             |        70% | ASSUMPTION | Variasi proses paint relatif dapat dikendalikan       |
| Avoidable share – Vehicle Defect Rectified |        50% | ASSUMPTION | Sebagian cacat bersifat genuine, desain, atau pemasok |
| Avoidable share – Road Test ulang          |        50% | ASSUMPTION | Mengikuti penurunan defect secara proporsional        |
| Avoidable base                             | €32.147,10 |  Turunan   | 59,18% dari rework tercatat                           |
| Opsi A (SPC): biaya implementasi           |    €15.000 | ASSUMPTION | Prosedur, sensor, dan pelatihan                       |
| Opsi A: inspeksi tambahan                  |  €1.396,77 | ASSUMPTION | 8 menit × 196 kendaraan @ €53,45/jam                  |
| Opsi B (Lean): biaya implementasi          |     €2.500 | ASSUMPTION | Pelatihan 40 jam @ ± €60 + materi                     |
| Opsi B: opex 24 bulan                      |     €1.000 | ASSUMPTION | Review Pareto mingguan                                |

### 4.2 Q08 – Production Bottleneck Capacity

Dampak kapasitas dihitung dengan simulasi replay (`capacity_simulation_results.csv`). Skenario baseline S0 menghasilkan 2.967 jam waiting dan 316 SLA violation, mendekati kondisi aktual 2.851 jam dan 277 SLA violation.

| Parameter                           |                    Nilai |   Sumber   | Alasan                                                     |
| ----------------------------------- | -----------------------: | :--------: | ---------------------------------------------------------- |
| Release smoothing A60: implementasi |                   €3.000 | ASSUMPTION | SOP release dan papan release, 40 jam planner dan engineer |
| A60: opex 24 bulan                  |                   €1.000 | ASSUMPTION | Monitoring planner                                         |
| Overtime staff slot                 |                        4 | ASSUMPTION | +2 Paint, +1 Press, +1 Assembly                            |
| Jam lembur per slot                 |                   50 jam | ASSUMPTION | 5 hari × 10 jam                                            |
| Premi lembur                        |         1,5× tarif dasar | ASSUMPTION | Tarif dari `employee_master.csv`                           |
| Kejadian lonjakan dalam horizon     |                        1 |    DATA    | Hanya lonjakan 28 April 2025 (65 order)                    |
| Capex Paint Booth +1                |               €1.500.000 | ASSUMPTION | Indikatif, perlu kuotasi vendor                            |
| Capex Press Line +1                 |               €2.500.000 | ASSUMPTION | Indikatif                                                  |
| Capex Chassis Line +1               |               €1.800.000 | ASSUMPTION | Indikatif                                                  |
| Umur aset                           |                 10 tahun | ASSUMPTION | Garis lurus; beban 24 bulan = capex × 2/10                 |
| Nilai WIP saat menunggu             | 50% biaya kumulatif case | ASSUMPTION | Dasar penghitungan WIP carrying cost                       |

### 4.3 Q09 – Material Flow Optimization

| Parameter                                               |         Nilai |   Sumber   | Alasan                          |
| ------------------------------------------------------- | ------------: | :--------: | ------------------------------- |
| Target shortage rate High complexity                    |           12% | ASSUMPTION | Diturunkan ke level Low/Medium  |
| Direct savings (14 kasus shortage dihindari)            |     €1.208,50 |  Turunan   |                                 |
| Opsi A (BOM pre-check dan supplier alert): implementasi |        €3.000 | ASSUMPTION | Tanpa stok pengaman             |
| Opsi A: opex 24 bulan                                   |        €1.000 | ASSUMPTION | Pemeliharaan alert              |
| Opsi B (safety stock): nilai stok                       |       €60.000 | ASSUMPTION | Komponen kritis High complexity |
| Opsi B: holding rate                                    | 12% per tahun | ASSUMPTION | Setara €14.400 selama 24 bulan  |
| Opsi B: implementasi                                    |        €8.000 | ASSUMPTION | Kontrak call-off dan sistem     |

### 4.4 Q10 – Rekomendasi R1 dan R2

R1 adalah Scrap Containment dan Auto-Relaunch, sedangkan R2 adalah Paket Lean (release smoothing takt 60 menit dan lean rework).

| Parameter                       |                  Nilai |   Sumber   | Catatan                                                                   |
| ------------------------------- | ---------------------: | :--------: | ------------------------------------------------------------------------- |
| Baseline scrap                  |            €344.556,10 |    DATA    | 14 order; 6,6% biaya, 83% material                                        |
| Efektivitas checkpoint          |                    40% | ASSUMPTION | Tidak ada sinyal di data; hipotesis                                       |
| Waktu checkpoint                | 15 menit per kendaraan | ASSUMPTION | Uji pasca Electrical Harness                                              |
| Biaya implementasi checkpoint   |                €12.000 | ASSUMPTION | Fixture uji, prosedur, pelatihan                                          |
| Biaya implementasi ERP relaunch |                 €5.000 | ASSUMPTION | Aturan replacement order saat Production Scrapped                         |
| Retensi pelanggan MTO           |                    70% | ASSUMPTION | Tidak terobservasi; porsi pelanggan yang bersedia menunggu unit pengganti |
| R2: implementasi dan opex       |      €5.500 dan €2.000 | ASSUMPTION | Gabungan A60 dan Q07 Opsi B                                               |

## 5. Analisis Sensitivitas

Setiap tabel mengubah satu asumsi, sedangkan parameter lain dibuat tetap.

### 5.1 Reduction Rate Rework (Q07 dan R2)

Avoidable base sebesar €32.147,10. Net benefit dalam EUR selama 24 bulan.

| Reduction rate | Direct savings |    Q07-B Lean | Q07-A Full SPC |          R2 |
| -------------: | -------------: | ------------: | -------------: | ----------: |
|            10% |       3.214,71 |       −285,29 |     −13.182,06 |   −3.896,29 |
| **20% (soal)** |   **6.429,42** | **+2.929,42** |  **−9.967,35** | **−681,58** |
|            30% |       9.644,13 |     +6.144,13 |      −6.752,64 |   +2.533,13 |
|            40% |      12.858,84 |     +9.358,84 |      −3.537,93 |   +5.747,84 |

Titik impas Q07-B berada pada reduction rate 10,9%, R2 pada 22,1%, dan Q07-A pada 51,0%. Dengan demikian, Q07-B relatif aman terhadap perubahan asumsi, sedangkan Q07-A sulit dibenarkan secara finansial.

### 5.2 Porsi Avoidable (Q07, reduction rate tetap 20%)

| Skenario    | Share Paint / Defect / Retest | Avoidable base |  Savings 20% |     Q07-B net |
| ----------- | :---------------------------: | -------------: | -----------: | ------------: |
| Konservatif |        50% / 30% / 30%        |      21.283,67 |     4.256,73 |       +756,73 |
| **Dasar**   |      **70% / 50% / 50%**      |  **32.147,10** | **6.429,42** | **+2.929,42** |
| Optimis     |        90% / 70% / 70%        |      43.010,52 |     8.602,10 |     +5.102,10 |

### 5.3 Capex dan Umur Aset (Q08)

Beban depresiasi 24 bulan dalam EUR.

| Opsi                         |     Capex | Umur 5 tahun | **Umur 10 tahun** | Umur 15 tahun |
| ---------------------------- | --------: | -----------: | ----------------: | ------------: |
| C1: +1 Paint Booth           | 1.500.000 |      600.000 |       **300.000** |       200.000 |
| C3: +1 Press, Paint, Chassis | 5.800.000 |    2.320.000 |     **1.160.000** |       773.333 |

Penghematan WIP dari A60 hanya sekitar €389, jauh di bawah beban depresiasi pada seluruh rentang umur aset. Kesimpulan untuk menolak opsi penambahan equipment tidak berubah.

### 5.4 Nilai Stok Pengaman (Q09 Opsi B)

| Nilai stok | Holding cost 24 bulan |    Net benefit |
| ---------: | --------------------: | -------------: |
|     30.000 |                 7.200 |     −13.991,50 |
| **60.000** |            **14.400** | **−21.191,50** |
|     90.000 |                21.600 |     −28.391,50 |

Opsi A (tanpa stok pengaman) tetap berada pada −€2.791,50 untuk seluruh nilai di atas.

### 5.5 Retensi Pelanggan MTO (R1)

Angka R1 pada `Q10.sql` ditulis langsung (revenue +€366.777 dan cost +€264.802). Tabel berikut merekonstruksi angka tersebut sebagai 14 order × retensi × rata-rata revenue dan cost per unit delivered (€37.426,19 dan €26.797,64), ditambah sekitar €2.185 biaya checkpoint. Hasilnya cocok dengan `Q10.sql` pada retensi 70%.

| Retensi | Revenue pulih | Net sebelum implementasi | Net setelah implementasi €17.000 |
| ------: | ------------: | -----------------------: | -------------------------------: |
|     50% |       261.983 |                  +72.216 |                          +55.216 |
| **70%** |   **366.777** |             **+101.976** |                      **+84.976** |
|     90% |       471.570 |                 +131.736 |                         +114.736 |

Efektivitas checkpoint 40% belum diuji pada tabel ini karena tidak terlihat sebagai input pada angka `Q10.sql`.

## 6. Risiko Double Counting

Untuk menghindari penghitungan nominal yang sama dua kali:

- Rework yang dikurangi pada Q07 Opsi B dan R2 adalah komponen yang sama, sehingga pada kombinasi R1 + R2 hanya dihitung satu kali.
- Biaya scrap yang dicegah R1 tidak dihitung lagi sebagai rework.
- WIP carrying cost hanya dihitung dari release smoothing A60.
- Kapasitas yang dibebaskan tidak dikonversi menjadi Revenue.

## 7. Batasan, Risiko, dan Rekomendasi Validasi

Seluruh data bersifat sintetis dan fiktif, sehingga hasil analisis bukan benchmark pabrik dan bukan laba rugi teraudit. Beberapa batasan yang perlu diperhatikan:

1. Biaya program, capex, efektivitas, dan retensi merupakan asumsi kelompok; belum ada kuotasi vendor maupun data pilot.
2. Dataset tidak memuat kode akar cacat maupun First-Pass Yield, sehingga porsi _avoidable_ bersifat konservatif.
3. Release smoothing memindahkan antrean dari lantai pabrik ke order backlog, sehingga perlu koordinasi _delivery promise_ dengan tim komersial.
4. Retensi MTO (70%) dan efektivitas checkpoint (40%) pada R1 belum terobservasi di event log. Rekomendasi: lakukan pilot 3 bulan sebelum rollout penuh.

## 8. Evidence File Paths and SQL References

- SQL asumsi: `02_SQL/04_financial_analysis.sql` (bagian 06, tabel `scenario_assumptions`)
- Perbandingan skenario: `05_FINANCIAL/scenario_comparison.csv`
- Simulasi kapasitas: `05_FINANCIAL/capacity_simulation_results.csv`
- Kurs dan baseline: `05_FINANCIAL/exchange_rate.csv`, `05_FINANCIAL/financial_baseline.csv`
- Jawaban terkait: `04_JAWABAN/Q07` sampai `04_JAWABAN/Q10` (`Jawaban.md`)
