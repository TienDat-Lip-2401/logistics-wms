/* =============================================================
   Kiểm thử luồng nhập hàng: tạo → duyệt / hủy → nhận hàng → cất lên kệ.
   Chủ hàng T_IN, kho T_IN1 (và T_IN2). Chạy trên database vừa dựng lại.
   ============================================================= */
USE LogisticsWMS;
GO
SET NOCOUNT ON;
EXEC test.SetSuite N'Nhập hàng';

DECLARE @Today DATE = CAST(SYSDATETIME() AS DATE),
        @d1 DATE, @d2 DATE,
        @err INT, @msg NVARCHAR(2048), @v NVARCHAR(4000), @Done BIT,
        @No VARCHAR(30), @No2 VARCHAR(30), @No3 VARCHAR(30), @Rc VARCHAR(30), @Rc2 VARCHAR(30);
DECLARE @L dbo.tvp_OrderLines, @R dbo.tvp_ReceiptLines, @P dbo.tvp_PutAwayLines;

EXEC test.CreateMaster 'T_IN', 'T_IN1';
EXEC test.AddProduct 'T_IN', 'SUA', 120;
EXEC test.AddProduct 'T_IN', 'BANH', 180;
EXEC test.AddProduct 'T_IN', 'AO', NULL;
EXEC test.CreateMaster 'T_INX', 'T_INX1';
EXEC test.AddProduct 'T_INX', 'X1', NULL;

/* ---------- 1. Tạo đơn nhập ---------- */
INSERT @L VALUES (1, 'SUA', 100), (2, 'BANH', 50);
EXEC dbo.sp_CreateInboundOrder @OwnerCode = 'T_IN', @WarehouseCode = 'T_IN1', @Lines = @L, @InboundNo = @No OUTPUT;

SET @v = (SELECT Status FROM dbo.InboundOrder WHERE InboundNo = @No);
EXEC test.AssertEquals N'Tạo đơn: trạng thái Draft', N'Draft', @v;

SET @v = (SELECT COUNT(*) FROM dbo.InboundOrderLine l JOIN dbo.InboundOrder o ON o.InboundOrderId = l.InboundOrderId
          WHERE o.InboundNo = @No);
EXEC test.AssertEquals N'Tạo đơn: đủ 2 dòng', N'2', @v;

SET @v = CASE WHEN @No LIKE 'IB-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]' THEN N'1' ELSE N'0' END;
EXEC test.AssertEquals N'Tạo đơn: số chứng từ dạng IB-yyyyMMdd-nnnnnn', N'1', @v;

DELETE @L; INSERT @L VALUES (1, 'SUA', 1), (2, 'X1', 1);
SET @err = NULL;
BEGIN TRY EXEC dbo.sp_CreateInboundOrder @OwnerCode = 'T_IN', @WarehouseCode = 'T_IN1', @Lines = @L; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Tạo đơn: chặn SKU của chủ hàng khác', 51004, @err, @msg;

/* ---------- 2. Duyệt / hủy ---------- */
EXEC dbo.sp_ConfirmInboundOrder @InboundNo = @No;
SET @v = (SELECT Status FROM dbo.InboundOrder WHERE InboundNo = @No);
EXEC test.AssertEquals N'Duyệt: Draft → Confirmed', N'Confirmed', @v;

SET @err = NULL;
BEGIN TRY EXEC dbo.sp_ConfirmInboundOrder @InboundNo = @No; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Duyệt: không duyệt lại đơn đã duyệt', 51012, @err, @msg;

DELETE @L; INSERT @L VALUES (1, 'SUA', 5);
EXEC dbo.sp_CreateInboundOrder @OwnerCode = 'T_IN', @WarehouseCode = 'T_IN1', @Lines = @L, @InboundNo = @No3 OUTPUT;

SET @err = NULL;
BEGIN TRY EXEC dbo.sp_CancelInboundOrder @InboundNo = @No3, @Reason = N'   '; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Hủy: bắt buộc lý do', 51013, @err, @msg;

EXEC dbo.sp_CancelInboundOrder @InboundNo = @No3, @Reason = N'Chủ hàng hoãn giao';
SET @v = (SELECT CONCAT(Status, '|', CancelReason) FROM dbo.InboundOrder WHERE InboundNo = @No3);
EXEC test.AssertEquals N'Hủy: đơn Cancelled, lưu đúng lý do tiếng Việt', N'Cancelled|Chủ hàng hoãn giao', @v;

