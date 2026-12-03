/* =============================================================
   Bộ kiểm thử: schema test, các thủ tục kiểm tra (assert) và tạo dữ liệu thử.
   Chỉ được tạo khi chạy kiểm thử (scripts/run-tests.sh), không nằm trong run_all.sql.

   Nguyên tắc:
     - Mỗi lần chạy kiểm thử dựng lại database sạch: procedure tự COMMIT và sổ kho
       không cho xóa, nên không dọn dữ liệu thử bằng ROLLBACK được.
     - Mỗi file kiểm thử dùng chủ hàng / kho riêng (T_IN, T_FEFO...) → không ảnh hưởng nhau.
     - Mọi ngày tính tương đối theo hôm nay → chạy đúng vào bất kỳ ngày nào.
   ============================================================= */
USE LogisticsWMS;
GO

IF SCHEMA_ID('test') IS NULL EXEC ('CREATE SCHEMA test');
GO

CREATE TABLE test.Result (
    ResultId  INT IDENTITY(1,1) PRIMARY KEY,
    Suite     NVARCHAR(100)  NOT NULL,
    Name      NVARCHAR(300)  NOT NULL,
    Passed    BIT            NOT NULL,
    Detail    NVARCHAR(2000) NULL,
    RunAt     DATETIME2(0)   NOT NULL DEFAULT (SYSDATETIME())
);
GO

-- Giá trị dùng chung giữa các phiên (bài thử tranh chấp)
CREATE TABLE test.Context (
    [Key]  NVARCHAR(50)  PRIMARY KEY,
    Value  NVARCHAR(400) NULL
);
GO

/* ---------- Ghi nhận kết quả ---------- */
CREATE OR ALTER PROCEDURE test.SetSuite @Suite NVARCHAR(100)
AS
    EXEC sys.sp_set_session_context @key = N'suite', @value = @Suite;
GO

