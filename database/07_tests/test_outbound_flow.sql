/* =============================================================
   Kiểm thử luồng xuất hàng: tạo đơn → phân bổ → lấy hàng / hủy đơn.
   Chủ hàng T_OUT, kho T_OUT1.
   Tồn: SUA L1 40 A-01-01, L1 20 A-01-02, L2 80 A-02-03; BANH B1 10 A-01-03.
   ============================================================= */
USE LogisticsWMS;
GO
SET NOCOUNT ON;
EXEC test.SetSuite N'Xuất hàng';

DECLARE @Today DATE = CAST(SYSDATETIME() AS DATE),
        @d1 DATE, @d2 DATE, @db DATE,
        @err INT, @msg NVARCHAR(2048), @v NVARCHAR(4000), @n INT,
        @OB0 VARCHAR(30), @OB1 VARCHAR(30), @OB2 VARCHAR(30), @OB3 VARCHAR(30),
        @OB4 VARCHAR(30), @OB5 VARCHAR(30);
DECLARE @L dbo.tvp_OrderLines;

SELECT @d1 = DATEADD(DAY, 40, @Today), @d2 = DATEADD(DAY, 90, @Today), @db = DATEADD(DAY, 30, @Today);

EXEC test.CreateMaster 'T_OUT', 'T_OUT1';
EXEC test.AddProduct 'T_OUT', 'SUA', 120;
EXEC test.AddProduct 'T_OUT', 'BANH', 180;
EXEC test.StockIn 'T_OUT', 'T_OUT1', 'SUA', 'L1', @d1, 40, 'A-01-01';
EXEC test.StockIn 'T_OUT', 'T_OUT1', 'SUA', 'L1', @d1, 20, 'A-01-02';
EXEC test.StockIn 'T_OUT', 'T_OUT1', 'SUA', 'L2', @d2, 80, 'A-02-03';
EXEC test.StockIn 'T_OUT', 'T_OUT1', 'BANH', 'B1', @db, 10, 'A-01-03';

/* ---------- 1. Tạo đơn xuất ---------- */
INSERT @L VALUES (1, 'SUA', 5);
EXEC dbo.sp_CreateOutboundOrder @OwnerCode = 'T_OUT', @WarehouseCode = 'T_OUT1',
     @ReceiverName = N'Nguyễn Văn A', @ReceiverPhone = '0912345678',
     @DeliveryAddress = N'12 Trần Duy Hưng, Hà Nội', @CodAmount = 350000,
     @Lines = @L, @OutboundNo = @OB0 OUTPUT;

SET @v = (SELECT CONCAT(Status, '|', CodAmount, '|', ReceiverName) FROM dbo.OutboundOrder WHERE OutboundNo = @OB0);
EXEC test.AssertEquals N'Tạo đơn: Draft, lưu tiền thu hộ và người nhận', N'Draft|350000.00|Nguyễn Văn A', @v;

SET @err = NULL;
BEGIN TRY
    EXEC dbo.sp_CreateOutboundOrder @OwnerCode = 'T_OUT', @WarehouseCode = 'T_OUT1',
         @ReceiverName = N'Nguyễn Văn A', @ReceiverPhone = '0912345678',
         @DeliveryAddress = N'Hà Nội', @CodAmount = -1, @Lines = @L;
END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Tạo đơn: chặn tiền thu hộ âm', 52006, @err, @msg;

/* ---------- 2. Lấy hàng ---------- */
EXEC test.CreateOutbound 'T_OUT', 'T_OUT1', 'SUA', 100, @OutboundNo = @OB1 OUTPUT;
EXEC test.CreateOutbound 'T_OUT', 'T_OUT1', 'SUA', 40, @OutboundNo = @OB2 OUTPUT;
EXEC dbo.sp_AllocateStock @OutboundNo = @OB1;
EXEC dbo.sp_AllocateStock @OutboundNo = @OB2;

EXEC dbo.sp_ConfirmPick @OutboundNo = @OB1, @PickedBy = N'Thủ kho Lan';

SET @v = (SELECT Status FROM dbo.OutboundOrder WHERE OutboundNo = @OB1);
EXEC test.AssertEquals N'Lấy hàng: Allocated → Picked', N'Picked', @v;

SET @v = CONCAT(ISNULL(test.fn_Allocations(@OB1, 'Active'), N'(không)'), '|', test.fn_Allocations(@OB1, 'Picked'));
EXEC test.AssertEquals N'Lấy hàng: mọi dòng phân bổ Active → Picked',
     N'(không)|L1@A-01-01=40,L1@A-01-02=20,L2@A-02-03=40', @v;

SET @v = test.fn_Stock('T_OUT', 'T_OUT1', 'SUA');
EXEC test.AssertEquals N'Lấy hàng: trừ tồn và "đã giữ"; phần giữ của đơn khác còn nguyên',
     N'A-01-01:0/0,A-01-02:0/0,A-02-03:40/40', @v;

SET @v = (SELECT CONCAT(COUNT(*), '/', SUM(QtyChange), '/', MIN(CreatedBy)) FROM dbo.InventoryLedger
          WHERE TxnType = 'PICK' AND RefNo = @OB1);
EXEC test.AssertEquals N'Lấy hàng: 3 dòng sổ kho PICK, tổng −100, ghi người lấy', N'3/-100/Thủ kho Lan', @v;

