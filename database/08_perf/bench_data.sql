/* =============================================================
   Dữ liệu đo hiệu năng (benchmark): ~2 triệu dòng sổ kho trong 2 năm.
   KHÔNG nằm trong run_all.sql. Chạy bằng: docker compose run --rm db-bench
   (dựng lại database + seed, chạy file này, rồi đo bằng bench_reports.sql).

   Vì sao INSERT thẳng thay vì gọi procedure như seed_data.sql:
     gọi sp_ReceiveGoods / sp_ConfirmPick vài trăm nghìn lần mất hàng giờ.
     Ở đây sinh trực tiếp sổ kho (set-based, GENERATE_SERIES) rồi cộng sổ ra tồn.
   Hệ quả: không có chứng từ gốc (đơn nhập, đơn xuất, phân bổ) cho phần dữ liệu này,
   nên bất biến "PICK khớp phân bổ" không đúng với nó. Database sau khi đo là đồ bỏ:
   dựng lại sạch bằng docker compose run --rm db-init.
   Bất biến "tồn = cộng sổ kho" vẫn đúng (tồn được tính từ chính sổ kho).

   Hình dạng dữ liệu (tất định, không ngẫu nhiên):
     2 kho BN01, BN02; mỗi kho 1 vị trí nhận hàng + 1.000 ô kệ
     10 chủ hàng BENCH01..BENCH10 (lẻ ở BN01, chẵn ở BN02), mỗi chủ hàng 200 SKU
     Mỗi SKU nhập một lô mỗi 30 ngày trong 730 ngày, 600 đơn vị / lô:
       RECEIVE +600 ở khu nhận → PUTAWAY −600 / +600 lên ô kệ
       → 40 lần PICK 15 đơn vị trong 40 ngày sau (20% lô chỉ bán 30 lần: còn tồn lại,
         về sau thành hàng hết hạn)
     Hạn dùng: 1/4 không hạn, 1/4 50 ngày, 1/4 180 ngày, 1/4 365 ngày
   Kết quả: ~2,1 triệu dòng sổ kho, ~97 nghìn dòng tồn, phần lớn tồn = 0
   (như thực tế sau thời gian dài vận hành: procedure không xóa dòng tồn về 0).
   ============================================================= */
USE LogisticsWMS;
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

-- Database đo là đồ bỏ: không cần log đầy đủ, tránh file log phình to
ALTER DATABASE LogisticsWMS SET RECOVERY SIMPLE;
GO

DECLARE @Start DATETIME2(3) = SYSDATETIME(),
        @Today DATE = CAST(SYSDATETIME() AS DATE);

/* ---------- Danh mục ---------- */
INSERT dbo.Warehouse (WarehouseCode, WarehouseName)
VALUES ('BN01', N'Kho đo hiệu năng 1'), ('BN02', N'Kho đo hiệu năng 2');

INSERT dbo.Zone (WarehouseId, ZoneCode, ZoneName)
SELECT w.WarehouseId, z.ZoneCode, z.ZoneName
FROM dbo.Warehouse w
CROSS JOIN (VALUES ('R', N'Khu nhận hàng'), ('S', N'Khu lưu trữ')) z (ZoneCode, ZoneName)
WHERE w.WarehouseCode IN ('BN01', 'BN02');

INSERT dbo.Location (WarehouseId, ZoneId, LocationCode, LocationType)
SELECT z.WarehouseId, z.ZoneId, 'RCV-01', 'RECEIVING'
FROM dbo.Zone z JOIN dbo.Warehouse w ON w.WarehouseId = z.WarehouseId
WHERE w.WarehouseCode IN ('BN01', 'BN02') AND z.ZoneCode = 'R';

-- S-001-01 .. S-250-04: 250 kệ x 4 tầng
INSERT dbo.Location (WarehouseId, ZoneId, LocationCode, LocationType)
SELECT z.WarehouseId, z.ZoneId,
       CONCAT('S-', FORMAT(s.value / 4 + 1, '000'), '-', FORMAT(s.value % 4 + 1, '00')), 'STORAGE'
