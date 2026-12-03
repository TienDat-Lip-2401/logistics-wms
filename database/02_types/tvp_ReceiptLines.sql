/* =============================================================
   Table-valued type: dữ liệu nhận hàng thực tế, mỗi dòng là một lô của một SKU.
   Dùng cho sp_ReceiveGoods.
     - không trùng (SKU, số lô) trong một lần nhận
     - số lượng > 0; hạn dùng phải sau ngày sản xuất
   ============================================================= */
USE LogisticsWMS;
GO

CREATE TYPE dbo.tvp_ReceiptLines AS TABLE (
    Sku              VARCHAR(50)  NOT NULL,
    LotNo            VARCHAR(50)  NOT NULL,
    ManufactureDate  DATE         NULL,
    ExpiryDate       DATE         NULL,     -- để trống: lấy theo lô cũ hoặc tự tính từ ngày SX
    Qty              INT          NOT NULL CHECK (Qty > 0),
    PRIMARY KEY (Sku, LotNo),
    CHECK (ExpiryDate IS NULL OR ManufactureDate IS NULL OR ExpiryDate > ManufactureDate)
);
GO
