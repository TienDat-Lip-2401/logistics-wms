/* =============================================================
   Báo cáo hàng sắp hết hạn (và đã hết hạn còn nằm trong kho), kèm dự báo phải hủy.
   Mỗi dòng là một lô trong một kho (cộng gộp các vị trí).

   Ví dụ:
     EXEC dbo.rpt_ExpiringStock @Days = 30;
     EXEC dbo.rpt_ExpiringStock @Days = 7, @WarehouseCode = 'HN01', @OwnerCode = 'ADF';

   Dự báo "tồn khi hết hạn" (hàng có nguy cơ phải hủy):
     1. Tốc độ bán = tổng PICK 30 ngày gần nhất (tính cả hôm nay) / 30, theo kho + sản phẩm.
     2. Xuất theo FEFO: lô hết hạn sớm hơn được bán trước. Lượng bán được tới hạn của lô X
        phải "tiêu" hết các lô đứng trước X rồi mới tới X:
          Lũy kế khả dụng(X) = SUM(khả dụng) OVER (ORDER BY hạn dùng ROWS UNBOUNDED PRECEDING)
          Tồn khi hết hạn(X) = MAX(0, MIN(khả dụng của X, Lũy kế(X) − tốc độ bán × số ngày còn))
        Số ngày còn tính thận trọng (không tính ngày hết hạn). Làm tròn lên.
     3. Lô đã hết hạn: toàn bộ tồn phải hủy.
   Hàng đã giữ cho đơn (Đã giữ) coi như sẽ xuất, không tính vào phần phải hủy.

   Mã lỗi:
     53002  Không tìm thấy chủ hàng / kho
     53003  Số ngày âm
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.rpt_ExpiringStock
    @Days           INT         = 30,     -- lô hết hạn trong số ngày tới (kể cả lô đã hết hạn)
    @WarehouseCode  VARCHAR(20) = NULL,   -- NULL: mọi kho
    @OwnerCode      VARCHAR(20) = NULL    -- NULL: mọi chủ hàng
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnerId INT, @WarehouseId INT, @Msg NVARCHAR(2048),
            @Today DATE = CAST(SYSDATETIME() AS DATE),
            @Horizon DATE, @SalesFrom DATETIME2(0), @SalesTo DATETIME2(0);

    /* ---------- Kiểm tra tham số ---------- */
    IF @Days IS NULL OR @Days < 0
        THROW 53003, N'Số ngày phải từ 0 trở lên.', 1;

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

    SELECT @Horizon   = DATEADD(DAY, @Days, @Today),
           @SalesFrom = DATEADD(DAY, -29, @Today),               -- 30 ngày gồm cả hôm nay
           @SalesTo   = DATEADD(DAY, 1, CAST(@Today AS DATETIME2(0)));

    /* ---------- Tính ---------- */
    ;WITH LotStock AS (
        -- Tồn từng lô trong từng kho (cộng các vị trí). Chỉ lô có hạn dùng, hết hạn trước @Horizon.
        SELECT b.OwnerId, loc.WarehouseId, b.ProductId, b.LotId,
               SUM(b.OnHandQty)    AS OnHandQty,
               SUM(b.AllocatedQty) AS AllocatedQty,
               SUM(b.AvailableQty) AS AvailableQty,
               STRING_AGG(CONCAT(loc.LocationCode, ' (', b.OnHandQty, ')'), ', ')
                   WITHIN GROUP (ORDER BY loc.LocationCode) AS Locations
        FROM dbo.InventoryBalance b
        JOIN dbo.Location loc ON loc.LocationId = b.LocationId
        JOIN dbo.Lot lot      ON lot.LotId = b.LotId
        WHERE b.OnHandQty > 0
          AND lot.ExpiryDate <= @Horizon                  -- NULL (không hạn) tự bị loại
          AND (@OwnerId IS NULL OR b.OwnerId = @OwnerId)
          AND (@WarehouseId IS NULL OR loc.WarehouseId = @WarehouseId)
        GROUP BY b.OwnerId, loc.WarehouseId, b.ProductId, b.LotId
    ),
    Sales AS (
        -- Bán bình quân / ngày trong 30 ngày gần nhất, theo kho + sản phẩm
        SELECT g.OwnerId, loc.WarehouseId, g.ProductId,
               CAST(SUM(-g.QtyChange) AS DECIMAL(18,4)) / 30 AS AvgDaily
        FROM dbo.InventoryLedger g
        JOIN dbo.Location loc ON loc.LocationId = g.LocationId
        WHERE g.TxnType = 'PICK'
          AND g.TxnAt >= @SalesFrom AND g.TxnAt < @SalesTo
          AND (@OwnerId IS NULL OR g.OwnerId = @OwnerId)
          AND (@WarehouseId IS NULL OR loc.WarehouseId = @WarehouseId)
        GROUP BY g.OwnerId, loc.WarehouseId, g.ProductId
    ),
    Ranked AS (
        SELECT ls.*, lot.LotNo, lot.ExpiryDate,
               DATEDIFF(DAY, @Today, lot.ExpiryDate) AS DaysLeft,
               ISNULL(s.AvgDaily, 0)                 AS AvgDaily,
               -- Lũy kế khả dụng theo FEFO, chỉ tính các lô còn bán được (chưa hết hạn)
               CASE WHEN lot.ExpiryDate >= @Today THEN
                   SUM(CASE WHEN lot.ExpiryDate >= @Today THEN ls.AvailableQty ELSE 0 END) OVER (
                       PARTITION BY ls.OwnerId, ls.WarehouseId, ls.ProductId
                       ORDER BY lot.ExpiryDate, lot.CreatedAt, ls.LotId
                       ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
               END AS CumAvailable
        FROM LotStock ls
        JOIN dbo.Lot lot ON lot.LotId = ls.LotId
        LEFT JOIN Sales s ON s.OwnerId = ls.OwnerId AND s.WarehouseId = ls.WarehouseId
                         AND s.ProductId = ls.ProductId
    )
    SELECT o.OwnerCode                                  AS [Chủ hàng],
           w.WarehouseCode                              AS [Kho],
           p.Sku                                        AS [SKU],
           p.ProductName                                AS [Tên sản phẩm],
           r.LotNo                                      AS [Lô],
           r.ExpiryDate                                 AS [Hạn dùng],
           r.DaysLeft                                   AS [Còn (ngày)],
           CASE WHEN r.DaysLeft < 0  THEN N'Đã hết hạn'
                WHEN r.DaysLeft <= 7 THEN N'≤ 7 ngày'
                ELSE CONCAT(N'≤ ', @Days, N' ngày') END AS [Mức],
           r.OnHandQty                                  AS [Tồn],
           r.AllocatedQty                               AS [Đã giữ],
           r.AvailableQty                               AS [Khả dụng],
           r.Locations                                  AS [Vị trí],
           CAST(r.AvgDaily AS DECIMAL(10,2))            AS [Bán TB/ngày],
           CASE WHEN r.DaysLeft < 0 THEN r.OnHandQty
                ELSE CAST(CEILING(
                         CASE WHEN r.CumAvailable - r.AvgDaily * r.DaysLeft <= 0 THEN 0
                              WHEN r.CumAvailable - r.AvgDaily * r.DaysLeft < r.AvailableQty
                                   THEN r.CumAvailable - r.AvgDaily * r.DaysLeft
                              ELSE r.AvailableQty END) AS INT)
           END                                          AS [Dự kiến tồn khi hết hạn]
    FROM Ranked r
    JOIN dbo.Owner o     ON o.OwnerId = r.OwnerId
    JOIN dbo.Warehouse w ON w.WarehouseId = r.WarehouseId
    JOIN dbo.Product p   ON p.ProductId = r.ProductId
    ORDER BY r.ExpiryDate, o.OwnerCode, w.WarehouseCode, p.Sku, r.LotNo;
END
GO
