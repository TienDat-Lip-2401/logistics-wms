/* =============================================================
   Kiểm thử phân bổ FEFO (sp_AllocateStock).
   Chủ hàng T_FEFO, kho T_FE1 (và T_FE2 để kiểm tra "đúng kho").

   Tồn SUA tại T_FE1 (hạn tính từ hôm nay):
     L0  đã hết hạn   30  A-01-05   ← phải bỏ qua
     L1  +40 ngày     40  A-01-01
     L1  +40 ngày     20  A-01-02
     L3  +60 ngày     50  RCV-01    ← chưa cất lên kệ, phải bỏ qua
     L2  +90 ngày     80  A-02-03
   Tồn SUA tại T_FE2: L1 100 A-01-01  ← khác kho, phải bỏ qua
   NUOC (không bắt buộc hạn dùng): N-NODATE (không hạn) 5 A-01-03, N-DATED (+200 ngày) 5 A-01-04
   ============================================================= */
USE LogisticsWMS;
GO
SET NOCOUNT ON;
EXEC test.SetSuite N'Phân bổ FEFO';

DECLARE @Today DATE = CAST(SYSDATETIME() AS DATE),
        @d0 DATE, @d1 DATE, @d2 DATE, @d3 DATE, @dn DATE,
        @err INT, @msg NVARCHAR(2048), @v NVARCHAR(4000),
        @OB1 VARCHAR(30), @OB2 VARCHAR(30), @OB3 VARCHAR(30), @OB4 VARCHAR(30);

SELECT @d0 = DATEADD(DAY, 10, @Today), @d1 = DATEADD(DAY, 40, @Today),
       @d2 = DATEADD(DAY, 90, @Today), @d3 = DATEADD(DAY, 60, @Today),
       @dn = DATEADD(DAY, 200, @Today);

EXEC test.CreateMaster 'T_FEFO', 'T_FE1';
EXEC test.CreateMaster 'T_FEFO', 'T_FE2';
EXEC test.AddProduct 'T_FEFO', 'SUA', 120;
EXEC test.AddProduct 'T_FEFO', 'NUOC', NULL;

EXEC test.StockIn 'T_FEFO', 'T_FE1', 'SUA', 'L0', @d0, 30, 'A-01-05';
EXEC test.StockIn 'T_FEFO', 'T_FE1', 'SUA', 'L1', @d1, 40, 'A-01-01';
EXEC test.StockIn 'T_FEFO', 'T_FE1', 'SUA', 'L1', @d1, 20, 'A-01-02';
EXEC test.StockIn 'T_FEFO', 'T_FE1', 'SUA', 'L2', @d2, 80, 'A-02-03';
EXEC test.StockIn 'T_FEFO', 'T_FE1', 'SUA', 'L3', @d3, 50, NULL;
EXEC test.StockIn 'T_FEFO', 'T_FE2', 'SUA', 'L1', @d1, 100, 'A-01-01';
EXEC test.StockIn 'T_FEFO', 'T_FE1', 'NUOC', 'N-NODATE', NULL, 5, 'A-01-03';
EXEC test.StockIn 'T_FEFO', 'T_FE1', 'NUOC', 'N-DATED', @dn, 5, 'A-01-04';

-- Lô L0 nhận khi còn hạn, nay đã hết hạn (giả lập thời gian trôi qua)
UPDATE lot SET ExpiryDate = DATEADD(DAY, -1, @Today)
FROM dbo.Lot lot JOIN dbo.Product p ON p.ProductId = lot.ProductId JOIN dbo.Owner o ON o.OwnerId = p.OwnerId
WHERE o.OwnerCode = 'T_FEFO' AND p.Sku = 'SUA' AND lot.LotNo = 'L0';

/* ---------- 1. Lấy nhiều lô, nhiều vị trí theo hạn dùng ---------- */
EXEC test.CreateOutbound 'T_FEFO', 'T_FE1', 'SUA', 100, @OutboundNo = @OB1 OUTPUT;
EXEC dbo.sp_AllocateStock @OutboundNo = @OB1;

SET @v = (SELECT Status FROM dbo.OutboundOrder WHERE OutboundNo = @OB1);
EXEC test.AssertEquals N'Phân bổ: Draft → Allocated', N'Allocated', @v;

SET @v = test.fn_Allocations(@OB1, 'Active');
EXEC test.AssertEquals N'FEFO: lô hết hạn sớm lấy trước, tách nhiều vị trí, lấy vừa đủ 100',
     N'L1@A-01-01=40,L1@A-01-02=20,L2@A-02-03=40', @v;

