# Tối ưu index — đo trước / sau

Mọi quyết định index trong dự án dựa trên số đo, không dựa trên phỏng đoán.
Tài liệu này ghi lại cách đo, các phương án đã thử, phương án được giữ và phương án bị loại kèm lý do.

## 1. Vì sao phải có dữ liệu riêng để đo

Dữ liệu mẫu (`06_seed`) chỉ có 3.441 dòng sổ kho (52 trang 8 KB). Ở kích thước này thêm index nào
cũng chỉ chênh vài mili giây và trình tối ưu thường vẫn chọn quét bảng, nên không chứng minh được gì.

`database/08_perf/bench_data.sql` sinh dữ liệu theo hình dạng một kho chạy 2 năm:

| | Số dòng |
|---|---|
| Sổ kho (`InventoryLedger`) | 1.948.107 |
| Tồn (`InventoryBalance`) | 98.247, trong đó **87% bằng 0** (procedure không xóa dòng tồn về 0) |
| Lô | 49.083 |
| Chủ hàng / SKU / ô kệ | 10 / 2.000 / 2.000 |

Dữ liệu được sinh set-based (`GENERATE_SERIES`, khoảng 70 giây) chứ không gọi procedure, và tất định
(chạy lại ra đúng dữ liệu đó). Tồn được tính bằng cách cộng chính sổ kho, nên bất biến "tồn = cộng sổ"
vẫn đúng. Phần dữ liệu này không có chứng từ gốc, vì vậy database sau khi đo là đồ bỏ.

```bash
docker compose run --rm db-bench                        # dựng lại + sinh dữ liệu + đo, đặt tên "baseline"
docker compose run --rm db-bench --no-rebuild <tên>     # đo thêm một phương án trên dữ liệu đang có
docker compose run --rm db-init                         # xong thì dựng lại database sạch
```

## 2. Cách đo

`08_perf/bench_reports.sql` chạy mỗi kịch bản 1 lần để làm nóng, sau đó chạy thêm 5 lần. Sau mỗi lần,
script đọc số của chính lần chạy đó từ `sys.dm_exec_procedure_stats`
(`last_logical_reads`, `last_worker_time`, `last_elapsed_time`). `bench_summary.sql` lấy trung vị.

| Mã | Kịch bản |
|---|---|
| M1 | `rpt_InventoryMovement` tháng trước, mọi chủ hàng |
| M2 | như M1, lọc 1 chủ hàng (10% dữ liệu) |
| M3 | như M1, lọc 1 kho |
| M4 | từ đầu năm tới nay, mọi chủ hàng |
| S1 | `rpt_StockByLocation` 1 kho |
| S2 | `rpt_StockByLocation` 1 chủ hàng + 1 SKU |
| E1 | `rpt_ExpiringStock` 30 ngày, mọi chủ hàng |
| E2 | như E1, lọc 1 chủ hàng |
| A1 | `sp_AllocateStock` đơn 3 dòng (chạy trong transaction rồi ROLLBACK) |
| W1 | chi phí ghi: INSERT 100.000 dòng sổ kho (mọi index phải cập nhật theo) |

**Reads** là số trang 8 KB đọc từ bộ nhớ (logical reads). Chỉ số này ổn định giữa các lần chạy và là thước đo
chính. Thời gian thì dao động khoảng ±10%. Máy đo: Docker Desktop, 12 nhân, 6 GB RAM cho SQL Server 2022 Developer.

## 3. Hiện trạng trước khi tối ưu

| Kịch bản | Plan | Nguyên nhân |
|---|---|---|
| M1–M4 | Quét toàn bộ sổ kho (khoảng 20.500 trang), **kể cả khi lọc 1 chủ hàng** | `IX_InventoryLedger_TxnAt` thiếu `LocationId` (cần để suy ra kho). Điều kiện dạng `(@OwnerId IS NULL OR OwnerId = @OwnerId)` buộc plan phải dùng được cho mọi giá trị nên không seek được |
| E1, E2 | Seek `IX_InventoryLedger_TxnAt` cho 30 ngày, rồi **quét thêm toàn bộ `IX_InventoryLedger_Key`** để lấy `LocationId` (ghép hai index, index intersection) | Lại thiếu `LocationId` |
| S2 | Đọc tồn của mọi chủ hàng rồi mới lọc theo SKU ở bước cuối | Điều kiện `(@Sku IS NULL OR p.Sku = @Sku)` |
| A1 | Seek `UQ_InventoryBalance_Key`, khoảng 500 reads | Đã tốt |