FROM dbo.Zone z JOIN dbo.Warehouse w ON w.WarehouseId = z.WarehouseId
CROSS JOIN GENERATE_SERIES(0, 999) s
WHERE w.WarehouseCode IN ('BN01', 'BN02') AND z.ZoneCode = 'S';

INSERT dbo.Owner (OwnerCode, OwnerName)
SELECT CONCAT('BENCH', FORMAT(value, '00')), CONCAT(N'Chủ hàng đo hiệu năng ', value)
FROM GENERATE_SERIES(1, 10);

INSERT dbo.Product (OwnerId, Sku, ProductName, Uom, ShelfLifeDays)
SELECT o.OwnerId, CONCAT('B-', FORMAT(s.value, '0000')), CONCAT(N'Sản phẩm đo ', s.value), N'cái',
       CASE s.value % 4 WHEN 0 THEN NULL WHEN 1 THEN 50 WHEN 2 THEN 180 ELSE 365 END
FROM dbo.Owner o
CROSS JOIN GENERATE_SERIES(1, 200) s
WHERE o.OwnerCode LIKE 'BENCH%';

/* ---------- Lô: mỗi SKU một lô mỗi 30 ngày, lệch ngày theo SKU ---------- */
DROP TABLE IF EXISTS #BenchLot;
CREATE TABLE #BenchLot (
    LotId       INT  NOT NULL PRIMARY KEY,
    OwnerId     INT  NOT NULL,
    ProductId   INT  NOT NULL,
    WarehouseId INT  NOT NULL,
    RecvDay     DATE NOT NULL,
    StorageLoc  INT  NOT NULL,
    RcvLoc      INT  NOT NULL,
    Picks       INT  NOT NULL
);

;WITH P AS (
    SELECT p.ProductId, p.OwnerId, p.ShelfLifeDays,
           CAST(RIGHT(o.OwnerCode, 2) AS INT) AS OwnerNo,
           ROW_NUMBER() OVER (ORDER BY p.ProductId) AS Seq
    FROM dbo.Product p JOIN dbo.Owner o ON o.OwnerId = p.OwnerId
    WHERE o.OwnerCode LIKE 'BENCH%'
)
INSERT dbo.Lot (ProductId, LotNo, ManufactureDate, ExpiryDate, CreatedAt)
SELECT P.ProductId,
       CONCAT('BL', FORMAT(d.RecvDay, 'yyMMdd')),
       DATEADD(DAY, -10, d.RecvDay),
       CASE WHEN P.ShelfLifeDays IS NOT NULL THEN DATEADD(DAY, P.ShelfLifeDays - 10, d.RecvDay) END,
       DATEADD(HOUR, 8, CAST(d.RecvDay AS DATETIME2(0)))
FROM P
CROSS JOIN GENERATE_SERIES(0, 24) k
CROSS APPLY (SELECT DATEADD(DAY, -730 + k.value * 30 + P.Seq % 30, @Today) AS RecvDay) d
WHERE d.RecvDay < @Today;

INSERT #BenchLot (LotId, OwnerId, ProductId, WarehouseId, RecvDay, StorageLoc, RcvLoc, Picks)
SELECT lot.LotId, p.OwnerId, p.ProductId, w.WarehouseId,
       CAST(lot.CreatedAt AS DATE),
       stg.LocationId, rcv.LocationId,
       CASE WHEN h.H % 5 = 0 THEN 30 ELSE 40 END
FROM dbo.Lot lot
JOIN dbo.Product p ON p.ProductId = lot.ProductId
JOIN dbo.Owner o   ON o.OwnerId = p.OwnerId
JOIN dbo.Warehouse w
  ON w.WarehouseCode = CASE WHEN CAST(RIGHT(o.OwnerCode, 2) AS INT) % 2 = 1 THEN 'BN01' ELSE 'BN02' END
