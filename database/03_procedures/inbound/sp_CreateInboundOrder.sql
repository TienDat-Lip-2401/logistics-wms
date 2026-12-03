/* =============================================================
   Tạo đơn nhập (trạng thái Draft) từ thông báo gửi hàng của chủ hàng.

   Ví dụ:
     DECLARE @Lines dbo.tvp_OrderLines;
     INSERT @Lines VALUES (1, 'SUA-180ML', 100), (2, 'BANH-QUY', 50);
     DECLARE @Id INT, @No VARCHAR(30);
     EXEC dbo.sp_CreateInboundOrder
          @OwnerCode = 'VNM', @WarehouseCode = 'HN01', @ExpectedDate = '2026-12-10',
          @Lines = @Lines, @InboundOrderId = @Id OUTPUT, @InboundNo = @No OUTPUT;

   Mã lỗi:
     51001  Chủ hàng không tồn tại hoặc ngừng hoạt động
     51002  Kho không tồn tại hoặc ngừng hoạt động
     51003  Đơn không có dòng nào
     51004  Có SKU không thuộc chủ hàng hoặc ngừng hoạt động (liệt kê các SKU sai)
     51005  Ngày dự kiến nằm trong quá khứ
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.sp_CreateInboundOrder
    @OwnerCode       VARCHAR(20),
    @WarehouseCode   VARCHAR(20),
    @ExpectedDate    DATE           = NULL,
    @Note            NVARCHAR(500)  = NULL,
    @Lines           dbo.tvp_OrderLines READONLY,
    @InboundOrderId  INT            = NULL OUTPUT,
    @InboundNo       VARCHAR(30)    = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- có lỗi là hủy toàn bộ transaction

    DECLARE @OwnerId INT, @WarehouseId INT, @Msg NVARCHAR(2048);

    BEGIN TRY
        /* ---------- 1. Kiểm tra dữ liệu (chưa mở transaction) ---------- */
        SELECT @OwnerId = OwnerId
        FROM dbo.Owner
        WHERE OwnerCode = @OwnerCode AND IsActive = 1;

        IF @OwnerId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Chủ hàng ', @OwnerCode, N' không tồn tại hoặc ngừng hoạt động.');
            THROW 51001, @Msg, 1;
        END

        SELECT @WarehouseId = WarehouseId
        FROM dbo.Warehouse
        WHERE WarehouseCode = @WarehouseCode AND IsActive = 1;

        IF @WarehouseId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Kho ', @WarehouseCode, N' không tồn tại hoặc ngừng hoạt động.');
            THROW 51002, @Msg, 1;
        END

        IF NOT EXISTS (SELECT 1 FROM @Lines)
            THROW 51003, N'Đơn nhập phải có ít nhất một dòng.', 1;

        -- Liệt kê một lần tất cả SKU sai, để người nhập sửa một lượt
        SELECT @Msg = STRING_AGG(l.Sku, ', ') WITHIN GROUP (ORDER BY l.LineNumber)
        FROM @Lines l
        LEFT JOIN dbo.Product p
               ON p.OwnerId = @OwnerId AND p.Sku = l.Sku AND p.IsActive = 1
        WHERE p.ProductId IS NULL;

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'SKU không thuộc chủ hàng ', @OwnerCode, N' hoặc ngừng hoạt động: ', @Msg);
            THROW 51004, @Msg, 1;
        END

        IF @ExpectedDate < CAST(SYSDATETIME() AS DATE)
        BEGIN
            SET @Msg = CONCAT(N'Ngày dự kiến ', CONVERT(CHAR(10), @ExpectedDate, 103), N' đã qua.');
            THROW 51005, @Msg, 1;
        END

        /* ---------- 2. Sinh số chứng từ: IB-yyyyMMdd-nnnnnn ---------- */
        DECLARE @Seq INT = NEXT VALUE FOR dbo.seq_InboundNo;
        SET @InboundNo = CONCAT('IB-', CONVERT(CHAR(8), SYSDATETIME(), 112), '-', FORMAT(@Seq, '000000'));

        /* ---------- 3. Ghi đầu phiếu + toàn bộ dòng trong một transaction ---------- */
        BEGIN TRAN;

        INSERT dbo.InboundOrder (InboundNo, OwnerId, WarehouseId, ExpectedDate, Note)
        VALUES (@InboundNo, @OwnerId, @WarehouseId, @ExpectedDate, @Note);

        SET @InboundOrderId = SCOPE_IDENTITY();

        INSERT dbo.InboundOrderLine (InboundOrderId, LineNumber, OwnerId, ProductId, ExpectedQty)
        SELECT @InboundOrderId, l.LineNumber, @OwnerId, p.ProductId, l.Qty
        FROM @Lines l
        JOIN dbo.Product p ON p.OwnerId = @OwnerId AND p.Sku = l.Sku;

        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;   -- trả nguyên lỗi về cho người gọi
    END CATCH
END
GO
