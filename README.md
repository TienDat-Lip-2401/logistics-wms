# Logistics WMS — Quản lý kho 3PL trên SQL Server

Hệ thống quản lý kho cho đơn vị logistics bên thứ ba (3PL): lưu kho hộ nhiều chủ hàng, quản lý hàng theo
**vị trí – lô – hạn dùng**, nhập kho, xuất kho theo **FEFO**, sổ kho và báo cáo tồn.
Toàn bộ logic nghiệp vụ viết bằng **T-SQL** trên SQL Server 2022: stored procedure, transaction, ràng buộc,
trigger, báo cáo, kèm bộ kiểm thử tự động và đo hiệu năng trên 2 triệu dòng.

**Điểm chính**

- Tồn kho có **sổ kho chỉ thêm, không sửa** (append-only ledger). Mọi thay đổi tồn đều ghi sổ
  trong cùng transaction; bất biến "tồn = tổng sổ kho" được kiểm thử.
- **Phân bổ FEFO** cho cả đơn bằng một câu SQL set-based (window function lũy kế, không cursor).
  Thiếu ở bất kỳ dòng nào thì từ chối cả đơn.
- **Chống tranh chấp:** hai phiên giành cùng một lô hàng không làm khả dụng bị âm. Có bài kiểm thử
  chạy hai phiên `sqlcmd` song song.
- **87 kiểm tra tự động** chạy bằng một lệnh, có mã thoát để dùng được trong CI.
- **Index chọn theo số đo:** báo cáo giảm 90–95% logical reads trên 2 triệu dòng sổ kho. Các phương án
  bị loại cũng được ghi lại kèm lý do ([docs/performance.md](docs/performance.md)).
- **Chạy bằng một lệnh** `docker compose up -d`: SQL Server, database và 90 ngày dữ liệu mẫu.

## Mục lục

