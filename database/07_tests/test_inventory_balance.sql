/* =============================================================
   Kiểm thử bất biến tồn kho trên TOÀN BỘ dữ liệu sau các bài thử khác.
   Bất kể procedure nào chạy, các đẳng thức sau luôn phải đúng:
     1. Tồn không âm, "đã giữ" không vượt tồn.
     2. Tồn (InventoryBalance) = tổng sổ kho (InventoryLedger) theo từng lô + vị trí.
     3. "Đã giữ" = tổng các dòng phân bổ đang Active.
     4. Mỗi dòng phân bổ đã lấy có đúng một dòng sổ PICK trừ đúng số lượng.
     5. Tồn đầu + nhập − xuất ± điều chuyển nội bộ = tồn cuối (theo sản phẩm).
     6. Cất hàng chỉ đổi chỗ: tổng PUTAWAY theo lô = 0.
     7. Sổ kho chỉ được thêm, không sửa / xóa.
   ============================================================= */
USE LogisticsWMS;
GO
SET NOCOUNT ON;
EXEC test.SetSuite N'Bất biến tồn kho';

DECLARE @v NVARCHAR(4000), @n INT, @err INT, @msg NVARCHAR(2048), @Cut BIGINT;

/* ---------- 0. Có dữ liệu để kiểm tra ---------- */
SET @v = CONCAT((SELECT COUNT(DISTINCT TxnType) FROM dbo.InventoryLedger
                 WHERE TxnType IN ('RECEIVE', 'PUTAWAY', 'PICK')), '|',
                CASE WHEN (SELECT COUNT(*) FROM dbo.InventoryBalance) > 0 THEN 'co-ton' ELSE 'rong' END);
EXEC test.AssertEquals N'Dữ liệu: có đủ giao dịch nhận, cất, lấy và có tồn', N'3|co-ton', @v;

/* ---------- 1. Không âm, không giữ vượt tồn ---------- */
SET @n = (SELECT COUNT(*) FROM dbo.InventoryBalance
          WHERE OnHandQty < 0 OR AllocatedQty < 0 OR AllocatedQty > OnHandQty);
EXEC test.AssertEquals N'Không dòng tồn nào âm hoặc giữ vượt tồn', N'0', @n;

/* ---------- 2. Tồn = tổng sổ kho ---------- */
SET @n = (
    SELECT COUNT(*)
    FROM dbo.InventoryBalance b
    FULL JOIN (SELECT OwnerId, ProductId, LotId, LocationId, SUM(QtyChange) AS Qty
               FROM dbo.InventoryLedger
               GROUP BY OwnerId, ProductId, LotId, LocationId) l
      ON  l.OwnerId = b.OwnerId AND l.ProductId = b.ProductId
      AND l.LotId = b.LotId AND l.LocationId = b.LocationId
    WHERE ISNULL(b.OnHandQty, 0) <> ISNULL(l.Qty, 0)
);
EXEC test.AssertEquals N'Tồn mỗi lô + vị trí = tổng sổ kho (kể cả khóa chỉ có ở một bên)', N'0', @n;

/* ---------- 3. Đã giữ = tổng phân bổ Active ---------- */
SET @n = (
    SELECT COUNT(*)
    FROM dbo.InventoryBalance b
    FULL JOIN (SELECT a.LotId, a.LocationId, ol.OwnerId, SUM(a.Qty) AS Qty
               FROM dbo.Allocation a
               JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = a.OutboundOrderLineId
               WHERE a.Status = 'Active'
               GROUP BY a.LotId, a.LocationId, ol.OwnerId) a
      ON a.OwnerId = b.OwnerId AND a.LotId = b.LotId AND a.LocationId = b.LocationId
    WHERE ISNULL(b.AllocatedQty, 0) <> ISNULL(a.Qty, 0)
);
EXEC test.AssertEquals N'"Đã giữ" trên tồn = tổng phân bổ đang Active', N'0', @n;

