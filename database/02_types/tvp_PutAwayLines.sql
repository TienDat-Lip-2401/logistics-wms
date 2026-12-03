/* =============================================================
   Table-valued type: một đợt cất hàng từ khu nhận hàng lên ô kệ.
   Dùng cho sp_PutAway. Một lô chia được ra nhiều ô kệ.
     - không trùng (SKU, số lô, ô kệ đích) trong một lần gọi
     - số lượng > 0
   ============================================================= */
USE LogisticsWMS;
GO

CREATE TYPE dbo.tvp_PutAwayLines AS TABLE (
    Sku             VARCHAR(50)  NOT NULL,
    LotNo           VARCHAR(50)  NOT NULL,
    ToLocationCode  VARCHAR(30)  NOT NULL,
    Qty             INT          NOT NULL CHECK (Qty > 0),
    PRIMARY KEY (Sku, LotNo, ToLocationCode)
);
GO