CREATE OR ALTER PROCEDURE test.Record @Name NVARCHAR(300), @Passed BIT, @Detail NVARCHAR(2000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Suite NVARCHAR(100) = ISNULL(CAST(SESSION_CONTEXT(N'suite') AS NVARCHAR(100)), N'(chưa đặt)');

    INSERT test.Result (Suite, Name, Passed, Detail) VALUES (@Suite, @Name, @Passed, @Detail);

    PRINT CONCAT(CASE WHEN @Passed = 1 THEN N'PASS | ' ELSE N'FAIL | ' END, @Suite, N': ', @Name,
                 CASE WHEN @Passed = 0 THEN CONCAT(N'  →  ', @Detail) END);
END
GO

-- So sánh hai giá trị (truyền dưới dạng chuỗi); hai NULL coi là bằng nhau
CREATE OR ALTER PROCEDURE test.AssertEquals
    @Name NVARCHAR(300), @Expected NVARCHAR(4000), @Actual NVARCHAR(4000)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Ok BIT = CASE WHEN @Expected = @Actual OR (@Expected IS NULL AND @Actual IS NULL) THEN 1 ELSE 0 END;
    DECLARE @Detail NVARCHAR(2000) = CONCAT(N'mong đợi: ', ISNULL(@Expected, N'NULL'),
                                            N' | thực tế: ', ISNULL(@Actual, N'NULL'));
    EXEC test.Record @Name, @Ok, @Detail;
END
GO

-- Kiểm tra procedure báo đúng mã lỗi (@ActualNumber = NULL nghĩa là không có lỗi)
CREATE OR ALTER PROCEDURE test.AssertError
    @Name NVARCHAR(300), @ExpectedNumber INT, @ActualNumber INT, @ActualMessage NVARCHAR(2048) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Ok BIT = CASE WHEN @ActualNumber = @ExpectedNumber THEN 1 ELSE 0 END;
    DECLARE @Detail NVARCHAR(2000) = CONCAT(N'mong đợi lỗi ', @ExpectedNumber, N' | thực tế: ',
                                            ISNULL(CONCAT(N'lỗi ', @ActualNumber, N' ', @ActualMessage), N'không có lỗi'));
    EXEC test.Record @Name, @Ok, @Detail;
END
GO

CREATE OR ALTER PROCEDURE test.AssertTrue
    @Name NVARCHAR(300), @Condition BIT, @Detail NVARCHAR(2000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Ok BIT = ISNULL(@Condition, 0);
    EXEC test.Record @Name, @Ok, @Detail;
END
GO

-- Tổng kết; có kiểm thử thất bại thì báo lỗi để lệnh chạy kiểm thử trả mã lỗi
CREATE OR ALTER PROCEDURE test.Summary
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @Total INT, @Passed INT;
    SELECT @Total = COUNT(*), @Passed = ISNULL(SUM(CAST(Passed AS INT)), 0) FROM test.Result;

    SELECT Suite AS [Nhóm], COUNT(*) AS [Số kiểm tra], SUM(CAST(Passed AS INT)) AS [PASS],
           COUNT(*) - SUM(CAST(Passed AS INT)) AS [FAIL]
    FROM test.Result
    GROUP BY Suite
    ORDER BY MIN(ResultId);

    IF EXISTS (SELECT 1 FROM test.Result WHERE Passed = 0)
        SELECT Suite AS [Nhóm], Name AS [Kiểm tra thất bại], Detail AS [Chi tiết]
        FROM test.Result WHERE Passed = 0 ORDER BY ResultId;

    PRINT CONCAT(N'===== KẾT QUẢ: ', @Passed, N'/', @Total, N' PASS =====');

    IF @Total = 0 OR @Passed < @Total
        RAISERROR (N'Có kiểm thử thất bại.', 16, 1);
END
GO

/* ---------- Tạo dữ liệu thử ---------- */

-- Chủ hàng + kho + khu A + vị trí: RCV-01 (RECEIVING), A-01-01..A-01-05, A-02-01..A-02-05 (STORAGE)
CREATE OR ALTER PROCEDURE test.CreateMaster @OwnerCode VARCHAR(20), @WarehouseCode VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM dbo.Owner WHERE OwnerCode = @OwnerCode)
        INSERT dbo.Owner (OwnerCode, OwnerName) VALUES (@OwnerCode, CONCAT(N'Chủ hàng thử ', @OwnerCode));

    INSERT dbo.Warehouse (WarehouseCode, WarehouseName) VALUES (@WarehouseCode, CONCAT(N'Kho thử ', @WarehouseCode));
    DECLARE @WarehouseId INT = SCOPE_IDENTITY();

    INSERT dbo.Zone (WarehouseId, ZoneCode, ZoneName) VALUES (@WarehouseId, 'A', N'Khu A');
    DECLARE @ZoneId INT = SCOPE_IDENTITY();

    INSERT dbo.Location (WarehouseId, ZoneId, LocationCode, LocationType)
    SELECT @WarehouseId, @ZoneId, v.Code, v.LocationType
    FROM (VALUES ('RCV-01', 'RECEIVING'),
                 ('A-01-01', 'STORAGE'), ('A-01-02', 'STORAGE'), ('A-01-03', 'STORAGE'),
                 ('A-01-04', 'STORAGE'), ('A-01-05', 'STORAGE'),
                 ('A-02-01', 'STORAGE'), ('A-02-02', 'STORAGE'), ('A-02-03', 'STORAGE'),
                 ('A-02-04', 'STORAGE'), ('A-02-05', 'STORAGE')) v (Code, LocationType);
END
GO

CREATE OR ALTER PROCEDURE test.AddProduct @OwnerCode VARCHAR(20), @Sku VARCHAR(50), @ShelfLifeDays INT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dbo.Product (OwnerId, Sku, ProductName, Uom, ShelfLifeDays)
    SELECT OwnerId, @Sku, CONCAT(N'Sản phẩm ', @Sku), N'cái', @ShelfLifeDays
    FROM dbo.Owner WHERE OwnerCode = @OwnerCode;
END
GO

-- Nhập kho một lô bằng đúng các procedure thật: tạo → duyệt → nhận → cất lên @ToLocation.
-- @ToLocation = NULL: để hàng nằm ở khu nhận hàng RCV-01 (chưa cất).
CREATE OR ALTER PROCEDURE test.StockIn
    @OwnerCode VARCHAR(20), @WarehouseCode VARCHAR(20), @Sku VARCHAR(50), @LotNo VARCHAR(50),
    @ExpiryDate DATE, @Qty INT, @ToLocation VARCHAR(30) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @L dbo.tvp_OrderLines, @R dbo.tvp_ReceiptLines, @P dbo.tvp_PutAwayLines, @No VARCHAR(30);

    INSERT @L VALUES (1, @Sku, @Qty);
    EXEC dbo.sp_CreateInboundOrder @OwnerCode = @OwnerCode, @WarehouseCode = @WarehouseCode,
                                   @Lines = @L, @InboundNo = @No OUTPUT;
    EXEC dbo.sp_ConfirmInboundOrder @InboundNo = @No;

    INSERT @R (Sku, LotNo, ExpiryDate, Qty) VALUES (@Sku, @LotNo, @ExpiryDate, @Qty);
    EXEC dbo.sp_ReceiveGoods @InboundNo = @No, @LocationCode = 'RCV-01', @Lines = @R;

    IF @ToLocation IS NOT NULL
    BEGIN
        INSERT @P VALUES (@Sku, @LotNo, @ToLocation, @Qty);
        EXEC dbo.sp_PutAway @InboundNo = @No, @Lines = @P;
    END
END
GO

-- Tạo đơn xuất 1–2 dòng
CREATE OR ALTER PROCEDURE test.CreateOutbound
    @OwnerCode VARCHAR(20), @WarehouseCode VARCHAR(20),
    @Sku VARCHAR(50), @Qty INT, @Sku2 VARCHAR(50) = NULL, @Qty2 INT = NULL,
    @OutboundNo VARCHAR(30) OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @L dbo.tvp_OrderLines;
    INSERT @L VALUES (1, @Sku, @Qty);
    IF @Sku2 IS NOT NULL INSERT @L VALUES (2, @Sku2, @Qty2);

    EXEC dbo.sp_CreateOutboundOrder @OwnerCode = @OwnerCode, @WarehouseCode = @WarehouseCode,
         @ReceiverName = N'Người nhận thử', @ReceiverPhone = '0900000000',
         @DeliveryAddress = N'Hà Nội', @Lines = @L, @OutboundNo = @OutboundNo OUTPUT;
END
GO

-- Danh sách phân bổ của một đơn dạng chuỗi: 'L1@A-01-01=40,L2@A-02-03=40'
-- Xếp theo dòng đơn rồi theo thứ tự FEFO (không theo AllocationId: INSERT...SELECT
-- không đảm bảo thứ tự cấp IDENTITY).
CREATE OR ALTER FUNCTION test.fn_Allocations (@OutboundNo VARCHAR(30), @Status VARCHAR(20))
RETURNS NVARCHAR(4000)
AS
BEGIN
    RETURN (
        SELECT STRING_AGG(CONCAT(lot.LotNo, '@', loc.LocationCode, '=', a.Qty), ',')
               WITHIN GROUP (ORDER BY ol.LineNumber,
                                      CASE WHEN lot.ExpiryDate IS NULL THEN 1 ELSE 0 END,
                                      lot.ExpiryDate, lot.CreatedAt, loc.LocationCode)
        FROM dbo.Allocation a
        JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = a.OutboundOrderLineId
        JOIN dbo.OutboundOrder o ON o.OutboundOrderId = ol.OutboundOrderId
        JOIN dbo.Lot lot ON lot.LotId = a.LotId
        JOIN dbo.Location loc ON loc.LocationId = a.LocationId
        WHERE o.OutboundNo = @OutboundNo AND a.Status = @Status
    );
END
GO

-- Tồn của một SKU tại các ô kệ của một kho, dạng 'A-01-01:40/40,A-02-03:80/0' (tồn/đã giữ)
CREATE OR ALTER FUNCTION test.fn_Stock (@OwnerCode VARCHAR(20), @WarehouseCode VARCHAR(20), @Sku VARCHAR(50))
RETURNS NVARCHAR(4000)
AS
BEGIN
    RETURN (
        SELECT STRING_AGG(CONCAT(loc.LocationCode, ':', b.OnHandQty, '/', b.AllocatedQty), ',')
               WITHIN GROUP (ORDER BY loc.LocationCode, b.LotId)
        FROM dbo.InventoryBalance b
        JOIN dbo.Owner o ON o.OwnerId = b.OwnerId
        JOIN dbo.Product p ON p.ProductId = b.ProductId
        JOIN dbo.Location loc ON loc.LocationId = b.LocationId
        JOIN dbo.Warehouse w ON w.WarehouseId = loc.WarehouseId
        WHERE o.OwnerCode = @OwnerCode AND w.WarehouseCode = @WarehouseCode AND p.Sku = @Sku
          AND loc.LocationType = 'STORAGE'
    );
END
GO

PRINT N'Bộ kiểm thử đã sẵn sàng.';
GO