SET @v = test.fn_Stock('T_FEFO', 'T_FE1', 'SUA');
EXEC test.AssertEquals N'FEFO: bỏ qua lô hết hạn L0 (A-01-05 không bị giữ)',
     N'A-01-01:40/40,A-01-02:20/20,A-01-05:30/0,A-02-03:80/40', @v;

SET @v = (SELECT SUM(b.AllocatedQty) FROM dbo.InventoryBalance b
          JOIN dbo.Location loc ON loc.LocationId = b.LocationId JOIN dbo.Owner o ON o.OwnerId = b.OwnerId
          WHERE o.OwnerCode = 'T_FEFO' AND loc.LocationType = 'RECEIVING');
EXEC test.AssertEquals N'FEFO: bỏ qua hàng chưa cất lên kệ (lô L3 ở RCV-01 không bị giữ)', N'0', @v;

SET @v = test.fn_Stock('T_FEFO', 'T_FE2', 'SUA');
EXEC test.AssertEquals N'FEFO: chỉ lấy hàng đúng kho của đơn (kho T_FE2 không bị giữ)', N'A-01-01:100/0', @v;

SET @v = (SELECT COUNT(*) FROM dbo.InventoryLedger l JOIN dbo.Owner o ON o.OwnerId = l.OwnerId
          WHERE o.OwnerCode = 'T_FEFO' AND l.TxnType = 'PICK');
EXEC test.AssertEquals N'Phân bổ: chỉ giữ hàng, chưa ghi sổ kho', N'0', @v;

/* ---------- 2. Đơn sau chỉ thấy phần còn khả dụng ---------- */
EXEC test.CreateOutbound 'T_FEFO', 'T_FE1', 'SUA', 40, @OutboundNo = @OB2 OUTPUT;
EXEC dbo.sp_AllocateStock @OutboundNo = @OB2;
SET @v = test.fn_Allocations(@OB2, 'Active');
EXEC test.AssertEquals N'FEFO: đơn sau lấy phần khả dụng còn lại của L2', N'L2@A-02-03=40', @v;

/* ---------- 3. Hàng không hạn dùng xếp cuối ---------- */
EXEC test.CreateOutbound 'T_FEFO', 'T_FE1', 'NUOC', 7, @OutboundNo = @OB3 OUTPUT;
EXEC dbo.sp_AllocateStock @OutboundNo = @OB3;
SET @v = test.fn_Allocations(@OB3, 'Active');
EXEC test.AssertEquals N'FEFO: lô có hạn lấy trước, lô không hạn lấy sau',
     N'N-DATED@A-01-04=5,N-NODATE@A-01-03=2', @v;

/* ---------- 4. Thiếu hàng: từ chối cả đơn ---------- */
-- SUA còn khả dụng 0 (L0 hết hạn, L3 chưa cất), NUOC còn 3
EXEC test.CreateOutbound 'T_FEFO', 'T_FE1', 'SUA', 1, 'NUOC', 10, @OutboundNo = @OB4 OUTPUT;
SET @err = NULL;
BEGIN TRY EXEC dbo.sp_AllocateStock @OutboundNo = @OB4; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Thiếu hàng: báo lỗi 52013', 52013, @err, @msg;

SET @v = CASE WHEN @msg LIKE N'%SUA cần 1, khả dụng 0%' AND @msg LIKE N'%NUOC cần 10, khả dụng 3%' THEN N'1' ELSE N'0' END;
EXEC test.AssertEquals N'Thiếu hàng: thông báo liệt kê đủ các SKU thiếu', N'1', @v;

SET @v = CONCAT((SELECT Status FROM dbo.OutboundOrder WHERE OutboundNo = @OB4), '|',
                ISNULL(test.fn_Allocations(@OB4, 'Active'), N'(không)'));
EXEC test.AssertEquals N'Thiếu hàng: không giữ dòng nào, đơn vẫn Draft', N'Draft|(không)', @v;

SET @v = test.fn_Stock('T_FEFO', 'T_FE1', 'NUOC');
EXEC test.AssertEquals N'Thiếu hàng: dòng NUOC đủ một phần cũng không bị giữ thêm', N'A-01-03:5/2,A-01-04:5/5', @v;

/* ---------- 5. Không phân bổ lại ---------- */
SET @err = NULL;
BEGIN TRY EXEC dbo.sp_AllocateStock @OutboundNo = @OB1; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Phân bổ: không phân bổ lại đơn đã Allocated', 52012, @err, @msg;
GO