1. [Phạm vi](#phạm-vi)
2. [Nghiệp vụ](#nghiệp-vụ)
3. [Thiết kế dữ liệu](#thiết-kế-dữ-liệu)
4. [Quyết định thiết kế](#quyết-định-thiết-kế)
5. [Cách chạy](#cách-chạy)
6. [Ví dụ: một vòng nhập – xuất](#ví-dụ-một-vòng-nhập--xuất)
7. [Báo cáo](#báo-cáo)
8. [Kiểm thử](#kiểm-thử)
9. [Hiệu năng](#hiệu-năng)
10. [Cấu trúc thư mục](#cấu-trúc-thư-mục)

## Phạm vi

| Phần | Trạng thái |
|---|---|
| Danh mục: chủ hàng, sản phẩm, kho, khu, vị trí, lô | ✅ |
| Nhập kho: tạo, duyệt, hủy đơn; nhận hàng theo lô (thiếu / thừa); cất lên kệ nhiều đợt | ✅ |
| Xuất kho: tạo đơn, phân bổ FEFO, lấy hàng, hủy đơn và nhả hàng đã giữ | ✅ |
| Sổ kho, tồn kho, trigger chặn sửa / xóa sổ | ✅ |
| Báo cáo: nhập – xuất – tồn, tồn theo vị trí, hàng sắp hết hạn | ✅ |
| Dữ liệu mẫu, kiểm thử tự động, đo hiệu năng | ✅ |
| Vận chuyển: chuyến xe, trạng thái vận đơn, giao hàng, COD | Lộ trình (đã có thiết kế trong [business-flows.md](docs/business-flows.md) mục 4) |
| Tài chính: phí lưu kho, đối soát COD, khóa sổ kỳ | Lộ trình (các file trong `transport/`, `billing/` hiện là khung) |

## Nghiệp vụ

Chi tiết từng bước, sơ đồ trạng thái và ngoại lệ có trong [docs/business-flows.md](docs/business-flows.md).

```mermaid
flowchart LR
    A[Đơn nhập<br/>Draft → Confirmed] -->|sp_ReceiveGoods| B[Khu nhận hàng<br/>RECEIVING]
    B -->|sp_PutAway| C[Ô kệ<br/>STORAGE]
    C -->|sp_AllocateStock<br/>FEFO, giữ hàng| D[Đơn xuất<br/>Allocated]
    D -->|sp_ConfirmPick| E[Đơn xuất<br/>Picked]
```

**Ba con số tồn kho** cho mỗi tổ hợp *chủ hàng + sản phẩm + lô + vị trí*:

| | Ý nghĩa |
|---|---|
| Tồn thực tế (`OnHandQty`) | Hàng đang nằm ở vị trí |
| Đã giữ (`AllocatedQty`) | Đã phân bổ cho đơn xuất, chưa lấy |
| Khả dụng (`AvailableQty`) | `Tồn − Đã giữ`; là cột tính, không lưu. Đơn mới chỉ được lấy từ số này |

**Quy tắc FEFO** (`sp_AllocateStock`): chỉ lấy hàng ở ô kệ `STORAGE` đang hoạt động, đúng chủ hàng và đúng kho,
bỏ lô đã hết hạn. Thứ tự lấy: hạn dùng sớm nhất, rồi lô nhận vào kho trước, rồi mã vị trí. Một dòng đơn
có thể lấy từ nhiều lô và nhiều vị trí.

| Procedure | Việc làm |
|---|---|
| `sp_CreateInboundOrder`, `sp_ConfirmInboundOrder`, `sp_CancelInboundOrder` | Tạo / duyệt / hủy đơn nhập |
| `sp_ReceiveGoods` | Nhận hàng theo lô vào khu nhận hàng; ghi chênh lệch thiếu / thừa; tạo lô, tự tính hạn dùng |
| `sp_PutAway` | Cất hàng lên ô kệ, cho phép nhiều đợt, chặn cất vượt số đã nhận |
| `sp_CreateOutboundOrder` | Tạo đơn xuất (người nhận, COD) |
| `sp_AllocateStock` | Phân bổ FEFO cho cả đơn, giữ hàng |
| `sp_ConfirmPick` | Lấy hàng: trừ tồn, ghi sổ; chặn lô đã hết hạn kể từ lúc phân bổ |
| `sp_CancelOutboundOrder` | Hủy đơn, nhả đúng phần hàng đã giữ |

Lỗi nghiệp vụ trả về bằng `THROW` với mã theo dải (510xx nhập, 520xx xuất, 530xx báo cáo) và thông báo
tiếng Việt nêu rõ dòng sai. Ví dụ:

```
Msg 52013: Không đủ hàng khả dụng cho đơn OB-20261203-000890: BANH-QB-S cần 500, khả dụng 161.
           Không dòng nào được phân bổ.
```

## Thiết kế dữ liệu

ERD đầy đủ (Mermaid, 29 khóa ngoại) có trong [docs/erd.md](docs/erd.md).

| Nhóm | Bảng |
|---|---|
| Danh mục | `Owner`, `Product`, `Warehouse`, `Zone`, `Location`, `Lot` |
| Nhập | `InboundOrder`, `InboundOrderLine`, `Receipt`, `ReceiptLine`, `PutAwayLine` |
| Xuất | `OutboundOrder`, `OutboundOrderLine`, `Allocation` |
| Tồn kho | `InventoryBalance` (tồn hiện tại), `InventoryLedger` (sổ kho) |

## Quyết định thiết kế

**1. Tồn kho = sổ kho chỉ thêm + bảng tồn cập nhật trong cùng transaction**

Mỗi lần tồn thực tế thay đổi sẽ ghi một dòng `InventoryLedger` có dấu (+/−), kèm loại phát sinh
(`RECEIVE`, `PUTAWAY`, `PICK`...) và chứng từ gốc. Trigger `trg_InventoryLedger_ReadOnly` chặn UPDATE và DELETE;
ghi sai thì ghi thêm dòng điều chỉnh. Nhờ vậy truy được mọi con số về chứng từ, và tính được tồn tại bất kỳ
thời điểm nào trong quá khứ (báo cáo nhập – xuất – tồn dựa vào điều này).
`InventoryBalance` giữ số hiện tại để phân bổ và tra cứu nhanh, không phải cộng cả sổ.

**2. Cập nhật tồn trong procedure, không dùng trigger**

Ghi sổ và cộng / trừ tồn nằm cùng một procedure, cùng một transaction. Logic hiện rõ ở một chỗ, kiểm soát được
thứ tự khóa dòng (quan trọng khi chống tranh chấp) và báo lỗi nghiệp vụ có ngữ cảnh. Trigger chỉ dùng
cho việc bảo vệ dữ liệu: chặn sửa sổ kho.

**3. Để database tự chặn dữ liệu sai**

- `CHECK`: tồn không âm, đã giữ không vượt tồn, số lượng > 0, trạng thái hợp lệ.
- **Khóa ngoại kép**, ví dụ `(OwnerId, ProductId) → Product` hay `(ProductId, LotId) → Lot`: database tự bảo đảm
  đơn không chứa hàng của chủ hàng khác, lô thuộc đúng sản phẩm, kể cả khi sửa dữ liệu trực tiếp.
- Không bao giờ xóa chứng từ: hủy là chuyển sang `Cancelled` và bắt buộc ghi lý do.

**4. Chống tranh chấp khi nhiều người thao tác cùng lúc**

- Chuyển trạng thái bằng một câu `UPDATE ... WHERE Status = 'Draft'`. Người đến sau sẽ cập nhật 0 dòng và nhận lỗi rõ ràng.
- Phân bổ đọc các dòng tồn ứng viên `WITH (UPDLOCK)`: đơn thứ hai muốn giữ cùng lô phải chờ, tới lượt thì
  đọc số khả dụng đã giảm.
- `SET XACT_ABORT ON` cùng `TRY...CATCH` và `THROW` ở mọi procedure: lỗi giữa chừng thì hủy toàn bộ, không để lại dữ liệu dở dang.

**5. Set-based, không vòng lặp**

Nhiều dòng chứng từ được truyền vào bằng table-valued parameter (`tvp_OrderLines`, `tvp_ReceiptLines`, `tvp_PutAwayLines`).
FEFO tính bằng `ROW_NUMBER()` và `SUM() OVER (... ROWS UNBOUNDED PRECEDING)` cho cả đơn trong một câu lệnh.
Dùng `OUTPUT` để lấy lại các dòng vừa cập nhật mà không phải đọc lại. Số chứng từ cấp bằng `SEQUENCE`:
không trùng khi tạo đơn đồng thời và không cần khóa.

## Cách chạy

Yêu cầu: Docker Desktop.

```bash
cp .env.example .env                  # rồi đổi MSSQL_SA_PASSWORD
docker compose up -d                  # SQL Server + dựng database + dữ liệu mẫu (khoảng 1 phút)
```

| Lệnh | Tác dụng |
|---|---|
| `docker compose run --rm db-init` | Dựng lại database từ đầu (xóa dữ liệu cũ) |
| `docker compose run --rm db-test` | Dựng lại database rồi chạy toàn bộ kiểm thử |
| `docker compose run --rm db-bench` | Đo hiệu năng trên ~2 triệu dòng (database đo là đồ bỏ, xong thì chạy `db-init`) |
| `docker compose logs db-init` | Xem kết quả lần dựng database gần nhất |
| `docker compose down` / `down -v` | Tắt, giữ dữ liệu / tắt và xóa sạch |

Kết nối bằng SSMS hoặc Azure Data Studio: server `localhost,1433`, SQL Server Authentication, user `sa`,
mật khẩu trong `.env`, bật **Trust server certificate**.

Không dùng Docker:

```bash
cd database                           # bắt buộc: :r trong run_all.sql dùng đường dẫn tương đối
sqlcmd -S "(localdb)\MSSQLLocalDB" -E -i run_all.sql
```

**Dữ liệu mẫu** ([06_seed/seed_data.sql](database/06_seed/seed_data.sql)) gồm 3 chủ hàng (tên hư cấu), 2 kho,
50 vị trí, 100 SKU và 90 ngày hoạt động: khoảng 200 đơn nhập, 900 đơn xuất, 3.400 dòng sổ kho.
Mọi nghiệp vụ trong dữ liệu mẫu đều chạy qua đúng các stored procedure thật, sau đó thời gian được dời về
ngày giả lập. Cuối script tự kiểm tra bất biến tồn kho. Dữ liệu tất định: dựng lại lần nào cũng ra cùng một bộ,
với ngày tính tương đối theo hôm nay. Hôm nay luôn có đơn đang chờ xử lý, lô đã hết hạn hoặc sắp hết hạn,
và hàng còn nằm ở khu nhận hàng.

## Ví dụ: một vòng nhập – xuất

Chạy trên dữ liệu mẫu (chủ hàng `ADF`, kho `HN01`):

```sql
-- 1. Tạo và duyệt đơn nhập 100 gói
DECLARE @L dbo.tvp_OrderLines, @InNo VARCHAR(30);
INSERT @L VALUES (1, 'BANH-QB-S', 100);
EXEC dbo.sp_CreateInboundOrder @OwnerCode = 'ADF', @WarehouseCode = 'HN01',
     @Lines = @L, @InboundNo = @InNo OUTPUT;
EXEC dbo.sp_ConfirmInboundOrder @InboundNo = @InNo;

-- 2. Nhận hàng: thực tế về 96 gói (đơn ghi nhận thiếu 4)
DECLARE @R dbo.tvp_ReceiptLines;
INSERT @R (Sku, LotNo, ManufactureDate, ExpiryDate, Qty)
VALUES ('BANH-QB-S', 'DEMO-01', DATEADD(DAY, -5, GETDATE()), DATEADD(DAY, 200, GETDATE()), 96);
EXEC dbo.sp_ReceiveGoods @InboundNo = @InNo, @LocationCode = 'RCV-01',
     @ReceivedBy = N'Thủ kho', @Lines = @R;

-- 3. Cất lên 2 ô kệ
DECLARE @P dbo.tvp_PutAwayLines;
INSERT @P (Sku, LotNo, ToLocationCode, Qty)
VALUES ('BANH-QB-S', 'DEMO-01', 'A-01-01', 60), ('BANH-QB-S', 'DEMO-01', 'A-01-02', 36);
EXEC dbo.sp_PutAway @InboundNo = @InNo, @PutAwayBy = N'Thủ kho', @Lines = @P;

-- 4. Đơn xuất 70 gói → phân bổ FEFO → lấy hàng
DECLARE @O dbo.tvp_OrderLines, @OutNo VARCHAR(30);
INSERT @O VALUES (1, 'BANH-QB-S', 70);
EXEC dbo.sp_CreateOutboundOrder @OwnerCode = 'ADF', @WarehouseCode = 'HN01',
     @ReceiverName = N'Người nhận', @ReceiverPhone = '0900000000',
     @DeliveryAddress = N'Hà Nội', @CodAmount = 150000,
     @Lines = @O, @OutboundNo = @OutNo OUTPUT;
EXEC dbo.sp_AllocateStock @OutboundNo = @OutNo;
EXEC dbo.sp_ConfirmPick   @OutboundNo = @OutNo, @PickedBy = N'Thủ kho';

-- 5. Xem tồn
EXEC dbo.rpt_StockByLocation @OwnerCode = 'ADF', @Sku = 'BANH-QB-S';
```

Lô `DEMO-01` hết hạn sớm hơn các lô có sẵn nên FEFO lấy nó trước: 60 gói ở `A-01-01` và 10 gói ở `A-01-02`.
Kết quả ở `HN01`:

| Vị trí | Lô | Hạn dùng | Tồn | Khả dụng | Thứ tự xuất FEFO |
|---|---|---|---|---|---|
| A-01-02 | DEMO-01 | +200 ngày | 26 | 26 | 1 |
| A-01-03 | L261010-196 | +213 ngày | 3 | 3 | 2 |
| A-01-03 | L261111-322 | +240 ngày | 132 | 132 | 3 |

## Báo cáo

Ba stored procedure chỉ đọc, trong [database/05_reports/](database/05_reports/):

```sql
-- Nhập – xuất – tồn theo kỳ (đọc sổ kho; có dòng cộng theo chủ hàng – kho)
EXEC dbo.rpt_InventoryMovement @FromDate = '2026-11-01', @ToDate = '2026-11-30', @OwnerCode = 'HMC';

-- Tồn hiện tại theo vị trí – lô – hạn dùng, kèm thứ tự sẽ xuất theo FEFO
EXEC dbo.rpt_StockByLocation @WarehouseCode = 'HN01', @Sku = 'SUA-CU-S';

-- Lô sắp hết hạn / đã hết hạn, kèm dự báo số lượng còn tồn khi hết hạn (phải hủy)
EXEC dbo.rpt_ExpiringStock @Days = 30;
```

| Báo cáo | Kỹ thuật chính |
|---|---|
| `rpt_InventoryMovement` | Chuỗi CTE; cộng có điều kiện trên sổ kho trong một lần đọc; `GROUPING SETS` cho dòng cộng |
| `rpt_StockByLocation` | `SUM() OVER (PARTITION BY vị trí)`; `ROW_NUMBER()` theo cùng quy tắc FEFO với `sp_AllocateStock` |
| `rpt_ExpiringStock` | `STRING_AGG` vị trí; tốc độ bán 30 ngày từ sổ PICK; lũy kế `SUM() OVER (ORDER BY hạn dùng)` để dự báo lô nào bán không kịp |

## Kiểm thử

```bash
docker compose run --rm db-test
```

Lệnh này dựng lại database từ đầu rồi chạy các bài trong [database/07_tests/](database/07_tests/). Mỗi kiểm tra in
`PASS` / `FAIL`; cuối cùng in bảng tổng kết, và nếu có kiểm tra thất bại thì lệnh trả mã lỗi khác 0.

| Nhóm | Số kiểm tra | Nội dung |
|---|---|---|
| Nhập hàng | 25 | Trạng thái, nhận thiếu / thừa, lô và hạn dùng, cất nhiều đợt, chặn cất vượt |
| Phân bổ FEFO | 13 | Thứ tự hạn dùng, bỏ lô hết hạn và khu nhận hàng, nhiều lô / vị trí, thiếu thì từ chối cả đơn |
| Xuất hàng | 16 | Lấy hàng, hủy và nhả hàng, chặn chuyển trạng thái sai, lô hết hạn sau phân bổ |
| Báo cáo | 19 | Số liệu từng báo cáo so với giá trị tính tay |
| Tranh chấp | 5 | Hai phiên `sqlcmd` chạy song song giành cùng một lô |
| Bất biến tồn kho | 9 | Tồn = tổng sổ kho, đã giữ = tổng phân bổ đang giữ, sổ kho không sửa / xóa được |

Kết quả hiện tại: **87/87 PASS**. Bài tranh chấp cũng chạy tay được trong SSMS (SQLCMD Mode); hướng dẫn ở đầu
`test_concurrent_allocation.sql`.

## Hiệu năng

Index được chọn theo số đo trên khoảng 2 triệu dòng sổ kho (tương đương 2 năm vận hành), có so sánh trước / sau
và lưu plan thực tế (`.sqlplan`). Chi tiết trong [docs/performance.md](docs/performance.md).

| Báo cáo | Logical reads trước → sau |
|---|---|
| Hàng sắp hết hạn | 20.675 → 1.734 (−92%) |
| Nhập – xuất – tồn, lọc 1 chủ hàng | 20.510 → 2.120 (−90%) |
| Tồn của 1 SKU | 4.723 → 243 (−95%) |

Chi phí ghi sổ kho tăng 1,4%. Hai phương án đã thử rồi **loại** vì số đo không ủng hộ: columnstore
(chậm khi dữ liệu mới còn nằm trong delta store) và index có lọc trên tồn (lợi ích dưới 10%).

## Cấu trúc thư mục

```
database/
  00_create_database.sql   Tạo database
  01_tables/               Danh mục, nhập, xuất, tồn kho (+ vận chuyển, tài chính: khung)
  02_types/                Table-valued type
  03_procedures/           inbound / outbound (+ inventory, transport, billing: khung)
  04_triggers/             Chặn sửa sổ kho
  05_reports/              Báo cáo
  06_seed/                 Dữ liệu mẫu
  07_tests/                Kiểm thử
  08_perf/                 Dữ liệu ~2 triệu dòng + script đo hiệu năng (không nằm trong run_all)
  run_all.sql              Chạy toàn bộ theo thứ tự
docs/
  business-flows.md        Luồng nghiệp vụ, trạng thái, ngoại lệ
  erd.md                   Sơ đồ quan hệ dữ liệu
  performance.md, perf/    Đo hiệu năng, plan trước / sau
scripts/                   init-db.sh, run-tests.sh, run-bench.sh (chạy trong container)
docker-compose.yml         SQL Server 2022 + dựng database / kiểm thử / đo hiệu năng
```

**Công nghệ:** SQL Server 2022 (T-SQL), Docker Compose, sqlcmd, Mermaid.
