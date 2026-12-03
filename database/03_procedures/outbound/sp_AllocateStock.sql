/* =============================================================
   Phân bổ tồn kho cho đơn xuất theo FEFO (First Expired, First Out).
   Đơn xuất: Draft → Allocated. Tồn thực tế không đổi (hàng còn trên kệ),
   chỉ tăng "đã giữ" (AllocatedQty) → không ghi sổ kho.

   Ví dụ:
     EXEC dbo.sp_AllocateStock @OutboundNo = 'OB-20261203-000001';

   Quy tắc FEFO:
     1. Chỉ xét tồn đúng chủ hàng, đúng kho, ở vị trí STORAGE đang hoạt động, khả dụng > 0.
     2. Bỏ lô đã hết hạn (hạn dùng < hôm nay).
     3. Thứ tự: hạn dùng sớm nhất (hàng không hạn xếp cuối)
                → lô nhận vào kho sớm hơn → mã vị trí.
     4. Lấy dần theo thứ tự trên tới khi đủ; một dòng đơn có thể lấy từ nhiều lô, nhiều vị trí.
     5. Thiếu ở BẤT KỲ dòng nào → từ chối cả đơn, không giữ dòng nào.

   Cách tính: window function (lũy kế), một câu SQL cho cả đơn, không vòng lặp:
     Lấy = MIN(Khả dụng, Cần − Lũy kế khả dụng của các dòng tồn đứng trước)

   Chống hai đơn giành cùng một lô: đọc các dòng tồn ứng viên WITH (UPDLOCK).
   Đơn khác muốn giữ cùng dòng tồn phải chờ; tới lượt thì đọc số khả dụng đã giảm.

   Mã lỗi:
     52011  Không tìm thấy đơn xuất
     52012  Đơn không ở trạng thái Draft
     52013  Không đủ hàng khả dụng (liệt kê SKU: cần, khả dụng)
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.sp_AllocateStock
    @OutboundNo  VARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @OrderId INT, @OwnerId INT, @WarehouseId INT, @Status VARCHAR(20),
            @Msg NVARCHAR(2048), @Now DATETIME2(0) = SYSDATETIME(),
            @Today DATE = CAST(SYSDATETIME() AS DATE);

    -- Các dòng tồn có thể lấy cho từng dòng đơn, kèm thứ tự FEFO
    DECLARE @Candidate TABLE (
        OutboundOrderLineId  INT  NOT NULL,
        BalanceId            INT  NOT NULL,
        LotId                INT  NOT NULL,
        LocationId           INT  NOT NULL,
        Available            INT  NOT NULL,
        FefoRank             INT  NOT NULL,
        PRIMARY KEY (OutboundOrderLineId, FefoRank)
    );

    -- Kết quả phân bổ: lấy bao nhiêu từ mỗi dòng tồn
    DECLARE @Pick TABLE (
        OutboundOrderLineId  INT  NOT NULL,
        BalanceId            INT  NOT NULL,
        LotId                INT  NOT NULL,
        LocationId           INT  NOT NULL,
        Qty                  INT  NOT NULL
    );

    BEGIN TRY
        BEGIN TRAN;

        /* ---------- 1. Khóa đơn, kiểm tra trạng thái ---------- */
        SELECT @OrderId = OutboundOrderId, @OwnerId = OwnerId,
               @WarehouseId = WarehouseId, @Status = Status
        FROM dbo.OutboundOrder WITH (UPDLOCK, ROWLOCK)
        WHERE OutboundNo = @OutboundNo;

        IF @OrderId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Không tìm thấy đơn xuất ', @OutboundNo, N'.');
            THROW 52011, @Msg, 1;
        END

        IF @Status <> 'Draft'
        BEGIN
            SET @Msg = CONCAT(N'Đơn ', @OutboundNo, N' đang ở trạng thái ', @Status,
                              N', chỉ phân bổ được đơn ở trạng thái Draft.');
            THROW 52012, @Msg, 1;
        END

        /* ---------- 2. Đọc + khóa các dòng tồn ứng viên, xếp hạng FEFO ----------
           UPDLOCK giữ tới hết transaction: đơn khác giành cùng dòng tồn phải chờ */
        INSERT @Candidate (OutboundOrderLineId, BalanceId, LotId, LocationId, Available, FefoRank)
        SELECT ol.OutboundOrderLineId, b.BalanceId, b.LotId, b.LocationId,
               b.OnHandQty - b.AllocatedQty,
               ROW_NUMBER() OVER (
                   PARTITION BY ol.OutboundOrderLineId
                   ORDER BY CASE WHEN lot.ExpiryDate IS NULL THEN 1 ELSE 0 END,  -- hàng không hạn xếp cuối
                            lot.ExpiryDate,                                       -- hết hạn trước, xuất trước
                            lot.CreatedAt,                                        -- nhận vào kho trước
                            loc.LocationCode)
        FROM dbo.OutboundOrderLine ol
        JOIN dbo.InventoryBalance b WITH (UPDLOCK, ROWLOCK)
          ON b.OwnerId = ol.OwnerId AND b.ProductId = ol.ProductId
        JOIN dbo.Location loc
          ON loc.LocationId = b.LocationId
        JOIN dbo.Lot lot
          ON lot.LotId = b.LotId
        WHERE ol.OutboundOrderId = @OrderId
          AND loc.WarehouseId = @WarehouseId
          AND loc.LocationType = 'STORAGE'
          AND loc.IsActive = 1
          AND (lot.ExpiryDate IS NULL OR lot.ExpiryDate >= @Today)
          AND b.OnHandQty - b.AllocatedQty > 0;

        /* ---------- 3. Đủ hàng cho TỪNG dòng? Thiếu → từ chối cả đơn ---------- */
        SELECT @Msg = STRING_AGG(CONCAT(p.Sku, N' cần ', ol.OrderedQty,
                                        N', khả dụng ', ISNULL(c.Total, 0)), '; ')
                      WITHIN GROUP (ORDER BY ol.LineNumber)
        FROM dbo.OutboundOrderLine ol
        JOIN dbo.Product p ON p.ProductId = ol.ProductId
        LEFT JOIN (SELECT OutboundOrderLineId, SUM(Available) AS Total
                   FROM @Candidate GROUP BY OutboundOrderLineId) c
               ON c.OutboundOrderLineId = ol.OutboundOrderLineId
        WHERE ol.OutboundOrderId = @OrderId
          AND ISNULL(c.Total, 0) < ol.OrderedQty;

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'Không đủ hàng khả dụng cho đơn ', @OutboundNo, N': ', @Msg,
                              N'. Không dòng nào được phân bổ.');
            THROW 52013, @Msg, 1;
        END

        /* ---------- 4. Tính số lấy từ mỗi dòng tồn bằng lũy kế ----------
           AvailableBefore = tổng khả dụng của các dòng tồn đứng trước theo FEFO */
        INSERT @Pick (OutboundOrderLineId, BalanceId, LotId, LocationId, Qty)
        SELECT x.OutboundOrderLineId, x.BalanceId, x.LotId, x.LocationId,
               CASE WHEN x.Available < x.OrderedQty - x.AvailableBefore
                    THEN x.Available
                    ELSE x.OrderedQty - x.AvailableBefore
               END
        FROM (
            SELECT c.OutboundOrderLineId, c.BalanceId, c.LotId, c.LocationId, c.Available,
                   ol.OrderedQty,
                   ISNULL(SUM(c.Available) OVER (
                              PARTITION BY c.OutboundOrderLineId
                              ORDER BY c.FefoRank
                              ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS AvailableBefore
            FROM @Candidate c
            JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = c.OutboundOrderLineId
        ) x
        WHERE x.AvailableBefore < x.OrderedQty;   -- dòng tồn đứng sau khi đã đủ thì bỏ

        /* ---------- 5. Ghi dòng phân bổ ---------- */
        INSERT dbo.Allocation (OutboundOrderLineId, LotId, LocationId, Qty, Status, AllocatedAt)
        SELECT OutboundOrderLineId, LotId, LocationId, Qty, 'Active', @Now
        FROM @Pick;

        /* ---------- 6. Tăng "đã giữ" trên dòng tồn ----------
           Gộp theo dòng tồn: hai dòng đơn khác nhau không thể cùng sản phẩm (UNIQUE),
           nhưng gộp vẫn an toàn và rõ ràng */
        UPDATE b
        SET AllocatedQty = b.AllocatedQty + p.Qty,
            UpdatedAt = @Now
        FROM dbo.InventoryBalance b
        JOIN (SELECT BalanceId, SUM(Qty) AS Qty FROM @Pick GROUP BY BalanceId) p
          ON p.BalanceId = b.BalanceId;

        /* ---------- 7. Đơn → Allocated ---------- */
        UPDATE dbo.OutboundOrder
        SET Status = 'Allocated',
            AllocatedAt = @Now
        WHERE OutboundOrderId = @OrderId;

        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END
GO