## 4. Các phương án đã thử

Mỗi phương án được thêm vào từng cái một rồi đo lại. Các cặp số trong cùng một bảng được đo trên cùng một bộ dữ liệu.

### A. Thêm `LocationId` vào INCLUDE của `IX_InventoryLedger_TxnAt` — GIỮ

| | Reads trước | Reads sau | CPU ms trước | CPU ms sau |
|---|---|---|---|---|
| E1 | 20.578 | 1.523 | 587 | 79 |
| E2 | 20.580 | 2.589 | 459 | 34 |
| M1 | 20.508 | 11.299 | 1.411 | 1.511 |

Expiring chỉ còn seek đúng 30 ngày. Movement đọc index hẹp hơn bảng gốc 45%, nhưng CPU không giảm,
vì việc cộng gần 2 triệu dòng mới là phần tốn kém.

### B. Nonclustered columnstore trên sổ kho — LOẠI

Sổ kho chỉ thêm, không sửa, nên rất hợp với columnstore. Khi mọi rowgroup đã nén thì kết quả rất ấn tượng:

| | Reads | CPU ms | Thời gian ms |
|---|---|---|---|
| M1, chỉ A | 11.299 | 1.511 | 179 |
| M1, columnstore thay `IX_TxnAt` | 2.110 | 196 | 196 |
| M2, columnstore | 2.112 | 24 | 24 |
| W1 (ghi), columnstore thay `IX_TxnAt` | | | 1.942 (baseline 2.619) |

Nhưng trong vận hành thật, procedure ghi từng dòng một. Các dòng đó nằm ở **delta store** (rowstore, chưa nén)
cho tới khi đủ khoảng 1 triệu dòng. Với nhịp khoảng 2.700 dòng mỗi ngày, mất gần một năm mới nén một lần,
mà báo cáo lại cần đúng phần dữ liệu mới đó. Mô phỏng 600.000 dòng nằm trong delta store (cùng dữ liệu cho cả hai):

| Thời gian ms | Columnstore | A (rowstore) |
|---|---|---|
| M1 | 396 | **205** |
| M2 | 210 | **95** |
| E1 | 153 | **115** |
| E2 | 99 | **45** |

Plan columnstore ở đây chạy đơn luồng. Ép chạy song song thì còn 162 ms, vẫn chậm hơn rowstore song song (110 ms).

**Lý do loại:** columnstore tiết kiệm CPU 3–8 lần, nhưng thời gian người dùng phải chờ chỉ tốt hơn khi đã nén
hết. Muốn vậy cần thêm job bảo trì hằng đêm (`ALTER INDEX ... REORGANIZE WITH (COMPRESS_ALL_ROW_GROUPS = ON)`).
Ở quy mô vài triệu dòng, độ phức tạp vận hành đó không đáng. Đáng xem lại khi sổ kho lên hàng chục triệu dòng.

### C, D. Index có lọc trên tồn `WHERE OnHandQty > 0` — LOẠI

`(OwnerId, ProductId) INCLUDE (LotId, LocationId, OnHandQty, AllocatedQty) WHERE OnHandQty > 0`

| | Reads trước | Reads sau |
|---|---|---|
| S1 | 31.246 | 31.023 (−1%) |
| S2 | 4.723 | 4.252 (−10%) |
| A1 | 502 | 511 |

87% dòng tồn bằng 0 nhưng cả bảng tồn chỉ có 4 MB. Phần tốn kém của báo cáo tồn là tra lô và vị trí
cho từng dòng, không phải đọc bảng tồn. `sp_AllocateStock` lọc `OnHandQty − AllocatedQty > 0`, điều kiện này
không khớp với bộ lọc của index nên không dùng được. Lợi ích không đủ bù chi phí ghi thêm cho mỗi lần tồn thay đổi.

### R. `OPTION (RECOMPILE)` + thêm `TxnType` vào INCLUDE của `IX_InventoryLedger_Key` — GIỮ cho Movement và StockByLocation

