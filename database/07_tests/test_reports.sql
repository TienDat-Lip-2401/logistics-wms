/* =============================================================
   Kiểm thử 3 báo cáo với dữ liệu biết trước. Chủ hàng T_RPT, kho T_RP1 (và T_RP2).

   Diễn biến (kho T_RP1):
     10 ngày trước : nhập SUA lô L1 (hạn +40) 100 → A-01-01
      5 ngày trước : xuất SUA 30 (lấy từ L1)
     hôm nay       : nhập SUA L2 (hạn +20) 50 → A-01-02, SUA L3 (hạn +25) 20 → A-01-03
                     nhập BANH B1 (hạn +5) 40 → A-01-01, BANH B0 8 → A-01-04 (rồi cho hết hạn hôm qua)
                     xuất BANH 10 (lấy từ B1), giữ SUA 20 cho một đơn (giữ ở L2, chưa lấy)
   Kho T_RP2: hôm nay nhập SUA L1 25 → A-01-01.

   Sổ kho chỉ cho thêm; để có tồn đầu kỳ, bài thử lùi giờ các dòng sổ kho bằng cách tắt trigger
   trong một transaction (giống bước nạp lịch sử của seed_data.sql).
   ============================================================= */
USE LogisticsWMS;
GO
SET NOCOUNT ON;
EXEC test.SetSuite N'Báo cáo';

DECLARE @Today DATE = CAST(SYSDATETIME() AS DATE),
        @eL1 DATE, @eL2 DATE, @eL3 DATE, @eB1 DATE, @eB0 DATE, @F DATE, @T DATE,
        @OB VARCHAR(30), @OB2 VARCHAR(30), @OB3 VARCHAR(30),
        @err INT, @msg NVARCHAR(2048), @v NVARCHAR(4000);

SELECT @eL1 = DATEADD(DAY, 40, @Today), @eL2 = DATEADD(DAY, 20, @Today), @eL3 = DATEADD(DAY, 25, @Today),
       @eB1 = DATEADD(DAY, 5, @Today),  @eB0 = DATEADD(DAY, 3, @Today);

EXEC test.CreateMaster 'T_RPT', 'T_RP1';
EXEC test.CreateMaster 'T_RPT', 'T_RP2';
EXEC test.AddProduct 'T_RPT', 'SUA', 120;
EXEC test.AddProduct 'T_RPT', 'BANH', 180;

-- 10 ngày trước: nhập L1
EXEC test.StockIn 'T_RPT', 'T_RP1', 'SUA', 'L1', @eL1, 100, 'A-01-01';
BEGIN TRAN;
    DISABLE TRIGGER dbo.trg_InventoryLedger_ReadOnly ON dbo.InventoryLedger;
    UPDATE g SET TxnAt = DATEADD(HOUR, 9, CAST(DATEADD(DAY, -10, @Today) AS DATETIME2(0)))
    FROM dbo.InventoryLedger g JOIN dbo.Owner o ON o.OwnerId = g.OwnerId
    WHERE o.OwnerCode = 'T_RPT';
    ENABLE TRIGGER dbo.trg_InventoryLedger_ReadOnly ON dbo.InventoryLedger;
COMMIT;

-- 5 ngày trước: xuất 30
EXEC test.CreateOutbound 'T_RPT', 'T_RP1', 'SUA', 30, @OutboundNo = @OB OUTPUT;
EXEC dbo.sp_AllocateStock @OutboundNo = @OB;
EXEC dbo.sp_ConfirmPick @OutboundNo = @OB;
BEGIN TRAN;
    DISABLE TRIGGER dbo.trg_InventoryLedger_ReadOnly ON dbo.InventoryLedger;
    UPDATE dbo.InventoryLedger SET TxnAt = DATEADD(HOUR, 10, CAST(DATEADD(DAY, -5, @Today) AS DATETIME2(0)))
    WHERE TxnType = 'PICK' AND RefNo = @OB;
    ENABLE TRIGGER dbo.trg_InventoryLedger_ReadOnly ON dbo.InventoryLedger;
COMMIT;

-- Hôm nay
EXEC test.StockIn 'T_RPT', 'T_RP1', 'SUA',  'L2', @eL2, 50, 'A-01-02';
EXEC test.StockIn 'T_RPT', 'T_RP1', 'SUA',  'L3', @eL3, 20, 'A-01-03';
EXEC test.StockIn 'T_RPT', 'T_RP1', 'BANH', 'B1', @eB1, 40, 'A-01-01';
EXEC test.StockIn 'T_RPT', 'T_RP1', 'BANH', 'B0', @eB0,  8, 'A-01-04';
EXEC test.StockIn 'T_RPT', 'T_RP2', 'SUA',  'L1', @eL1, 25, 'A-01-01';

