/* =============================================================
   Báo cáo tồn hiện tại theo vị trí kệ – lô – hạn dùng.
   Đọc từ TỒN (InventoryBalance): con số hiện tại, không cần cộng sổ kho.

   Ví dụ:
     EXEC dbo.rpt_StockByLocation @WarehouseCode = 'HN01';
     EXEC dbo.rpt_StockByLocation @OwnerCode = 'ADF', @Sku = 'SUA-CU-S';

   Cột tính thêm (window function):
     Tổng ở vị trí    : SUM() OVER (PARTITION BY vị trí) — ô kệ đang chứa bao nhiêu
     Thứ tự xuất FEFO : ROW_NUMBER() OVER (PARTITION BY kho, chủ hàng, sản phẩm ORDER BY ...)
                        cùng quy tắc với sp_AllocateStock: số 1 là chỗ sẽ được lấy trước.
                        Để trống nếu không được phân bổ: hết hạn, ở khu nhận hàng,
                        vị trí ngừng hoạt động hoặc đã giữ hết.
   Lọc theo kho / chủ hàng / SKU không làm đổi thứ tự FEFO (đều là khóa của PARTITION).

   Mã lỗi:
     53002  Không tìm thấy chủ hàng / kho
     53003  Số ngày "sắp hết hạn" âm
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.rpt_StockByLocation
    @WarehouseCode   VARCHAR(20) = NULL,   -- NULL: mọi kho
    @OwnerCode       VARCHAR(20) = NULL,   -- NULL: mọi chủ hàng
    @Sku             VARCHAR(50) = NULL,   -- NULL: mọi SKU
    @NearExpiryDays  INT         = 30      -- hết hạn trong số ngày này: "Sắp hết hạn"
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnerId INT, @WarehouseId INT, @Msg NVARCHAR(2048),
            @Today DATE = CAST(SYSDATETIME() AS DATE);

    /* ---------- Kiểm tra tham số ---------- */
    IF @NearExpiryDays IS NULL OR @NearExpiryDays < 0
        THROW 53003, N'Số ngày sắp hết hạn phải từ 0 trở lên.', 1;

    IF @OwnerCode IS NOT NULL
    BEGIN
        SELECT @OwnerId = OwnerId FROM dbo.Owner WHERE OwnerCode = @OwnerCode;
        IF @OwnerId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Không tìm thấy chủ hàng ', @OwnerCode, N'.');
            THROW 53002, @Msg, 1;
        END
    END

    IF @WarehouseCode IS NOT NULL
    BEGIN
        SELECT @WarehouseId = WarehouseId FROM dbo.Warehouse WHERE WarehouseCode = @WarehouseCode;
        IF @WarehouseId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Không tìm thấy kho ', @WarehouseCode, N'.');
            THROW 53002, @Msg, 1;
        END
    END

    /* ---------- Tính ---------- */
    ;WITH Stock AS (
        SELECT b.OwnerId, b.ProductId, b.LocationId,
               b.OnHandQty, b.AllocatedQty, b.AvailableQty,
               loc.WarehouseId, loc.ZoneId, loc.LocationCode, loc.LocationType,
               lot.LotNo, lot.ManufactureDate, lot.ExpiryDate, lot.CreatedAt AS LotCreatedAt,
               -- Được phân bổ không: cùng điều kiện với sp_AllocateStock
               CASE WHEN loc.LocationType = 'STORAGE' AND loc.IsActive = 1
                         AND (lot.ExpiryDate IS NULL OR lot.ExpiryDate >= @Today)
                         AND b.AvailableQty > 0
                    THEN 1 ELSE 0 END AS Eligible
        FROM dbo.InventoryBalance b
        JOIN dbo.Location loc ON loc.LocationId = b.LocationId
        JOIN dbo.Lot lot      ON lot.LotId = b.LotId
        WHERE b.OnHandQty > 0
          AND (@OwnerId IS NULL OR b.OwnerId = @OwnerId)
          AND (@WarehouseId IS NULL OR loc.WarehouseId = @WarehouseId)
    )
    SELECT w.WarehouseCode                         AS [Kho],
           z.ZoneCode                              AS [Khu],
           s.LocationCode                          AS [Vị trí],
           s.LocationType                          AS [Loại vị trí],
           o.OwnerCode                             AS [Chủ hàng],
           p.Sku                                   AS [SKU],
           p.ProductName                           AS [Tên sản phẩm],
           p.Uom                                   AS [ĐVT],
           s.LotNo                                 AS [Lô],
           s.ManufactureDate                       AS [Ngày SX],
           s.ExpiryDate                            AS [Hạn dùng],
           DATEDIFF(DAY, @Today, s.ExpiryDate)     AS [Còn (ngày)],
           CASE WHEN s.ExpiryDate IS NULL                                   THEN N'Không có hạn'
                WHEN s.ExpiryDate < @Today                                  THEN N'Đã hết hạn'
                WHEN s.ExpiryDate <= DATEADD(DAY, @NearExpiryDays, @Today) THEN N'Sắp hết hạn'
                ELSE N'Còn hạn' END                AS [Tình trạng hạn],
           s.OnHandQty                             AS [Tồn],
           s.AllocatedQty                          AS [Đã giữ],
           s.AvailableQty                          AS [Khả dụng],
           SUM(s.OnHandQty) OVER (PARTITION BY s.LocationId) AS [Tổng ở vị trí],
           CASE WHEN s.Eligible = 1 THEN
               ROW_NUMBER() OVER (
                   PARTITION BY s.WarehouseId, s.OwnerId, s.ProductId, s.Eligible
                   ORDER BY CASE WHEN s.ExpiryDate IS NULL THEN 1 ELSE 0 END,
                            s.ExpiryDate, s.LotCreatedAt, s.LocationCode)
           END                                     AS [Thứ tự xuất FEFO]
    FROM Stock s
    JOIN dbo.Warehouse w ON w.WarehouseId = s.WarehouseId
    JOIN dbo.Zone z      ON z.ZoneId = s.ZoneId
    JOIN dbo.Owner o     ON o.OwnerId = s.OwnerId
    JOIN dbo.Product p   ON p.ProductId = s.ProductId
    WHERE @Sku IS NULL OR p.Sku = @Sku
    ORDER BY w.WarehouseCode, s.LocationCode, o.OwnerCode, p.Sku,
             CASE WHEN s.ExpiryDate IS NULL THEN 1 ELSE 0 END, s.ExpiryDate, s.LotNo
    -- Biên dịch lại với giá trị thật của @OwnerId, @Sku...: lọc một SKU thành seek
    -- (Product theo mã → tồn theo UQ_InventoryBalance_Key) thay vì đọc tồn cả kho rồi mới lọc.
    OPTION (RECOMPILE);
END
GO