/* ---------- 3. Nhận hàng: thiếu, 2 lô, dòng không về ---------- */
SET @d1 = DATEADD(DAY, 40, @Today); SET @d2 = DATEADD(DAY, 90, @Today);
INSERT @R (Sku, LotNo, ExpiryDate, Qty) VALUES ('SUA', 'L1', @d1, 60), ('SUA', 'L2', @d2, 36);
EXEC dbo.sp_ReceiveGoods @InboundNo = @No, @LocationCode = 'RCV-01', @Lines = @R, @ReceiptNo = @Rc OUTPUT;

SET @v = (SELECT Status FROM dbo.InboundOrder WHERE InboundNo = @No);
EXEC test.AssertEquals N'Nhận hàng: Confirmed → Received', N'Received', @v;

SET @v = (SELECT STRING_AGG(CONCAT(p.Sku, '=', l.VarianceQty), ',') WITHIN GROUP (ORDER BY l.LineNumber)
          FROM dbo.InboundOrderLine l
          JOIN dbo.InboundOrder o ON o.InboundOrderId = l.InboundOrderId
          JOIN dbo.Product p ON p.ProductId = l.ProductId
          WHERE o.InboundNo = @No);
EXEC test.AssertEquals N'Nhận hàng: chênh lệch nhận thiếu (−4) và dòng không về (−50)', N'SUA=-4,BANH=-50', @v;

SET @v = (SELECT CONCAT(COUNT(*), '/', SUM(QtyChange)) FROM dbo.InventoryLedger WHERE TxnType = 'RECEIVE' AND RefNo = @Rc);
EXEC test.AssertEquals N'Nhận hàng: 2 dòng sổ kho RECEIVE, tổng +96', N'2/96', @v;

SET @err = NULL;
BEGIN TRY EXEC dbo.sp_ReceiveGoods @InboundNo = @No, @LocationCode = 'RCV-01', @Lines = @R; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Nhận hàng: không nhận hai lần một đơn', 51022, @err, @msg;

/* ---------- 4. Nhận hàng: lô cũ, tự tính hạn, nhận thừa, các lỗi ---------- */
DELETE @L; INSERT @L VALUES (1, 'SUA', 30), (2, 'AO', 10), (3, 'BANH', 20);
EXEC dbo.sp_CreateInboundOrder @OwnerCode = 'T_IN', @WarehouseCode = 'T_IN1', @Lines = @L, @InboundNo = @No2 OUTPUT;
EXEC dbo.sp_ConfirmInboundOrder @InboundNo = @No2;

DELETE @R; INSERT @R (Sku, LotNo, ExpiryDate, Qty) VALUES ('SUA', 'L9', @d1, 30);
SET @err = NULL;
BEGIN TRY EXEC dbo.sp_ReceiveGoods @InboundNo = @No2, @LocationCode = 'A-01-01', @Lines = @R; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Nhận hàng: chặn nhận vào ô kệ STORAGE', 51023, @err, @msg;

SET @d2 = DATEADD(DAY, -1, @Today);
DELETE @R; INSERT @R (Sku, LotNo, ExpiryDate, Qty) VALUES ('SUA', 'LX', @d2, 30);
SET @err = NULL;
BEGIN TRY EXEC dbo.sp_ReceiveGoods @InboundNo = @No2, @LocationCode = 'RCV-01', @Lines = @R; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Nhận hàng: từ chối lô đã hết hạn', 51028, @err, @msg;

DELETE @R; INSERT @R (Sku, LotNo, Qty) VALUES ('SUA', 'L-NOEXP', 30);
SET @err = NULL;
BEGIN TRY EXEC dbo.sp_ReceiveGoods @InboundNo = @No2, @LocationCode = 'RCV-01', @Lines = @R; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Nhận hàng: hàng có hạn dùng mà thiếu hạn', 51027, @err, @msg;

DELETE @R;
INSERT @R (Sku, LotNo, ManufactureDate, ExpiryDate, Qty) VALUES
    ('SUA',  'L1', NULL,   NULL, 30),     -- lô đã có: dùng lại, lấy hạn đã lưu
    ('BANH', 'B1', @Today, NULL, 20),     -- lô mới chỉ có ngày SX: tự tính hạn = SX + 180
    ('AO',   'A1', NULL,   NULL, 12);     -- hàng không hạn dùng, nhận thừa 2
EXEC dbo.sp_ReceiveGoods @InboundNo = @No2, @LocationCode = 'RCV-01', @Lines = @R, @ReceiptNo = @Rc2 OUTPUT;

