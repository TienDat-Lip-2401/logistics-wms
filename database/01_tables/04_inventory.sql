/* =============================================================
   Tồn kho: Tồn hiện tại (InventoryBalance), Sổ kho (InventoryLedger)
     - Sổ kho : mọi phát sinh nhập/xuất, CHỈ THÊM, không sửa, không xóa
                (trigger trg_InventoryLedger_ReadOnly chặn UPDATE/DELETE)
     - Tồn    : ảnh chụp hiện tại, được procedure cộng/trừ cùng lúc với ghi sổ
   Bất biến: SUM(sổ kho của một dòng tồn) = OnHandQty của dòng đó.
   Điều chuyển (TRANSFER) và kiểm kê (ADJUST): Giai đoạn 5.
   Xem docs/business-flows.md mục 1 và 6.
   ============================================================= */
USE LogisticsWMS;
GO

/* -------------------------------------------------------------
   Tồn kho hiện tại theo: Chủ hàng + Sản phẩm + Lô + Vị trí.
   Dòng tồn về 0 vẫn giữ lại (báo cáo lọc OnHandQty > 0).
   ------------------------------------------------------------- */
CREATE TABLE dbo.InventoryBalance (
    BalanceId     INT IDENTITY(1,1) NOT NULL,
    OwnerId       INT               NOT NULL,
    ProductId     INT               NOT NULL,
    LotId         INT               NOT NULL,
    LocationId    INT               NOT NULL,
    OnHandQty     INT               NOT NULL CONSTRAINT DF_InventoryBalance_OnHand    DEFAULT (0),  -- tồn thực tế
    AllocatedQty  INT               NOT NULL CONSTRAINT DF_InventoryBalance_Allocated DEFAULT (0),  -- đã giữ cho đơn xuất
    AvailableQty  AS (OnHandQty - AllocatedQty),                                                     -- khả dụng: tính ra, không lưu
    UpdatedAt     DATETIME2(0)      NOT NULL CONSTRAINT DF_InventoryBalance_UpdatedAt DEFAULT (SYSDATETIME()),

    CONSTRAINT PK_InventoryBalance          PRIMARY KEY (BalanceId),
    -- Mỗi tổ hợp chỉ một dòng tồn; thứ tự cột phục vụ tìm tồn theo chủ hàng + sản phẩm (FEFO)
    CONSTRAINT UQ_InventoryBalance_Key      UNIQUE (OwnerId, ProductId, LotId, LocationId),
    -- Khóa ngoại kép: sản phẩm thuộc đúng chủ hàng, lô thuộc đúng sản phẩm
    CONSTRAINT FK_InventoryBalance_Product  FOREIGN KEY (OwnerId, ProductId) REFERENCES dbo.Product (OwnerId, ProductId),
    CONSTRAINT FK_InventoryBalance_Lot      FOREIGN KEY (ProductId, LotId)   REFERENCES dbo.Lot (ProductId, LotId),
    CONSTRAINT FK_InventoryBalance_Location FOREIGN KEY (LocationId)         REFERENCES dbo.Location (LocationId),
    -- Bất biến 1: tồn thực tế không âm
    CONSTRAINT CK_InventoryBalance_OnHand    CHECK (OnHandQty >= 0),
    -- Bất biến 2: đã giữ không vượt tồn thực tế (khả dụng >= 0)
    CONSTRAINT CK_InventoryBalance_Allocated CHECK (AllocatedQty >= 0 AND AllocatedQty <= OnHandQty)
);
GO

/* -------------------------------------------------------------
   Sổ kho: mỗi lần tồn thực tế thay đổi ghi một dòng.
   QtyChange có dấu: + vào, - ra.
   RefType/RefId/RefNo: chứng từ gốc, ví dụ ('RECEIPT_LINE', 15, 'RC-20261203-0001').
   ------------------------------------------------------------- */
CREATE TABLE dbo.InventoryLedger (
    LedgerId    BIGINT IDENTITY(1,1) NOT NULL,
    TxnAt       DATETIME2(0)         NOT NULL CONSTRAINT DF_InventoryLedger_TxnAt DEFAULT (SYSDATETIME()),
    TxnType     VARCHAR(20)          NOT NULL,
    OwnerId     INT                  NOT NULL,
    ProductId   INT                  NOT NULL,
    LotId       INT                  NOT NULL,
    LocationId  INT                  NOT NULL,
    QtyChange   INT                  NOT NULL,
    RefType     VARCHAR(30)          NOT NULL,   -- loại chứng từ gốc: RECEIPT_LINE, PUTAWAY_LINE, ALLOCATION...
    RefId       INT                  NOT NULL,   -- Id dòng chứng từ gốc
    RefNo       VARCHAR(30)          NOT NULL,   -- số chứng từ để người đọc tra cứu
    CreatedBy   NVARCHAR(100)        NULL,

    CONSTRAINT PK_InventoryLedger          PRIMARY KEY (LedgerId),
    CONSTRAINT FK_InventoryLedger_Product  FOREIGN KEY (OwnerId, ProductId) REFERENCES dbo.Product (OwnerId, ProductId),
    CONSTRAINT FK_InventoryLedger_Lot      FOREIGN KEY (ProductId, LotId)   REFERENCES dbo.Lot (ProductId, LotId),
    CONSTRAINT FK_InventoryLedger_Location FOREIGN KEY (LocationId)         REFERENCES dbo.Location (LocationId),
    CONSTRAINT CK_InventoryLedger_TxnType  CHECK (TxnType IN ('RECEIVE', 'PUTAWAY', 'PICK', 'RETURN', 'TRANSFER', 'ADJUST')),
    CONSTRAINT CK_InventoryLedger_Qty      CHECK (QtyChange <> 0)
);
GO

/* Index sổ kho: đã đo trên ~2 triệu dòng (database/08_perf, docs/performance.md).
   Hai index đều "bao phủ" (covering): đủ cột cho báo cáo, không phải quay lại bảng gốc. */

-- Cộng sổ theo dòng tồn (đối chiếu bất biến, thẻ kho theo lô)
-- và nhập - xuất - tồn lọc theo chủ hàng (seek theo OwnerId; TxnType để phân loại nhập/xuất)
CREATE INDEX IX_InventoryLedger_Key
    ON dbo.InventoryLedger (OwnerId, ProductId, LotId, LocationId)
    INCLUDE (QtyChange, TxnAt, TxnType);
GO

-- Lọc theo thời gian: nhập - xuất - tồn mọi chủ hàng, tốc độ bán 30 ngày (rpt_ExpiringStock).
-- LocationId để suy ra kho; thiếu nó báo cáo phải quét cả bảng gốc.
CREATE INDEX IX_InventoryLedger_TxnAt
    ON dbo.InventoryLedger (TxnAt)
    INCLUDE (TxnType, OwnerId, ProductId, LocationId, QtyChange);
GO