CROSS APPLY (SELECT CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', lot.LotId, 'bench')) AS BINARY(3)) AS INT) AS H) h
JOIN dbo.Location rcv ON rcv.WarehouseId = w.WarehouseId AND rcv.LocationCode = 'RCV-01'
JOIN dbo.Location stg ON stg.WarehouseId = w.WarehouseId
                     AND stg.LocationCode = CONCAT('S-', FORMAT(h.H % 1000 / 4 + 1, '000'), '-',
                                                   FORMAT(h.H % 4 + 1, '00'))
WHERE o.OwnerCode LIKE 'BENCH%';

/* ---------- Sổ kho: sinh theo thứ tự thời gian (LedgerId tăng theo TxnAt như thực tế) ---------- */
INSERT dbo.InventoryLedger WITH (TABLOCK)
       (TxnAt, TxnType, OwnerId, ProductId, LotId, LocationId, QtyChange, RefType, RefId, RefNo, CreatedBy)
SELECT e.TxnAt, e.TxnType, b.OwnerId, b.ProductId, b.LotId, e.LocationId, e.Qty,
       'BENCH', b.LotId, 'BENCH', N'bench'
FROM #BenchLot b
CROSS APPLY (
    SELECT DATEADD(HOUR, 8,  CAST(b.RecvDay AS DATETIME2(0))), 'RECEIVE', b.RcvLoc,      600
    UNION ALL
    SELECT DATEADD(HOUR, 10, CAST(b.RecvDay AS DATETIME2(0))), 'PUTAWAY', b.RcvLoc,     -600
    UNION ALL
    SELECT DATEADD(HOUR, 10, CAST(b.RecvDay AS DATETIME2(0))), 'PUTAWAY', b.StorageLoc,  600
    UNION ALL
    -- Bán từ ngày hôm sau, mỗi ngày một lần; chỉ tới hôm qua
    SELECT DATEADD(MINUTE, b.LotId % 480, DATEADD(HOUR, 8, CAST(DATEADD(DAY, s.value, b.RecvDay) AS DATETIME2(0)))),
           'PICK', b.StorageLoc, -15
    FROM GENERATE_SERIES(1, b.Picks) s
    WHERE DATEADD(DAY, s.value, b.RecvDay) < @Today
) e (TxnAt, TxnType, LocationId, Qty)
ORDER BY e.TxnAt
OPTION (MAXDOP 1);

/* ---------- Tồn = cộng sổ kho theo chủ hàng + sản phẩm + lô + vị trí ---------- */
INSERT dbo.InventoryBalance (OwnerId, ProductId, LotId, LocationId, OnHandQty, AllocatedQty, UpdatedAt)
SELECT g.OwnerId, g.ProductId, g.LotId, g.LocationId, SUM(g.QtyChange), 0, MAX(g.TxnAt)
FROM dbo.InventoryLedger g
JOIN #BenchLot b ON b.LotId = g.LotId
GROUP BY g.OwnerId, g.ProductId, g.LotId, g.LocationId;

/* ---------- Cập nhật thống kê để trình tối ưu thấy đúng kích thước mới ---------- */
UPDATE STATISTICS dbo.InventoryLedger WITH FULLSCAN;
UPDATE STATISTICS dbo.InventoryBalance WITH FULLSCAN;
UPDATE STATISTICS dbo.Lot WITH FULLSCAN;
UPDATE STATISTICS dbo.Location WITH FULLSCAN;
UPDATE STATISTICS dbo.Product WITH FULLSCAN;

/* ---------- Tổng kết ---------- */
DECLARE @Ledger INT = (SELECT COUNT(*) FROM dbo.InventoryLedger),
        @Bal    INT = (SELECT COUNT(*) FROM dbo.InventoryBalance),
        @Zero   INT = (SELECT COUNT(*) FROM dbo.InventoryBalance WHERE OnHandQty = 0),
        @Lots   INT = (SELECT COUNT(*) FROM dbo.Lot);

PRINT CONCAT(N'Benchmark: sổ kho ', FORMAT(@Ledger, 'N0'), N' dòng, tồn ', FORMAT(@Bal, 'N0'),
             N' dòng (', @Zero * 100 / @Bal, N'% bằng 0), lô ', FORMAT(@Lots, 'N0'),
             N'. Thời gian: ', DATEDIFF(SECOND, @Start, SYSDATETIME()), ' s');
GO