SET @err = NULL;
BEGIN TRY EXEC dbo.sp_ConfirmPick @OutboundNo = @OB1; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Lấy hàng: không lấy hai lần một đơn', 52032, @err, @msg;

SET @err = NULL;
BEGIN TRY EXEC dbo.sp_CancelOutboundOrder @OutboundNo = @OB1, @Reason = N'Thử hủy'; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Hủy: không hủy đơn đã lấy hàng', 52022, @err, @msg;

/* ---------- 3. Đơn Draft: không lấy hàng được, hủy cần lý do ---------- */
EXEC test.CreateOutbound 'T_OUT', 'T_OUT1', 'SUA', 1, @OutboundNo = @OB3 OUTPUT;

SET @err = NULL;
BEGIN TRY EXEC dbo.sp_ConfirmPick @OutboundNo = @OB3; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Lấy hàng: chặn đơn chưa phân bổ', 52032, @err, @msg;

SET @err = NULL;
BEGIN TRY EXEC dbo.sp_CancelOutboundOrder @OutboundNo = @OB3, @Reason = N''; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Hủy: bắt buộc lý do', 52023, @err, @msg;

EXEC dbo.sp_CancelOutboundOrder @OutboundNo = @OB3, @Reason = N'Khách đổi ý';
SET @v = (SELECT CONCAT(Status, '|', CancelReason) FROM dbo.OutboundOrder WHERE OutboundNo = @OB3);
EXEC test.AssertEquals N'Hủy: đơn Draft → Cancelled, lưu lý do', N'Cancelled|Khách đổi ý', @v;

/* ---------- 4. Hủy đơn đã phân bổ: nhả hàng, không ghi sổ ---------- */
EXEC test.CreateOutbound 'T_OUT', 'T_OUT1', 'BANH', 10, @OutboundNo = @OB4 OUTPUT;
EXEC dbo.sp_AllocateStock @OutboundNo = @OB4;
SET @n = (SELECT COUNT(*) FROM dbo.InventoryLedger);

EXEC dbo.sp_CancelOutboundOrder @OutboundNo = @OB4, @Reason = N'Người mua hủy đơn';

SET @v = CONCAT((SELECT Status FROM dbo.OutboundOrder WHERE OutboundNo = @OB4), '|',
                test.fn_Allocations(@OB4, 'Released'));
EXEC test.AssertEquals N'Hủy đơn đã phân bổ: Cancelled, dòng phân bổ → Released', N'Cancelled|B1@A-01-03=10', @v;

SET @v = (SELECT CONCAT(b.OnHandQty, '/', b.AllocatedQty, '/', b.AvailableQty)
          FROM dbo.InventoryBalance b JOIN dbo.Location loc ON loc.LocationId = b.LocationId
          JOIN dbo.Warehouse w ON w.WarehouseId = loc.WarehouseId JOIN dbo.Lot lot ON lot.LotId = b.LotId
          WHERE w.WarehouseCode = 'T_OUT1' AND loc.LocationCode = 'A-01-03' AND lot.LotNo = 'B1');
EXEC test.AssertEquals N'Hủy đơn đã phân bổ: khả dụng trở lại 10 (tồn/giữ/khả dụng)', N'10/0/10', @v;

SET @v = CONCAT((SELECT COUNT(*) FROM dbo.InventoryLedger) - @n, '');
EXEC test.AssertEquals N'Hủy đơn đã phân bổ: không ghi sổ kho (hàng chưa rời kệ)', N'0', @v;

/* ---------- 5. Lô hết hạn sau khi phân bổ: chặn lấy hàng ---------- */
EXEC test.CreateOutbound 'T_OUT', 'T_OUT1', 'BANH', 4, @OutboundNo = @OB5 OUTPUT;
EXEC dbo.sp_AllocateStock @OutboundNo = @OB5;

UPDATE lot SET ExpiryDate = DATEADD(DAY, -1, @Today)
FROM dbo.Lot lot JOIN dbo.Product p ON p.ProductId = lot.ProductId JOIN dbo.Owner o ON o.OwnerId = p.OwnerId
WHERE o.OwnerCode = 'T_OUT' AND p.Sku = 'BANH' AND lot.LotNo = 'B1';

SET @n = (SELECT COUNT(*) FROM dbo.InventoryLedger);
SET @err = NULL;
BEGIN TRY EXEC dbo.sp_ConfirmPick @OutboundNo = @OB5; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Lấy hàng: chặn lô đã hết hạn kể từ lúc phân bổ', 52033, @err, @msg;

SET @v = CONCAT((SELECT Status FROM dbo.OutboundOrder WHERE OutboundNo = @OB5), '|',
                test.fn_Allocations(@OB5, 'Active'), '|', (SELECT COUNT(*) FROM dbo.InventoryLedger) - @n);
EXEC test.AssertEquals N'Lấy hàng bị chặn: không thay đổi gì (đơn, phân bổ, sổ kho)', N'Allocated|B1@A-01-03=4|0', @v;

-- Trả lại hạn dùng, hủy đơn để dữ liệu thử gọn gàng
UPDATE lot SET ExpiryDate = @db
FROM dbo.Lot lot JOIN dbo.Product p ON p.ProductId = lot.ProductId JOIN dbo.Owner o ON o.OwnerId = p.OwnerId
WHERE o.OwnerCode = 'T_OUT' AND p.Sku = 'BANH' AND lot.LotNo = 'B1';
EXEC dbo.sp_CancelOutboundOrder @OutboundNo = @OB5, @Reason = N'Lô hết hạn';
GO
