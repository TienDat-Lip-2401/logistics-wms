/* =============================================================
   Hủy đơn xuất: Draft hoặc Allocated → Cancelled.
   Đơn đã Allocated: nhả hàng đã giữ — mọi dòng phân bổ Active → Released,
   AllocatedQty giảm đúng bằng số đã giữ (khả dụng tăng lại).
   Tồn thực tế không đổi (hàng chưa rời kệ) → không ghi sổ kho.
   Đơn đã Picked / Shipped không hủy được (hoàn hàng: ngoài phạm vi).

   Ví dụ:
     EXEC dbo.sp_CancelOutboundOrder @OutboundNo = 'OB-20261203-000001',
                                     @Reason     = N'Người mua hủy đơn';

   Mã lỗi:
     52021  Không tìm thấy đơn xuất
     52022  Đơn không ở trạng thái Draft / Allocated
     52023  Không có lý do hủy
     52024  Số đã giữ trên tồn kho không khớp phân bổ (dữ liệu bất thường)
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.sp_CancelOutboundOrder
    @OutboundNo  VARCHAR(30),
    @Reason      NVARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @OrderId INT, @OwnerId INT, @Status VARCHAR(20),
            @Msg NVARCHAR(2048), @Now DATETIME2(0) = SYSDATETIME();

    -- Các dòng phân bổ vừa nhả (lấy bằng OUTPUT) để trừ "đã giữ"
    DECLARE @Released TABLE (LotId INT NOT NULL, LocationId INT NOT NULL, Qty INT NOT NULL);

    BEGIN TRY
        IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL
            THROW 52023, N'Phải nhập lý do hủy đơn.', 1;

        BEGIN TRAN;

        /* ---------- 1. Khóa đơn, kiểm tra trạng thái ----------
           Cùng khóa với sp_ConfirmPick: hủy và lấy hàng cùng lúc thì chỉ một bên thắng */
        SELECT @OrderId = OutboundOrderId, @OwnerId = OwnerId, @Status = Status
        FROM dbo.OutboundOrder WITH (UPDLOCK, ROWLOCK)
        WHERE OutboundNo = @OutboundNo;

        IF @OrderId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Không tìm thấy đơn xuất ', @OutboundNo, N'.');
            THROW 52021, @Msg, 1;
        END

        IF @Status NOT IN ('Draft', 'Allocated')
        BEGIN
            SET @Msg = CONCAT(N'Đơn ', @OutboundNo, N' đang ở trạng thái ', @Status,
                              N', chỉ hủy được đơn ở trạng thái Draft hoặc Allocated.');
            THROW 52022, @Msg, 1;
        END

        /* ---------- 2. Nhả hàng đã giữ (chỉ có khi đơn đã Allocated) ---------- */
        IF @Status = 'Allocated'
        BEGIN
            UPDATE a
            SET Status = 'Released',
                ReleasedAt = @Now
            OUTPUT INSERTED.LotId, INSERTED.LocationId, INSERTED.Qty
              INTO @Released (LotId, LocationId, Qty)
            FROM dbo.Allocation a
            JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = a.OutboundOrderLineId
            WHERE ol.OutboundOrderId = @OrderId
              AND a.Status = 'Active';

            UPDATE b
            SET AllocatedQty = b.AllocatedQty - r.Qty,
                UpdatedAt = @Now
            FROM dbo.InventoryBalance b
            JOIN (SELECT LotId, LocationId, SUM(Qty) AS Qty
                  FROM @Released GROUP BY LotId, LocationId) r
              ON b.OwnerId = @OwnerId AND b.LotId = r.LotId AND b.LocationId = r.LocationId;

            -- Mỗi (lô, vị trí) đã giữ phải có đúng một dòng tồn
            IF @@ROWCOUNT <> (SELECT COUNT(*) FROM (SELECT DISTINCT LotId, LocationId FROM @Released) x)
                THROW 52024, N'Số đã giữ trên tồn kho không khớp phân bổ. Kiểm tra lại dữ liệu tồn kho.', 1;
        END

        /* ---------- 3. Đơn → Cancelled ---------- */
        UPDATE dbo.OutboundOrder
        SET Status = 'Cancelled',
            CancelledAt = @Now,
            CancelReason = LTRIM(RTRIM(@Reason))
        WHERE OutboundOrderId = @OrderId;

        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END
GO
