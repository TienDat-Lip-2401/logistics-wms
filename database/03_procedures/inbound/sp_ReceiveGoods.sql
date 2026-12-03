/* =============================================================
   Nhận hàng: thủ kho đếm thực tế, ghi theo lô vào khu nhận hàng (RECEIVING).
   Đơn nhập: Confirmed → Received. Tất cả trong MỘT transaction:
     phiếu nhận, lô, dòng nhận, số thực nhận + chênh lệch, cộng tồn, ghi sổ kho.

   Ví dụ:
     DECLARE @R dbo.tvp_ReceiptLines;
     INSERT @R (Sku, LotNo, ManufactureDate, ExpiryDate, Qty) VALUES
         ('SUA-180ML', 'L240115', '2026-10-15', '2027-01-15', 60),
         ('SUA-180ML', 'L240301', '2026-12-01', '2027-03-01', 36);
     EXEC dbo.sp_ReceiveGoods @InboundNo = 'IB-20261203-000001', @LocationCode = 'RCV-01',
                              @ReceivedBy = N'Thủ kho Hùng', @Lines = @R;

   Quy tắc:
     - Dòng đơn không có trong @Lines = hàng không về (thực nhận 0).
     - Nhận thừa được chấp nhận, chênh lệch dương.
     - Số lô đã có của sản phẩm → dùng lại lô; hạn dùng nhập vào phải khớp hạn đã lưu.
     - Lô mới thiếu hạn dùng → tự tính = ngày SX + ShelfLifeDays (nếu có).
     - Sản phẩm có hạn dùng mà không xác định được hạn → từ chối.
     - Lô đã hết hạn (hạn dùng < hôm nay) → từ chối.

   Mã lỗi:
     51021  Không tìm thấy đơn nhập
     51022  Đơn không ở trạng thái Confirmed
     51023  Vị trí không phải khu nhận hàng đang hoạt động của kho của đơn
     51024  SKU không có trong đơn (liệt kê)
     51025  Không có dòng nào được nhận
     51026  Hạn dùng khác với lô đã lưu (liệt kê)
     51027  Thiếu hạn dùng cho hàng có hạn dùng (liệt kê)
     51028  Lô đã hết hạn (liệt kê)
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.sp_ReceiveGoods
    @InboundNo     VARCHAR(30),
    @LocationCode  VARCHAR(30),
    @ReceivedBy    NVARCHAR(100)  = NULL,
    @Lines         dbo.tvp_ReceiptLines READONLY,
    @ReceiptNo     VARCHAR(30)    = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @OrderId INT, @OwnerId INT, @WarehouseId INT, @Status VARCHAR(20),
            @LocationId INT, @ReceiptId INT, @Msg NVARCHAR(2048),
            @Now DATETIME2(0) = SYSDATETIME(),
            @Today DATE = CAST(SYSDATETIME() AS DATE);

    -- Bảng làm việc: mỗi dòng nhận sau khi tra ra dòng đơn, sản phẩm, lô
    DECLARE @W TABLE (
        Sku                 VARCHAR(50) NOT NULL,
        LotNo               VARCHAR(50) NOT NULL,
        Qty                 INT         NOT NULL,
        ManufactureDate     DATE        NULL,
        InputExpiry         DATE        NULL,
        InboundOrderLineId  INT         NULL,
        ProductId           INT         NULL,
        ShelfLifeDays       INT         NULL,
        ExistingLotId       INT         NULL,
        ExistingExpiry      DATE        NULL,
        ExpiryDate          DATE        NULL,   -- hạn dùng cuối cùng
        LotId               INT         NULL,
        PRIMARY KEY (Sku, LotNo)
    );

    -- Id các dòng nhận vừa tạo (lấy bằng OUTPUT) để ghi sổ kho
    DECLARE @RL TABLE (ReceiptLineId INT NOT NULL, LotId INT NOT NULL, Qty INT NOT NULL);

    BEGIN TRY
        BEGIN TRAN;

        /* ---------- 1. Khóa đơn, kiểm tra trạng thái ----------
           UPDLOCK: phiên khác nhận cùng đơn phải chờ tới khi phiên này xong */
        SELECT @OrderId = InboundOrderId, @OwnerId = OwnerId,
               @WarehouseId = WarehouseId, @Status = Status
        FROM dbo.InboundOrder WITH (UPDLOCK, ROWLOCK)
        WHERE InboundNo = @InboundNo;

        IF @OrderId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Không tìm thấy đơn nhập ', @InboundNo, N'.');
            THROW 51021, @Msg, 1;
        END

        IF @Status <> 'Confirmed'
        BEGIN
            SET @Msg = CONCAT(N'Đơn ', @InboundNo, N' đang ở trạng thái ', @Status,
                              N', chỉ nhận hàng cho đơn ở trạng thái Confirmed.');
            THROW 51022, @Msg, 1;
        END

        /* ---------- 2. Vị trí nhận hàng ---------- */
        SELECT @LocationId = LocationId
        FROM dbo.Location
        WHERE WarehouseId = @WarehouseId AND LocationCode = @LocationCode
          AND LocationType = 'RECEIVING' AND IsActive = 1;

        IF @LocationId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Vị trí ', @LocationCode,
                              N' không phải khu nhận hàng (RECEIVING) đang hoạt động thuộc kho của đơn.');
            THROW 51023, @Msg, 1;
        END

        IF NOT EXISTS (SELECT 1 FROM @Lines)
            THROW 51025, N'Không có dòng nào được nhận. Nếu hàng không về, hãy hủy đơn (sp_CancelInboundOrder).', 1;

        /* ---------- 3. Tra dòng đơn, sản phẩm, lô cho từng dòng nhận ----------
           UPDLOCK, HOLDLOCK trên Lot: hai phiên cùng tạo một số lô mới thì phiên sau chờ,
           rồi thấy lô đã có và dùng lại, thay vì lỗi trùng */
        INSERT @W (Sku, LotNo, Qty, ManufactureDate, InputExpiry,
                   InboundOrderLineId, ProductId, ShelfLifeDays, ExistingLotId, ExistingExpiry)
        SELECT l.Sku, l.LotNo, l.Qty, l.ManufactureDate, l.ExpiryDate,
               ol.InboundOrderLineId, p.ProductId, p.ShelfLifeDays, lot.LotId, lot.ExpiryDate
        FROM @Lines l
        LEFT JOIN dbo.Product p
               ON p.OwnerId = @OwnerId AND p.Sku = l.Sku
        LEFT JOIN dbo.InboundOrderLine ol
               ON ol.InboundOrderId = @OrderId AND ol.ProductId = p.ProductId
        LEFT JOIN dbo.Lot lot WITH (UPDLOCK, HOLDLOCK)
               ON lot.ProductId = p.ProductId AND lot.LotNo = l.LotNo;

        -- SKU không có trong đơn
        SELECT @Msg = STRING_AGG(Sku, ', ') WITHIN GROUP (ORDER BY Sku)
        FROM (SELECT DISTINCT Sku FROM @W WHERE InboundOrderLineId IS NULL) x;

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'SKU không có trong đơn ', @InboundNo, N': ', @Msg,
                              N'. Hàng ngoài đơn phải nhận theo một đơn nhập khác.');
            THROW 51024, @Msg, 1;
        END

        -- Lô đã có nhưng hạn dùng nhập vào khác hạn đã lưu
        SELECT @Msg = STRING_AGG(CONCAT(Sku, '/', LotNo, N' (đã lưu ',
                          ISNULL(CONVERT(CHAR(10), ExistingExpiry, 103), N'không hạn'),
                          N', nhập ', CONVERT(CHAR(10), InputExpiry, 103), N')'), ', ')
        FROM @W
        WHERE ExistingLotId IS NOT NULL AND InputExpiry IS NOT NULL
          AND (ExistingExpiry IS NULL OR InputExpiry <> ExistingExpiry);

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'Hạn dùng khác với lô đã lưu: ', @Msg, N'.');
            THROW 51026, @Msg, 1;
        END

        -- Hạn dùng cuối cùng: lô cũ → hạn đã lưu; lô mới → hạn nhập vào, hoặc tự tính
        UPDATE @W
        SET ExpiryDate = CASE
                WHEN ExistingLotId IS NOT NULL THEN ExistingExpiry
                WHEN InputExpiry IS NOT NULL THEN InputExpiry
                WHEN ManufactureDate IS NOT NULL AND ShelfLifeDays IS NOT NULL
                     THEN DATEADD(DAY, ShelfLifeDays, ManufactureDate)
            END;

        -- Hàng có hạn dùng mà không xác định được hạn
        SELECT @Msg = STRING_AGG(CONCAT(Sku, '/', LotNo), ', ')
        FROM @W
        WHERE ShelfLifeDays IS NOT NULL AND ExpiryDate IS NULL;

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'Thiếu hạn dùng (nhập hạn dùng hoặc ngày sản xuất): ', @Msg, N'.');
            THROW 51027, @Msg, 1;
        END

        -- Lô đã hết hạn
        SELECT @Msg = STRING_AGG(CONCAT(Sku, '/', LotNo, N' (hạn ',
                          CONVERT(CHAR(10), ExpiryDate, 103), N')'), ', ')
        FROM @W
        WHERE ExpiryDate < @Today;

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'Không nhận hàng đã hết hạn: ', @Msg, N'.');
            THROW 51028, @Msg, 1;
        END

        /* ---------- 4. Phiếu nhận ---------- */
        SET @ReceiptNo = CONCAT('RC-', CONVERT(CHAR(8), @Now, 112), '-',
                                FORMAT(NEXT VALUE FOR dbo.seq_ReceiptNo, '000000'));

        INSERT dbo.Receipt (ReceiptNo, InboundOrderId, LocationId, ReceivedAt, ReceivedBy)
        VALUES (@ReceiptNo, @OrderId, @LocationId, @Now, @ReceivedBy);

        SET @ReceiptId = SCOPE_IDENTITY();

        /* ---------- 5. Tạo các lô mới ---------- */
        INSERT dbo.Lot (ProductId, LotNo, ManufactureDate, ExpiryDate)
        SELECT ProductId, LotNo, ManufactureDate, ExpiryDate
        FROM @W
        WHERE ExistingLotId IS NULL;

        UPDATE w
        SET LotId = lot.LotId
        FROM @W w
        JOIN dbo.Lot lot ON lot.ProductId = w.ProductId AND lot.LotNo = w.LotNo;

        /* ---------- 6. Dòng nhận: một câu INSERT, OUTPUT lấy lại Id từng dòng ---------- */
        INSERT dbo.ReceiptLine (ReceiptId, InboundOrderLineId, LotId, Qty)
        OUTPUT INSERTED.ReceiptLineId, INSERTED.LotId, INSERTED.Qty INTO @RL (ReceiptLineId, LotId, Qty)
        SELECT @ReceiptId, InboundOrderLineId, LotId, Qty
        FROM @W;

        /* ---------- 7. Số thực nhận cho MỌI dòng đơn (dòng không về = 0) ---------- */
        UPDATE ol
        SET ReceivedQty = ISNULL(r.Qty, 0)
        FROM dbo.InboundOrderLine ol
        LEFT JOIN (SELECT InboundOrderLineId, SUM(Qty) AS Qty
                   FROM @W GROUP BY InboundOrderLineId) r
               ON r.InboundOrderLineId = ol.InboundOrderLineId
        WHERE ol.InboundOrderId = @OrderId;

        /* ---------- 8. Cộng tồn ở khu nhận hàng ----------
           Dòng tồn đã có → cộng thêm; chưa có → tạo mới.
           UPDLOCK, HOLDLOCK: không để hai phiên cùng tạo một dòng tồn */
        UPDATE b
        SET OnHandQty = b.OnHandQty + w.Qty,
            UpdatedAt = @Now
        FROM dbo.InventoryBalance b WITH (UPDLOCK, HOLDLOCK)
        JOIN @W w
          ON b.OwnerId = @OwnerId AND b.ProductId = w.ProductId
         AND b.LotId = w.LotId AND b.LocationId = @LocationId;

        INSERT dbo.InventoryBalance (OwnerId, ProductId, LotId, LocationId, OnHandQty, UpdatedAt)
        SELECT @OwnerId, w.ProductId, w.LotId, @LocationId, w.Qty, @Now
        FROM @W w
        WHERE NOT EXISTS (SELECT 1
                          FROM dbo.InventoryBalance b WITH (UPDLOCK, HOLDLOCK)
                          WHERE b.OwnerId = @OwnerId AND b.ProductId = w.ProductId
                            AND b.LotId = w.LotId AND b.LocationId = @LocationId);

        /* ---------- 9. Sổ kho: mỗi dòng nhận một dòng RECEIVE ---------- */
        INSERT dbo.InventoryLedger (TxnAt, TxnType, OwnerId, ProductId, LotId, LocationId,
                                    QtyChange, RefType, RefId, RefNo, CreatedBy)
        SELECT @Now, 'RECEIVE', @OwnerId, w.ProductId, rl.LotId, @LocationId,
               rl.Qty, 'RECEIPT_LINE', rl.ReceiptLineId, @ReceiptNo, @ReceivedBy
        FROM @RL rl
        JOIN @W w ON w.LotId = rl.LotId;

        /* ---------- 10. Đơn → Received ---------- */
        UPDATE dbo.InboundOrder
        SET Status = 'Received',
            ReceivedAt = @Now
        WHERE InboundOrderId = @OrderId;

        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END
GO