UPDATE lot SET ExpiryDate = DATEADD(DAY, -1, @Today)
FROM dbo.Lot lot JOIN dbo.Product p ON p.ProductId = lot.ProductId JOIN dbo.Owner o ON o.OwnerId = p.OwnerId
WHERE o.OwnerCode = 'T_RPT' AND p.Sku = 'BANH' AND lot.LotNo = 'B0';

EXEC test.CreateOutbound 'T_RPT', 'T_RP1', 'BANH', 10, @OutboundNo = @OB2 OUTPUT;
EXEC dbo.sp_AllocateStock @OutboundNo = @OB2;
EXEC dbo.sp_ConfirmPick @OutboundNo = @OB2;
EXEC test.CreateOutbound 'T_RPT', 'T_RP1', 'SUA', 20, @OutboundNo = @OB3 OUTPUT;
EXEC dbo.sp_AllocateStock @OutboundNo = @OB3;

/* =============================================================
   1. Nhập – xuất – tồn
   ============================================================= */
CREATE TABLE #Mv (Owner VARCHAR(20), Wh VARCHAR(20), Sku NVARCHAR(50), Name NVARCHAR(200), Uom NVARCHAR(20),
                  Opening INT, QtyIn INT, QtyOut INT, Adjust INT, Transfer INT, Closing INT);

SELECT @F = DATEADD(DAY, -7, @Today), @T = @Today;
INSERT #Mv EXEC dbo.rpt_InventoryMovement @FromDate = @F, @ToDate = @T, @OwnerCode = 'T_RPT', @WarehouseCode = 'T_RP1';