/* ---------- 4. Phân bổ đã lấy ↔ sổ PICK ---------- */
SET @n = (
    SELECT COUNT(*)
    FROM dbo.Allocation a
    FULL JOIN (SELECT * FROM dbo.InventoryLedger WHERE TxnType = 'PICK') l
      ON l.RefType = 'ALLOCATION' AND l.RefId = a.AllocationId
    WHERE (a.Status = 'Picked' OR l.LedgerId IS NOT NULL)
      AND (a.AllocationId IS NULL OR l.LedgerId IS NULL OR a.Status <> 'Picked'
           OR l.QtyChange <> -a.Qty OR l.LotId <> a.LotId OR l.LocationId <> a.LocationId)
);
EXEC test.AssertEquals N'Mỗi phân bổ đã lấy có đúng một dòng sổ PICK khớp lô, vị trí, số lượng', N'0', @n;

/* ---------- 5. Tồn đầu + nhập − xuất ± nội bộ = tồn cuối ----------
   Mốc kỳ: giữa sổ kho (theo LedgerId) để tồn đầu kỳ khác 0. Báo cáo thật dùng mốc ngày. */
SET @Cut = (SELECT (MIN(LedgerId) + MAX(LedgerId)) / 2 FROM dbo.InventoryLedger);

WITH Movement AS (
    SELECT OwnerId, ProductId,
           SUM(CASE WHEN LedgerId <= @Cut THEN QtyChange ELSE 0 END)                                   AS Opening,
           SUM(CASE WHEN LedgerId >  @Cut AND TxnType IN ('RECEIVE', 'RETURN') THEN QtyChange ELSE 0 END) AS QtyIn,
           SUM(CASE WHEN LedgerId >  @Cut AND TxnType = 'PICK'                 THEN -QtyChange ELSE 0 END) AS QtyOut,
           SUM(CASE WHEN LedgerId >  @Cut AND TxnType IN ('PUTAWAY', 'TRANSFER') THEN QtyChange ELSE 0 END) AS Internal,
           SUM(CASE WHEN LedgerId >  @Cut AND TxnType = 'ADJUST'               THEN QtyChange ELSE 0 END) AS Adjust
    FROM dbo.InventoryLedger
    GROUP BY OwnerId, ProductId
),
Closing AS (
    SELECT OwnerId, ProductId, SUM(OnHandQty) AS Qty
    FROM dbo.InventoryBalance
    GROUP BY OwnerId, ProductId
)
SELECT @n = COUNT(*)
FROM Movement m
FULL JOIN Closing c ON c.OwnerId = m.OwnerId AND c.ProductId = m.ProductId
WHERE ISNULL(m.Opening + m.QtyIn - m.QtyOut + m.Internal + m.Adjust, 0) <> ISNULL(c.Qty, 0);
EXEC test.AssertEquals N'Tồn đầu + nhập − xuất ± nội bộ = tồn cuối (mọi sản phẩm)', N'0', @n;

/* ---------- 6. Cất hàng chỉ đổi chỗ ---------- */
SET @n = (SELECT COUNT(*) FROM (SELECT LotId FROM dbo.InventoryLedger WHERE TxnType = 'PUTAWAY'
                                GROUP BY LotId HAVING SUM(QtyChange) <> 0) x);
EXEC test.AssertEquals N'Tổng sổ PUTAWAY theo lô = 0 (cất hàng không làm đổi tổng tồn)', N'0', @n;

/* ---------- 7. Sổ kho chỉ thêm ---------- */
SET @err = NULL;
BEGIN TRY UPDATE TOP (1) dbo.InventoryLedger SET QtyChange = QtyChange + 1; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Sổ kho: chặn sửa dòng đã ghi', 50100, @err, @msg;

SET @err = NULL;
BEGIN TRY DELETE TOP (1) FROM dbo.InventoryLedger; END TRY
BEGIN CATCH SELECT @err = ERROR_NUMBER(), @msg = ERROR_MESSAGE(); END CATCH
EXEC test.AssertError N'Sổ kho: chặn xóa dòng đã ghi', 50100, @err, @msg;
GO
