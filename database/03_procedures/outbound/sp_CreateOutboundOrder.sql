/* =============================================================
   Tạo đơn xuất (trạng thái Draft): chủ hàng yêu cầu giao hàng cho người nhận.
   Chưa kiểm tra tồn kho — giữ hàng là việc của sp_AllocateStock.

   Ví dụ:
     DECLARE @L dbo.tvp_OrderLines, @No VARCHAR(30);
     INSERT @L VALUES (1, 'SUA-180ML', 100), (2, 'BANH-QUY', 10);
     EXEC dbo.sp_CreateOutboundOrder
          @OwnerCode = 'VNM', @WarehouseCode = 'HN01',
          @ReceiverName = N'Nguyễn Văn A', @ReceiverPhone = '0912345678',
          @DeliveryAddress = N'12 Cầu Giấy, Hà Nội', @RequiredDate = '2026-12-10',
          @CodAmount = 350000, @Lines = @L, @OutboundNo = @No OUTPUT;

   Mã lỗi:
     52001  Chủ hàng không tồn tại hoặc ngừng hoạt động
     52002  Kho không tồn tại hoặc ngừng hoạt động
     52003  Đơn không có dòng nào
     52004  Có SKU không thuộc chủ hàng hoặc ngừng hoạt động (liệt kê)
     52005  Ngày cần giao nằm trong quá khứ
     52006  Tiền COD âm
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.sp_CreateOutboundOrder
    @OwnerCode        VARCHAR(20),
    @WarehouseCode    VARCHAR(20),
    @ReceiverName     NVARCHAR(200),
    @ReceiverPhone    VARCHAR(20),
    @DeliveryAddress  NVARCHAR(500),
    @RequiredDate     DATE           = NULL,
    @CodAmount        DECIMAL(18,2)  = 0,
    @Note             NVARCHAR(500)  = NULL,
    @Lines            dbo.tvp_OrderLines READONLY,
    @OutboundOrderId  INT            = NULL OUTPUT,
    @OutboundNo       VARCHAR(30)    = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @OwnerId INT, @WarehouseId INT, @Msg NVARCHAR(2048);

    BEGIN TRY
        /* ---------- 1. Kiểm tra dữ liệu (chưa mở transaction) ---------- */
        SELECT @OwnerId = OwnerId
        FROM dbo.Owner
        WHERE OwnerCode = @OwnerCode AND IsActive = 1;

        IF @OwnerId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Chủ hàng ', @OwnerCode, N' không tồn tại hoặc ngừng hoạt động.');
            THROW 52001, @Msg, 1;
        END

        SELECT @WarehouseId = WarehouseId
        FROM dbo.Warehouse
        WHERE WarehouseCode = @WarehouseCode AND IsActive = 1;

        IF @WarehouseId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Kho ', @WarehouseCode, N' không tồn tại hoặc ngừng hoạt động.');
            THROW 52002, @Msg, 1;
        END

        IF NOT EXISTS (SELECT 1 FROM @Lines)
            THROW 52003, N'Đơn xuất phải có ít nhất một dòng.', 1;

        SELECT @Msg = STRING_AGG(l.Sku, ', ') WITHIN GROUP (ORDER BY l.LineNumber)
        FROM @Lines l
        LEFT JOIN dbo.Product p
               ON p.OwnerId = @OwnerId AND p.Sku = l.Sku AND p.IsActive = 1
        WHERE p.ProductId IS NULL;

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'SKU không thuộc chủ hàng ', @OwnerCode, N' hoặc ngừng hoạt động: ', @Msg);
            THROW 52004, @Msg, 1;
        END

        IF @RequiredDate < CAST(SYSDATETIME() AS DATE)
        BEGIN
            SET @Msg = CONCAT(N'Ngày cần giao ', CONVERT(CHAR(10), @RequiredDate, 103), N' đã qua.');
            THROW 52005, @Msg, 1;
        END

        IF ISNULL(@CodAmount, 0) < 0
            THROW 52006, N'Tiền thu hộ (COD) không được âm.', 1;

        /* ---------- 2. Sinh số chứng từ: OB-yyyyMMdd-nnnnnn ---------- */
        DECLARE @Seq INT = NEXT VALUE FOR dbo.seq_OutboundNo;
        SET @OutboundNo = CONCAT('OB-', CONVERT(CHAR(8), SYSDATETIME(), 112), '-', FORMAT(@Seq, '000000'));

        /* ---------- 3. Ghi đầu phiếu + toàn bộ dòng trong một transaction ---------- */
        BEGIN TRAN;

        INSERT dbo.OutboundOrder (OutboundNo, OwnerId, WarehouseId, ReceiverName, ReceiverPhone,
                                  DeliveryAddress, RequiredDate, CodAmount, Note)
        VALUES (@OutboundNo, @OwnerId, @WarehouseId, @ReceiverName, @ReceiverPhone,
                @DeliveryAddress, @RequiredDate, ISNULL(@CodAmount, 0), @Note);

        SET @OutboundOrderId = SCOPE_IDENTITY();

        INSERT dbo.OutboundOrderLine (OutboundOrderId, LineNumber, OwnerId, ProductId, OrderedQty)
        SELECT @OutboundOrderId, l.LineNumber, @OwnerId, p.ProductId, l.Qty
        FROM @Lines l
        JOIN dbo.Product p ON p.OwnerId = @OwnerId AND p.Sku = l.Sku;

        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END
GO
