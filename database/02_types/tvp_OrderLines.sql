/* =============================================================
   Table-valued type: truyền nhiều dòng chi tiết đơn vào procedure trong 1 lần gọi.
   Dùng chung cho đơn nhập và đơn xuất.
   Ràng buộc chặn ngay khi đưa dữ liệu vào, trước khi procedure chạy:
     - không trùng số dòng, không trùng SKU trong một đơn
     - số lượng phải > 0
   ============================================================= */
USE LogisticsWMS;
GO

CREATE TYPE dbo.tvp_OrderLines AS TABLE (
    LineNumber  INT          NOT NULL PRIMARY KEY,
    Sku         VARCHAR(50)  NOT NULL UNIQUE,
    Qty         INT          NOT NULL CHECK (Qty > 0)
);
GO