SET @v = (SELECT COUNT(*) FROM dbo.Lot lot JOIN dbo.Product p ON p.ProductId = lot.ProductId
          JOIN dbo.Owner o ON o.OwnerId = p.OwnerId WHERE o.OwnerCode = 'T_IN' AND p.Sku = 'SUA' AND lot.LotNo = 'L1');
EXEC test.AssertEquals N'Nhận hàng: dùng lại lô đã có, không tạo lô trùng', N'1', @v;

SET @v = (SELECT SUM(b.OnHandQty) FROM dbo.InventoryBalance b JOIN dbo.Lot lot ON lot.LotId = b.LotId
          JOIN dbo.Location loc ON loc.LocationId = b.LocationId JOIN dbo.Owner o ON o.OwnerId = b.OwnerId
          WHERE o.OwnerCode = 'T_IN' AND lot.LotNo = 'L1' AND loc.LocationCode = 'RCV-01');
EXEC test.AssertEquals N'Nhận hàng: tồn lô L1 ở khu nhận hàng cộng dồn 60 + 30', N'90', @v;

SET @v = (SELECT CONVERT(CHAR(10), lot.ExpiryDate, 120) FROM dbo.Lot lot JOIN dbo.Product p ON p.ProductId = lot.ProductId
          JOIN dbo.Owner o ON o.OwnerId = p.OwnerId WHERE o.OwnerCode = 'T_IN' AND p.Sku = 'BANH' AND lot.LotNo = 'B1');
SET @msg = CONVERT(CHAR(10), DATEADD(DAY, 180, @Today), 120);
EXEC test.AssertEquals N'Nhận hàng: tự tính hạn dùng = ngày SX + 180 ngày', @msg, @v;

SET @v = (SELECT l.VarianceQty FROM dbo.InboundOrderLine l JOIN dbo.InboundOrder o ON o.InboundOrderId = l.InboundOrderId
          JOIN dbo.Product p ON p.ProductId = l.ProductId WHERE o.InboundNo = @No2 AND p.Sku = 'AO');
EXEC test.AssertEquals N'Nhận hàng: nhận thừa ghi chênh lệch dương (+2)', N'2', @v;

/* ---------- 5. Cất lên kệ: nhiều đợt, cùng ô, chặn cất vượt ---------- */
INSERT @P VALUES ('SUA', 'L2', 'RCV-01', 1);
SET @err = NULL;
BEGIN TRY EXEC dbo.sp_PutAway @InboundNo = @No, @Lines = @P; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Cất hàng: chặn cất vào khu nhận hàng', 51034, @err, @msg;

DELETE @P; INSERT @P VALUES ('SUA', 'L1', 'A-01-01', 40), ('SUA', 'L1', 'A-01-02', 20), ('SUA', 'L2', 'A-02-03', 16);
EXEC dbo.sp_PutAway @InboundNo = @No, @Lines = @P, @IsCompleted = @Done OUTPUT;
SET @v = CONCAT(@Done, '|', (SELECT Status FROM dbo.InboundOrder WHERE InboundNo = @No));
EXEC test.AssertEquals N'Cất hàng đợt 1: chưa cất hết, đơn vẫn Received', N'0|Received', @v;

DELETE @P; INSERT @P VALUES ('SUA', 'L2', 'A-02-03', 21);
SET @err = NULL;
BEGIN TRY EXEC dbo.sp_PutAway @InboundNo = @No, @Lines = @P; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Cất hàng: chặn cất vượt số còn lại (còn 20, cất 21)', 51036, @err, @msg;

DELETE @P; INSERT @P VALUES ('SUA', 'L2', 'A-02-03', 20);
EXEC dbo.sp_PutAway @InboundNo = @No, @Lines = @P, @IsCompleted = @Done OUTPUT;
SET @v = CONCAT(@Done, '|', (SELECT Status FROM dbo.InboundOrder WHERE InboundNo = @No));
EXEC test.AssertEquals N'Cất hàng đợt 2: cất hết, đơn → PutAway', N'1|PutAway', @v;

SET @v = test.fn_Stock('T_IN', 'T_IN1', 'SUA');
EXEC test.AssertEquals N'Cất hàng: tồn trên kệ đúng (cùng ô A-02-03 qua 2 đợt = 36)',
     N'A-01-01:40/0,A-01-02:20/0,A-02-03:36/0', @v;

SET @v = (SELECT CONCAT(COUNT(*), '/', SUM(QtyChange)) FROM dbo.InventoryLedger WHERE TxnType = 'PUTAWAY' AND RefNo = @Rc);
EXEC test.AssertEquals N'Cất hàng: 8 dòng sổ PUTAWAY, tổng bằng 0 (chỉ đổi chỗ)', N'8/0', @v;
GO
