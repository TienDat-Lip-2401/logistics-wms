/* =============================================================
   Xác nhận lấy hàng: thủ kho lấy đúng lô, đúng vị trí, đúng số lượng đã phân bổ.
   Đơn xuất: Allocated → Picked. Tất cả trong MỘT transaction:
     dòng phân bổ Active → Picked, trừ tồn thực tế và "đã giữ",
     ghi sổ kho PICK cho từng dòng phân bổ.
   Khả dụng không đổi: hàng đã giữ giờ rời kệ.

   Ví dụ:
     EXEC dbo.sp_ConfirmPick @OutboundNo = 'OB-20261203-000001', @PickedBy = N'Thủ kho Lan';

   Quy tắc:
     - Xác nhận cả đơn trong một lần (lấy đúng như phân bổ).
     - Lô đã hết hạn kể từ lúc phân bổ → chặn; hủy đơn rồi tạo lại để phân bổ lô khác.

   Mã lỗi:
     52031  Không tìm thấy đơn xuất
     52032  Đơn không ở trạng thái Allocated
     52033  Có lô đã giữ nay đã hết hạn (liệt kê)
     52034  Tồn kho không khớp phân bổ (dữ liệu bất thường)
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.sp_ConfirmPick
    @OutboundNo  VARCHAR(30),
    @PickedBy    NVARCHAR(100) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @OrderId INT, @OwnerId INT, @Status VARCHAR(20),
            @Msg NVARCHAR(2048), @Now DATETIME2(0) = SYSDATETIME(),
            @Today DATE = CAST(SYSDATETIME() AS DATE);

    -- Các dòng phân bổ vừa lấy (lấy bằng OUTPUT) để trừ tồn và ghi sổ kho
    DECLARE @Picked TABLE (AllocationId INT NOT NULL, LotId INT NOT NULL,
                           LocationId INT NOT NULL, Qty INT NOT NULL);

    BEGIN TRY
        BEGIN TRAN;

        /* ---------- 1. Khóa đơn, kiểm tra trạng thái ---------- */
        SELECT @OrderId = OutboundOrderId, @OwnerId = OwnerId, @Status = Status
        FROM dbo.OutboundOrder WITH (UPDLOCK, ROWLOCK)
        WHERE OutboundNo = @OutboundNo;

        IF @OrderId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Không tìm thấy đơn xuất ', @OutboundNo, N'.');
            THROW 52031, @Msg, 1;
        END

        IF @Status <> 'Allocated'
        BEGIN
            SET @Msg = CONCAT(N'Đơn ', @OutboundNo, N' đang ở trạng thái ', @Status,
                              N', chỉ lấy hàng cho đơn đã phân bổ (Allocated).');
            THROW 52032, @Msg, 1;
        END

        /* ---------- 2. Không giao hàng đã hết hạn ---------- */
        SELECT @Msg = STRING_AGG(CONCAT(p.Sku, '/', lot.LotNo, N' (hạn ',
                                        CONVERT(CHAR(10), lot.ExpiryDate, 103), N')'), ', ')
        FROM dbo.Allocation a
        JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = a.OutboundOrderLineId
        JOIN dbo.Lot lot ON lot.LotId = a.LotId
        JOIN dbo.Product p ON p.ProductId = lot.ProductId
        WHERE ol.OutboundOrderId = @OrderId
          AND a.Status = 'Active'
          AND lot.ExpiryDate < @Today;

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'Lô đã hết hạn kể từ lúc phân bổ: ', @Msg,
                              N'. Hãy hủy đơn và tạo lại để phân bổ lô khác.');
            THROW 52033, @Msg, 1;
        END

        /* ---------- 3. Dòng phân bổ Active → Picked ---------- */
        UPDATE a
        SET Status = 'Picked',
            PickedAt = @Now,
            PickedBy = @PickedBy
        OUTPUT INSERTED.AllocationId, INSERTED.LotId, INSERTED.LocationId, INSERTED.Qty
          INTO @Picked (AllocationId, LotId, LocationId, Qty)
        FROM dbo.Allocation a
        JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = a.OutboundOrderLineId
        WHERE ol.OutboundOrderId = @OrderId
          AND a.Status = 'Active';

        /* ---------- 4. Trừ tồn thực tế và "đã giữ" (gộp theo lô + vị trí) ---------- */
        UPDATE b
        SET OnHandQty    = b.OnHandQty - p.Qty,
            AllocatedQty = b.AllocatedQty - p.Qty,
            UpdatedAt    = @Now
        FROM dbo.InventoryBalance b
        JOIN (SELECT LotId, LocationId, SUM(Qty) AS Qty
              FROM @Picked GROUP BY LotId, LocationId) p
          ON b.OwnerId = @OwnerId AND b.LotId = p.LotId AND b.LocationId = p.LocationId;

        IF @@ROWCOUNT <> (SELECT COUNT(*) FROM (SELECT DISTINCT LotId, LocationId FROM @Picked) x)
            THROW 52034, N'Tồn kho không khớp phân bổ. Kiểm tra lại dữ liệu tồn kho.', 1;

        /* ---------- 5. Sổ kho: mỗi dòng phân bổ một dòng PICK (−) ---------- */
        INSERT dbo.InventoryLedger (TxnAt, TxnType, OwnerId, ProductId, LotId, LocationId,
                                    QtyChange, RefType, RefId, RefNo, CreatedBy)
        SELECT @Now, 'PICK', @OwnerId, lot.ProductId, p.LotId, p.LocationId,
               -p.Qty, 'ALLOCATION', p.AllocationId, @OutboundNo, @PickedBy
        FROM @Picked p
        JOIN dbo.Lot lot ON lot.LotId = p.LotId;

        /* ---------- 6. Đơn → Picked ---------- */
        UPDATE dbo.OutboundOrder
        SET Status = 'Picked',
            PickedAt = @Now
        WHERE OutboundOrderId = @OrderId;

        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END
GO