Với RECOMPILE, câu lệnh được biên dịch lại bằng giá trị thật của tham số. Khi đó
`(@OwnerId IS NULL OR OwnerId = @OwnerId)` được rút gọn thành `OwnerId = 3` và seek được.
`IX_InventoryLedger_Key` vốn bắt đầu bằng `OwnerId`; chỉ cần thêm `TxnType` (để phân loại nhập / xuất)
là index đủ cột cho M2. Báo cáo chạy ít, vài mili giây biên dịch không đáng kể.

Với `rpt_ExpiringStock` thì **không dùng**. Đo thử: E1 CPU tăng từ 102 lên 349 ms, E2 reads tăng
từ 3.292 lên 7.971, còn thời gian không đổi. Plan dùng chung cho mọi tham số đã tốt sẵn nhờ A.

## 5. Kết quả cuối

Hai lần dựng từ đầu (`db-bench`) trên cùng một bộ dữ liệu: code trước và code sau khi tối ưu.

| | Reads trước | Reads sau | | CPU ms trước → sau | Thời gian ms trước → sau |
|---|---|---|---|---|---|
| E1 hết hạn, mọi chủ hàng | 20.675 | 1.734 | **−92%** | 688 → 70 | 156 → 70 |
| E2 hết hạn, 1 chủ hàng | 20.677 | 2.800 | **−86%** | 563 → 35 | 115 → 35 |
| M2 nhập – xuất – tồn, 1 chủ hàng | 20.510 | 2.120 | **−90%** | 715 → 57 | 96 → 57 |
| S2 tồn 1 SKU | 4.723 | 243 | **−95%** | 15 → 2 | 15 → 2 |
| S1 tồn 1 kho | 31.494 | 16.774 | −47% | 92 → 82 | 94 → 82 |
| M1 nhập – xuất – tồn tháng, mọi chủ hàng | 20.508 | 16.097 | −22% | 1.577 → 1.539 | 180 → 177 |
| M3 1 kho | 20.510 | 16.088 | −22% | 1.080 → 1.095 | 133 → 134 |
| M4 từ đầu năm | 20.508 | 16.146 | −21% | 1.687 → 1.695 | 194 → 193 |
| A1 phân bổ FEFO | 502 | 503 | 0 | 1,0 → 1,1 | |
| W1 ghi 100.000 dòng | 1.440.219 | 1.460.574 | +1,4% | 3.638 → 3.627 | 2.473 → 2.620 (+6%) |

Kích thước index sổ kho: `IX_InventoryLedger_Key` tăng từ 143 lên 172 MB, `IX_InventoryLedger_TxnAt` từ 129 lên 140 MB.
Seed chạy 53 → 56 giây, nằm trong sai số. Bộ kiểm thử 87/87 PASS.

**Phân mảnh:** dữ liệu đo được INSERT theo thời gian, nên `IX_InventoryLedger_Key` (khóa theo chủ hàng / SKU)
bị chèn lộn xộn và chia trang liên tục. Sau khi rebuild index thì M1 chỉ còn 10.906 reads (−47%), thay vì −22%.
Ngoài thực tế cũng vậy, nên cần rebuild hoặc reorganize định kỳ các index không chèn theo thứ tự thời gian.

Plan thực tế trước / sau (mở bằng SSMS hoặc Azure Data Studio) nằm trong [perf/](perf/):

| File | Trước | Sau |
|---|---|---|
| `M2_movement_owner_*` | seek `IX_TxnAt` + quét toàn bộ `IX_Key` | seek `IX_Key` theo chủ hàng |
| `E1_expiring_*` | seek `IX_TxnAt` + quét toàn bộ `IX_Key` | chỉ seek `IX_TxnAt` |
| `S2_stock_sku_*` | quét toàn bộ tồn | seek `UQ_InventoryBalance_Key` |

## 6. Giới hạn còn lại và hướng xử lý

Phần còn chậm là **M1, M3, M4**: để tính tồn đầu kỳ, nhập – xuất – tồn phải cộng toàn bộ lịch sử trước kỳ.
Không index nào sửa được việc đó; index chỉ làm phép quét rẻ hơn. Cách giải quyết đúng là lưu sẵn tồn cuối
của các kỳ đã khóa sổ (`sp_ClosePeriod`, Giai đoạn 6). Khi đó tồn đầu = số chốt kỳ trước + phát sinh từ đó tới đầu kỳ,
và chi phí chỉ phụ thuộc độ dài kỳ chứ không phụ thuộc số năm vận hành.
