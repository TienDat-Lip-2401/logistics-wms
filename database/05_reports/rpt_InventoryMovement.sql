/* =============================================================
   Báo cáo nhập – xuất – tồn theo kỳ, theo chủ hàng – kho – SKU, kèm dòng cộng.
   Đọc từ SỔ KHO (InventoryLedger): tồn tại một thời điểm = tổng phát sinh tới thời điểm đó.

   Ví dụ:
     EXEC dbo.rpt_InventoryMovement @FromDate = '2026-11-01', @ToDate = '2026-11-30',
                                    @OwnerCode = 'ADF', @WarehouseCode = NULL;

   Cách tính (một lần đọc sổ kho, cộng có điều kiện):
     Tồn đầu     = tổng phát sinh trước @FromDate
     Nhập        = RECEIVE + RETURN trong kỳ
     Xuất        = − PICK trong kỳ
     Điều chỉnh  = ADJUST trong kỳ (kiểm kê)
     Điều chuyển = PUTAWAY + TRANSFER trong kỳ: chuyển chỗ trong cùng kho có tổng = 0,
                   chỉ khác 0 khi chuyển hàng giữa hai kho
     Tồn cuối    = Tồn đầu + Nhập − Xuất + Điều chỉnh + Điều chuyển
   Dòng "Cộng" theo chủ hàng – kho: GROUPING SETS.

   Hiệu năng (đo trên ~2 triệu dòng, xem docs/performance.md):
     - lọc thời gian dạng TxnAt < @ToExcl (không bọc hàm quanh cột) để dùng được index;
     - mọi chủ hàng: đọc IX_InventoryLedger_TxnAt (index bao phủ, hẹp hơn bảng gốc);
     - một chủ hàng: OPTION (RECOMPILE) → seek IX_InventoryLedger_Key theo OwnerId.
   Tồn đầu phải cộng toàn bộ lịch sử trước kỳ; khi dữ liệu lớn, hướng xử lý là lưu sẵn tồn cuối
   của các kỳ đã khóa sổ (sp_ClosePeriod, Giai đoạn 6) rồi chỉ cộng phát sinh sau kỳ đó.

   Mã lỗi:
     53001  Thiếu ngày hoặc từ ngày sau đến ngày
     53002  Không tìm thấy chủ hàng / kho
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.rpt_InventoryMovement
    @FromDate       DATE,
    @ToDate         DATE,
    @OwnerCode      VARCHAR(20) = NULL,   -- NULL: mọi chủ hàng
    @WarehouseCode  VARCHAR(20) = NULL    -- NULL: mọi kho
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @OwnerId INT, @WarehouseId INT, @Msg NVARCHAR(2048),
            @From   DATETIME2(0) = @FromDate,
            @ToExcl DATETIME2(0) = DATEADD(DAY, 1, @ToDate);   -- hết ngày @ToDate

    /* ---------- Kiểm tra tham số ---------- */
    IF @FromDate IS NULL OR @ToDate IS NULL OR @FromDate > @ToDate
        THROW 53001, N'Phải nhập từ ngày và đến ngày, từ ngày không được sau đến ngày.', 1;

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
    ;WITH Txn AS (
        -- Phát sinh tới hết kỳ; kho suy ra từ vị trí
        SELECT g.OwnerId, loc.WarehouseId, g.ProductId, g.TxnType, g.TxnAt, g.QtyChange
        FROM dbo.InventoryLedger g
        JOIN dbo.Location loc ON loc.LocationId = g.LocationId
        WHERE g.TxnAt < @ToExcl
          AND (@OwnerId IS NULL OR g.OwnerId = @OwnerId)
          AND (@WarehouseId IS NULL OR loc.WarehouseId = @WarehouseId)
    ),
    Movement AS (
        SELECT OwnerId, WarehouseId, ProductId,
               SUM(CASE WHEN TxnAt <  @From THEN QtyChange ELSE 0 END)                                        AS OpeningQty,
               SUM(CASE WHEN TxnAt >= @From AND TxnType IN ('RECEIVE', 'RETURN')   THEN QtyChange  ELSE 0 END) AS InQty,
               SUM(CASE WHEN TxnAt >= @From AND TxnType = 'PICK'                   THEN -QtyChange ELSE 0 END) AS OutQty,
               SUM(CASE WHEN TxnAt >= @From AND TxnType = 'ADJUST'                 THEN QtyChange  ELSE 0 END) AS AdjustQty,
               SUM(CASE WHEN TxnAt >= @From AND TxnType IN ('PUTAWAY', 'TRANSFER') THEN QtyChange  ELSE 0 END) AS TransferQty,
               SUM(QtyChange)                                                                                 AS ClosingQty
        FROM Txn
        GROUP BY OwnerId, WarehouseId, ProductId
    ),
    Shown AS (
        -- Bỏ dòng toàn số 0 (hết hàng từ trước kỳ, trong kỳ không phát sinh)
        SELECT * FROM Movement
        WHERE OpeningQty <> 0 OR InQty <> 0 OR OutQty <> 0 OR AdjustQty <> 0 OR ClosingQty <> 0
    )
    SELECT o.OwnerCode                                               AS [Chủ hàng],
           w.WarehouseCode                                           AS [Kho],
           CASE WHEN GROUPING(p.Sku) = 1 THEN N'Cộng' ELSE p.Sku END AS [SKU],
           p.ProductName                                             AS [Tên sản phẩm],
           p.Uom                                                     AS [ĐVT],
           SUM(m.OpeningQty)                                         AS [Tồn đầu],
           SUM(m.InQty)                                              AS [Nhập],
           SUM(m.OutQty)                                             AS [Xuất],
           SUM(m.AdjustQty)                                          AS [Điều chỉnh],
           SUM(m.TransferQty)                                        AS [Điều chuyển],
           SUM(m.ClosingQty)                                         AS [Tồn cuối]
    FROM Shown m
    JOIN dbo.Owner o     ON o.OwnerId = m.OwnerId
    JOIN dbo.Warehouse w ON w.WarehouseId = m.WarehouseId
    JOIN dbo.Product p   ON p.ProductId = m.ProductId
    GROUP BY GROUPING SETS (
        (o.OwnerCode, w.WarehouseCode, p.Sku, p.ProductName, p.Uom),   -- từng SKU
        (o.OwnerCode, w.WarehouseCode)                                 -- dòng cộng chủ hàng – kho
    )
    ORDER BY o.OwnerCode, w.WarehouseCode, GROUPING(p.Sku), p.Sku
    -- Biên dịch lại mỗi lần với giá trị thật của @OwnerId...: điều kiện "(@X IS NULL OR cột = @X)"
    -- được rút gọn, lọc chủ hàng thành seek trên IX_InventoryLedger_Key thay vì quét cả sổ kho.
    -- Báo cáo chạy ít, vài ms biên dịch không đáng kể.
    OPTION (RECOMPILE);
END
GO
