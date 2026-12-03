/* =============================================================
   Cất hàng: chuyển hàng từ khu nhận hàng (RECEIVING) lên ô kệ (STORAGE).
   Cho phép cất nhiều đợt; một lô chia được ra nhiều ô kệ.
   Đơn nhập: Received → PutAway khi mọi dòng nhận đã cất hết.
   Tất cả trong MỘT transaction: dòng cất, trừ tồn RECEIVING, cộng tồn ô kệ,
   ghi 2 dòng sổ kho PUTAWAY (−/+) cho mỗi dòng cất.

   Ví dụ:
     DECLARE @P dbo.tvp_PutAwayLines, @Done BIT;
     INSERT @P (Sku, LotNo, ToLocationCode, Qty) VALUES
         ('SUA-180ML', 'L240115', 'A-01-01', 40),
         ('SUA-180ML', 'L240115', 'A-01-02', 20);
     EXEC dbo.sp_PutAway @InboundNo = 'IB-20261203-000001', @PutAwayBy = N'Lái xe nâng Nam',
                         @Lines = @P, @IsCompleted = @Done OUTPUT;

   Mã lỗi:
     51031  Không tìm thấy đơn nhập
     51032  Đơn không ở trạng thái Received (đã cất hết, hoặc chưa nhận hàng)
     51033  Không có dòng nào
     51034  Ô kệ không phải STORAGE đang hoạt động của kho của đơn (liệt kê)
     51035  SKU/lô không có trong phiếu nhận của đơn (liệt kê)
     51036  Cất vượt số còn lại chưa cất (liệt kê)
     51037  Tồn ở khu nhận hàng không khớp phiếu nhận (dữ liệu bất thường)
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.sp_PutAway
    @InboundNo    VARCHAR(30),
    @PutAwayBy    NVARCHAR(100)  = NULL,
    @Lines        dbo.tvp_PutAwayLines READONLY,
    @IsCompleted  BIT            = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @OrderId INT, @OwnerId INT, @WarehouseId INT, @Status VARCHAR(20),
            @ReceiptId INT, @ReceiptNo VARCHAR(30), @FromLocationId INT,
            @Msg NVARCHAR(2048), @Now DATETIME2(0) = SYSDATETIME();

    SET @IsCompleted = 0;

    -- Bảng làm việc: mỗi dòng cất sau khi tra ra dòng nhận, lô, ô kệ đích
    DECLARE @W TABLE (
        Sku             VARCHAR(50) NOT NULL,
        LotNo           VARCHAR(50) NOT NULL,
        ToLocationCode  VARCHAR(30) NOT NULL,
        Qty             INT         NOT NULL,
        ProductId       INT         NULL,
        LotId           INT         NULL,
        ReceiptLineId   INT         NULL,
        ToLocationId    INT         NULL,
        PRIMARY KEY (Sku, LotNo, ToLocationCode)
    );

    -- Id các dòng cất vừa tạo (lấy bằng OUTPUT) để ghi sổ kho
    DECLARE @PL TABLE (PutAwayLineId INT NOT NULL, ReceiptLineId INT NOT NULL,
                       ToLocationId INT NOT NULL, Qty INT NOT NULL);

    BEGIN TRY
        BEGIN TRAN;

        /* ---------- 1. Khóa đơn, kiểm tra trạng thái ----------
           UPDLOCK: hai người cùng cất hàng của một đơn thì người sau chờ,
           rồi tính "số còn lại" trên dữ liệu đã cập nhật → không cất vượt */
        SELECT @OrderId = InboundOrderId, @OwnerId = OwnerId,
               @WarehouseId = WarehouseId, @Status = Status
        FROM dbo.InboundOrder WITH (UPDLOCK, ROWLOCK)
        WHERE InboundNo = @InboundNo;

        IF @OrderId IS NULL
        BEGIN
            SET @Msg = CONCAT(N'Không tìm thấy đơn nhập ', @InboundNo, N'.');
            THROW 51031, @Msg, 1;
        END

        IF @Status <> 'Received'
        BEGIN
            SET @Msg = CASE WHEN @Status = 'PutAway'
                            THEN CONCAT(N'Đơn ', @InboundNo, N' đã cất hết lên kệ.')
                            ELSE CONCAT(N'Đơn ', @InboundNo, N' đang ở trạng thái ', @Status,
                                        N', chỉ cất hàng cho đơn đã nhận hàng (Received).')
                       END;
            THROW 51032, @Msg, 1;
        END

        IF NOT EXISTS (SELECT 1 FROM @Lines)
            THROW 51033, N'Không có dòng nào để cất.', 1;

        SELECT @ReceiptId = ReceiptId, @ReceiptNo = ReceiptNo, @FromLocationId = LocationId
        FROM dbo.Receipt
        WHERE InboundOrderId = @OrderId;

        /* ---------- 2. Tra dòng nhận, lô, ô kệ đích ---------- */
        INSERT @W (Sku, LotNo, ToLocationCode, Qty, ProductId, LotId, ReceiptLineId, ToLocationId)
        SELECT l.Sku, l.LotNo, l.ToLocationCode, l.Qty,
               p.ProductId, lot.LotId, rl.ReceiptLineId, loc.LocationId
        FROM @Lines l
        LEFT JOIN dbo.Product p
               ON p.OwnerId = @OwnerId AND p.Sku = l.Sku
        LEFT JOIN dbo.Lot lot
               ON lot.ProductId = p.ProductId AND lot.LotNo = l.LotNo
        LEFT JOIN dbo.ReceiptLine rl
               ON rl.ReceiptId = @ReceiptId AND rl.LotId = lot.LotId
        LEFT JOIN dbo.Location loc
               ON loc.WarehouseId = @WarehouseId AND loc.LocationCode = l.ToLocationCode
              AND loc.LocationType = 'STORAGE' AND loc.IsActive = 1;

        -- Ô kệ không hợp lệ
        SELECT @Msg = STRING_AGG(ToLocationCode, ', ') WITHIN GROUP (ORDER BY ToLocationCode)
        FROM (SELECT DISTINCT ToLocationCode FROM @W WHERE ToLocationId IS NULL) x;

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'Không phải ô kệ (STORAGE) đang hoạt động thuộc kho của đơn: ', @Msg, N'.');
            THROW 51034, @Msg, 1;
        END

        -- SKU / lô không có trong phiếu nhận
        SELECT @Msg = STRING_AGG(CONCAT(Sku, '/', LotNo), ', ') WITHIN GROUP (ORDER BY Sku, LotNo)
        FROM (SELECT DISTINCT Sku, LotNo FROM @W WHERE ReceiptLineId IS NULL) x;

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'Không có trong phiếu nhận của đơn ', @InboundNo, N': ', @Msg, N'.');
            THROW 51035, @Msg, 1;
        END

        -- Cất vượt số còn lại (= đã nhận − đã cất ở các đợt trước)
        SELECT @Msg = STRING_AGG(CONCAT(c.Sku, '/', c.LotNo, N': còn ', c.Remaining, N', cất ', c.PutQty), ', ')
        FROM (
            SELECT w.Sku, w.LotNo, SUM(w.Qty) AS PutQty,
                   rl.Qty - ISNULL((SELECT SUM(pal.Qty) FROM dbo.PutAwayLine pal
                                    WHERE pal.ReceiptLineId = rl.ReceiptLineId), 0) AS Remaining
            FROM @W w
            JOIN dbo.ReceiptLine rl ON rl.ReceiptLineId = w.ReceiptLineId
            GROUP BY w.Sku, w.LotNo, rl.ReceiptLineId, rl.Qty
        ) c
        WHERE c.PutQty > c.Remaining;

        IF @Msg IS NOT NULL
        BEGIN
            SET @Msg = CONCAT(N'Cất vượt số còn lại chưa cất: ', @Msg, N'.');
            THROW 51036, @Msg, 1;
        END

        /* ---------- 3. Dòng cất: một câu INSERT, OUTPUT lấy lại Id ---------- */
        INSERT dbo.PutAwayLine (ReceiptLineId, ToLocationId, Qty, PutAwayAt, PutAwayBy)
        OUTPUT INSERTED.PutAwayLineId, INSERTED.ReceiptLineId, INSERTED.ToLocationId, INSERTED.Qty
          INTO @PL (PutAwayLineId, ReceiptLineId, ToLocationId, Qty)
        SELECT ReceiptLineId, ToLocationId, Qty, @Now, @PutAwayBy
        FROM @W;

        /* ---------- 4. Trừ tồn ở khu nhận hàng (gộp theo lô) ---------- */
        UPDATE b
        SET OnHandQty = b.OnHandQty - s.Qty,
            UpdatedAt = @Now
        FROM dbo.InventoryBalance b WITH (UPDLOCK, HOLDLOCK)
        JOIN (SELECT ProductId, LotId, SUM(Qty) AS Qty FROM @W GROUP BY ProductId, LotId) s
          ON b.OwnerId = @OwnerId AND b.ProductId = s.ProductId
         AND b.LotId = s.LotId AND b.LocationId = @FromLocationId;

        -- Mỗi lô phải có đúng một dòng tồn ở khu nhận hàng; thiếu là dữ liệu bất thường
        IF @@ROWCOUNT <> (SELECT COUNT(DISTINCT LotId) FROM @W)
            THROW 51037, N'Tồn ở khu nhận hàng không khớp phiếu nhận. Kiểm tra lại dữ liệu tồn kho.', 1;

        /* ---------- 5. Cộng tồn ở ô kệ: có dòng thì cộng, chưa có thì tạo ---------- */
        UPDATE b
        SET OnHandQty = b.OnHandQty + w.Qty,
            UpdatedAt = @Now
        FROM dbo.InventoryBalance b WITH (UPDLOCK, HOLDLOCK)
        JOIN @W w
          ON b.OwnerId = @OwnerId AND b.ProductId = w.ProductId
         AND b.LotId = w.LotId AND b.LocationId = w.ToLocationId;

        INSERT dbo.InventoryBalance (OwnerId, ProductId, LotId, LocationId, OnHandQty, UpdatedAt)
        SELECT @OwnerId, w.ProductId, w.LotId, w.ToLocationId, w.Qty, @Now
        FROM @W w
        WHERE NOT EXISTS (SELECT 1
                          FROM dbo.InventoryBalance b WITH (UPDLOCK, HOLDLOCK)
                          WHERE b.OwnerId = @OwnerId AND b.ProductId = w.ProductId
                            AND b.LotId = w.LotId AND b.LocationId = w.ToLocationId);

        /* ---------- 6. Sổ kho: mỗi dòng cất 2 dòng PUTAWAY (− RECEIVING, + ô kệ) ---------- */
        INSERT dbo.InventoryLedger (TxnAt, TxnType, OwnerId, ProductId, LotId, LocationId,
                                    QtyChange, RefType, RefId, RefNo, CreatedBy)
        SELECT @Now, 'PUTAWAY', @OwnerId, w.ProductId, w.LotId, m.LocationId,
               m.QtyChange, 'PUTAWAY_LINE', pl.PutAwayLineId, @ReceiptNo, @PutAwayBy
        FROM @PL pl
        JOIN @W w ON w.ReceiptLineId = pl.ReceiptLineId AND w.ToLocationId = pl.ToLocationId
        CROSS APPLY (VALUES (@FromLocationId, -pl.Qty),
                            (pl.ToLocationId,  pl.Qty)) m (LocationId, QtyChange);

        /* ---------- 7. Đã cất hết mọi dòng nhận → đơn PutAway ---------- */
        IF NOT EXISTS (
            SELECT 1
            FROM dbo.ReceiptLine rl
            WHERE rl.ReceiptId = @ReceiptId
              AND rl.Qty > ISNULL((SELECT SUM(pal.Qty) FROM dbo.PutAwayLine pal
                                   WHERE pal.ReceiptLineId = rl.ReceiptLineId), 0))
        BEGIN
            UPDATE dbo.InboundOrder
            SET Status = 'PutAway',
                PutAwayAt = @Now
            WHERE InboundOrderId = @OrderId;

            SET @IsCompleted = 1;
        END

        COMMIT;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END
GO