SET @v = (SELECT CONCAT(Opening, '|', QtyIn, '|', QtyOut, '|', Adjust, '|', Transfer, '|', Closing) FROM #Mv WHERE Sku = 'SUA');
EXEC test.AssertEquals N'NXT: SUA tồn đầu 100 + nhập 70 − xuất 30 = tồn cuối 140 (cất hàng không tính)', N'100|70|30|0|0|140', @v;

SET @v = (SELECT CONCAT(Opening, '|', QtyIn, '|', QtyOut, '|', Adjust, '|', Transfer, '|', Closing) FROM #Mv WHERE Sku = 'BANH');
EXEC test.AssertEquals N'NXT: BANH nhập 48 − xuất 10 = 38 (giữ hàng chưa lấy không tính là xuất)', N'0|48|10|0|0|38', @v;

SET @v = (SELECT CONCAT(Opening, '|', QtyIn, '|', QtyOut, '|', Adjust, '|', Transfer, '|', Closing) FROM #Mv WHERE Sku = N'Cộng');
EXEC test.AssertEquals N'NXT: dòng Cộng của chủ hàng – kho (GROUPING SETS)', N'100|118|40|0|0|178', @v;

-- Kỳ không có phát sinh: chỉ có tồn đầu = tồn cuối; BANH (toàn số 0) không hiện
DELETE #Mv;
SELECT @F = DATEADD(DAY, -7, @Today), @T = DATEADD(DAY, -6, @Today);
INSERT #Mv EXEC dbo.rpt_InventoryMovement @FromDate = @F, @ToDate = @T, @OwnerCode = 'T_RPT', @WarehouseCode = 'T_RP1';
SET @v = (SELECT STRING_AGG(CONCAT(Sku, '=', Opening, '|', QtyIn, '|', QtyOut, '|', Closing), ',')
                 WITHIN GROUP (ORDER BY CASE WHEN Sku = N'Cộng' THEN 1 ELSE 0 END, Sku) FROM #Mv);
EXEC test.AssertEquals N'NXT: kỳ không phát sinh → tồn đầu = tồn cuối, bỏ dòng toàn số 0',
     N'SUA=100|0|0|100,Cộng=100|0|0|100', @v;

-- Kỳ chứa ngày nhập: hàng nhập nằm ở cột Nhập, không ở Tồn đầu
DELETE #Mv;
SELECT @F = DATEADD(DAY, -12, @Today), @T = DATEADD(DAY, -8, @Today);
INSERT #Mv EXEC dbo.rpt_InventoryMovement @FromDate = @F, @ToDate = @T, @OwnerCode = 'T_RPT', @WarehouseCode = 'T_RP1';
SET @v = (SELECT CONCAT(Opening, '|', QtyIn, '|', QtyOut, '|', Adjust, '|', Transfer, '|', Closing) FROM #Mv WHERE Sku = 'SUA');
EXEC test.AssertEquals N'NXT: kỳ chứa ngày nhập → nhập 100, tồn đầu 0', N'0|100|0|0|0|100', @v;

-- Không lọc kho: tách theo từng kho
DELETE #Mv;
SELECT @F = DATEADD(DAY, -7, @Today), @T = @Today;
INSERT #Mv EXEC dbo.rpt_InventoryMovement @FromDate = @F, @ToDate = @T, @OwnerCode = 'T_RPT';
SET @v = (SELECT STRING_AGG(CONCAT(Wh, ':', Sku, '=', Closing), ',')
                 WITHIN GROUP (ORDER BY Wh, CASE WHEN Sku = N'Cộng' THEN 1 ELSE 0 END, Sku) FROM #Mv);
EXEC test.AssertEquals N'NXT: không lọc kho → mỗi kho một nhóm, có dòng Cộng riêng',
     N'T_RP1:BANH=38,T_RP1:SUA=140,T_RP1:Cộng=178,T_RP2:SUA=25,T_RP2:Cộng=25', @v;

-- Toàn hệ thống (cả dữ liệu mẫu): tồn cuối đến hôm nay = tồn hiện tại
DELETE #Mv;
SELECT @F = DATEADD(DAY, -30, @Today), @T = @Today;
INSERT #Mv EXEC dbo.rpt_InventoryMovement @FromDate = @F, @ToDate = @T;
SET @v = (
    SELECT COUNT(*)
    FROM (SELECT Owner, Wh, Sku, Closing FROM #Mv WHERE Sku <> N'Cộng') m
    FULL JOIN (SELECT o.OwnerCode, w.WarehouseCode, p.Sku, SUM(b.OnHandQty) AS Qty
               FROM dbo.InventoryBalance b
               JOIN dbo.Owner o ON o.OwnerId = b.OwnerId
               JOIN dbo.Product p ON p.ProductId = b.ProductId
               JOIN dbo.Location loc ON loc.LocationId = b.LocationId
               JOIN dbo.Warehouse w ON w.WarehouseId = loc.WarehouseId
               GROUP BY o.OwnerCode, w.WarehouseCode, p.Sku
               HAVING SUM(b.OnHandQty) <> 0) b
      ON b.OwnerCode = m.Owner AND b.WarehouseCode = m.Wh AND b.Sku = m.Sku
    WHERE ISNULL(m.Closing, 0) <> ISNULL(b.Qty, 0));
EXEC test.AssertEquals N'NXT: toàn hệ thống, tồn cuối tới hôm nay khớp tồn hiện tại từng SKU – kho', N'0', @v;

SELECT @F = @Today, @T = DATEADD(DAY, -1, @Today), @err = NULL;
BEGIN TRY EXEC dbo.rpt_InventoryMovement @FromDate = @F, @ToDate = @T; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'NXT: từ ngày sau đến ngày → lỗi', 53001, @err, @msg;

SET @err = NULL;
BEGIN TRY EXEC dbo.rpt_InventoryMovement @FromDate = @Today, @ToDate = @Today, @OwnerCode = 'KHONG-CO'; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'NXT: mã chủ hàng không tồn tại → lỗi', 53002, @err, @msg;

/* =============================================================
   2. Tồn theo vị trí
   ============================================================= */
CREATE TABLE #St (Wh VARCHAR(20), Zone VARCHAR(20), Loc VARCHAR(30), LocType VARCHAR(20), Owner VARCHAR(20),
                  Sku VARCHAR(50), Name NVARCHAR(200), Uom NVARCHAR(20), LotNo VARCHAR(50),
                  Mfg DATE, Expiry DATE, DaysLeft INT, ExpiryStatus NVARCHAR(30),
                  OnHand INT, Allocated INT, Available INT, LocTotal INT, FefoRank BIGINT);
INSERT #St EXEC dbo.rpt_StockByLocation @WarehouseCode = 'T_RP1', @OwnerCode = 'T_RPT';

SET @v = (SELECT STRING_AGG(CONCAT(Loc, ':', LotNo, ':', OnHand, '/', Allocated, '/', Available, ':', FefoRank), ',')
                 WITHIN GROUP (ORDER BY Loc) FROM #St WHERE Sku = 'SUA');
EXEC test.AssertEquals N'Tồn theo vị trí: SUA đúng tồn / đã giữ / khả dụng và thứ tự FEFO (L2 → L3 → L1)',
     N'A-01-01:L1:70/0/70:3,A-01-02:L2:50/20/30:1,A-01-03:L3:20/0/20:2', @v;

SET @v = (SELECT STRING_AGG(CONCAT(Loc, ':', LotNo, ':', ExpiryStatus, ':', FefoRank), ',')
                 WITHIN GROUP (ORDER BY Loc) FROM #St WHERE Sku = 'BANH');
EXEC test.AssertEquals N'Tồn theo vị trí: lô hết hạn không có thứ tự FEFO; phân loại hạn dùng',
     N'A-01-01:B1:Sắp hết hạn:1,A-01-04:B0:Đã hết hạn:', @v;

SET @v = (SELECT STRING_AGG(CONCAT(Sku, '=', OnHand, '/', LocTotal), ',') WITHIN GROUP (ORDER BY Sku)
          FROM #St WHERE Loc = 'A-01-01');
EXEC test.AssertEquals N'Tồn theo vị trí: tổng ở ô A-01-01 = 70 SUA + 30 BANH', N'BANH=30/100,SUA=70/100', @v;

DELETE #St;
INSERT #St EXEC dbo.rpt_StockByLocation @OwnerCode = 'T_RPT', @Sku = 'SUA', @NearExpiryDays = 21;
SET @v = (SELECT STRING_AGG(CONCAT(Wh, ':', LotNo, ':', ExpiryStatus, ':', FefoRank), ',')
                 WITHIN GROUP (ORDER BY Wh, Loc) FROM #St);
EXEC test.AssertEquals N'Tồn theo vị trí: lọc SKU không đổi thứ tự FEFO, mỗi kho đánh số riêng, ngưỡng sắp hết hạn theo tham số',
     N'T_RP1:L1:Còn hạn:3,T_RP1:L2:Sắp hết hạn:1,T_RP1:L3:Còn hạn:2,T_RP2:L1:Còn hạn:1', @v;

SET @err = NULL;
BEGIN TRY EXEC dbo.rpt_StockByLocation @NearExpiryDays = -1; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Tồn theo vị trí: số ngày âm → lỗi', 53003, @err, @msg;

/* =============================================================
   3. Hàng sắp hết hạn
     SUA bán 30 trong 30 ngày → 1/ngày; BANH bán 10 → 0,33/ngày.
     B0: đã hết hạn → hủy cả 8.
     B1: còn 5 ngày, khả dụng 30, bán được ~1,67 → còn 29.
     L2: còn 20 ngày, khả dụng 30 (đã giữ 20), bán được 20 → còn 10.
     L3: còn 25 ngày, lũy kế L2 + L3 = 50, bán được 25 → còn 25, nhưng lô chỉ có 20 → 20.
   ============================================================= */
CREATE TABLE #Ex (Owner VARCHAR(20), Wh VARCHAR(20), Sku VARCHAR(50), Name NVARCHAR(200), LotNo VARCHAR(50),
                  Expiry DATE, DaysLeft INT, Level NVARCHAR(30), OnHand INT, Allocated INT, Available INT,
                  Locations NVARCHAR(4000), AvgDaily DECIMAL(10,2), AtExpiry INT);
INSERT #Ex EXEC dbo.rpt_ExpiringStock @Days = 30, @WarehouseCode = 'T_RP1', @OwnerCode = 'T_RPT';

SET @v = (SELECT STRING_AGG(CONCAT(LotNo, ':', DaysLeft, ':', Level, ':', Available, ':', AtExpiry), ',')
                 WITHIN GROUP (ORDER BY Expiry) FROM #Ex);
EXEC test.AssertEquals N'Sắp hết hạn: chỉ lô hết hạn trong 30 ngày (L1 +40 không có), phân mức, dự kiến tồn khi hết hạn theo FEFO',
     N'B0:-1:Đã hết hạn:8:8,B1:5:≤ 7 ngày:30:29,L2:20:≤ 30 ngày:30:10,L3:25:≤ 30 ngày:20:20', @v;

SET @v = (SELECT STRING_AGG(CONCAT(Sku, '=', AvgDaily), ',') WITHIN GROUP (ORDER BY Sku)
          FROM (SELECT DISTINCT Sku, AvgDaily FROM #Ex) x);
EXEC test.AssertEquals N'Sắp hết hạn: bán bình quân / ngày lấy từ sổ PICK 30 ngày', N'BANH=0.33,SUA=1.00', @v;

SET @v = (SELECT CONCAT(Locations, '|', OnHand, '/', Allocated) FROM #Ex WHERE LotNo = 'L2');
EXEC test.AssertEquals N'Sắp hết hạn: liệt kê vị trí, phần đã giữ không tính vào phải hủy', N'A-01-02 (50)|50/20', @v;

DELETE #Ex;
INSERT #Ex EXEC dbo.rpt_ExpiringStock @Days = 7, @OwnerCode = 'T_RPT';
SET @v = (SELECT STRING_AGG(LotNo, ',') WITHIN GROUP (ORDER BY Expiry) FROM #Ex);
EXEC test.AssertEquals N'Sắp hết hạn: @Days = 7 chỉ còn lô hết hạn trong 7 ngày', N'B0,B1', @v;

SET @err = NULL;
BEGIN TRY EXEC dbo.rpt_ExpiringStock @Days = -1; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Sắp hết hạn: số ngày âm → lỗi', 53003, @err, @msg;
GO
