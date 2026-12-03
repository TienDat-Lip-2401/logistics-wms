/* =============================================================
   Xuất hàng: Đơn xuất (đầu + chi tiết), Phân bổ tồn kho (FEFO)
   Luồng: Draft → Allocated → Picked → Shipped  (Cancelled từ Draft/Allocated)
   Lấy hàng = xác nhận các dòng phân bổ (lấy đúng lô, vị trí, số lượng đã giữ),
   nên không có bảng phiếu lấy hàng riêng.
   Xem docs/business-flows.md mục 3.
   ============================================================= */
USE LogisticsWMS;
GO

/* -------------------------------------------------------------
   Đơn xuất (đầu phiếu): chủ hàng yêu cầu giao hàng cho người nhận
   ------------------------------------------------------------- */
CREATE TABLE dbo.OutboundOrder (
    OutboundOrderId  INT IDENTITY(1,1) NOT NULL,
    OutboundNo       VARCHAR(30)       NOT NULL,   -- ví dụ: OB-20261203-0001
    OwnerId          INT               NOT NULL,
    WarehouseId      INT               NOT NULL,
    -- Người nhận lưu trên đơn: giữ đúng địa chỉ tại thời điểm giao
    ReceiverName     NVARCHAR(200)     NOT NULL,
    ReceiverPhone    VARCHAR(20)       NOT NULL,
    DeliveryAddress  NVARCHAR(500)     NOT NULL,
    RequiredDate     DATE              NULL,       -- ngày cần giao
    CodAmount        DECIMAL(18,2)     NOT NULL CONSTRAINT DF_OutboundOrder_Cod    DEFAULT (0),  -- tiền thu hộ
    Status           VARCHAR(20)       NOT NULL CONSTRAINT DF_OutboundOrder_Status DEFAULT ('Draft'),
    Note             NVARCHAR(500)     NULL,
    CreatedAt        DATETIME2(0)      NOT NULL CONSTRAINT DF_OutboundOrder_CreatedAt DEFAULT (SYSDATETIME()),
    AllocatedAt      DATETIME2(0)      NULL,
    PickedAt         DATETIME2(0)      NULL,
    ShippedAt        DATETIME2(0)      NULL,
    CancelledAt      DATETIME2(0)      NULL,
    CancelReason     NVARCHAR(500)     NULL,

    CONSTRAINT PK_OutboundOrder           PRIMARY KEY (OutboundOrderId),
    CONSTRAINT UQ_OutboundOrder_No        UNIQUE (OutboundNo),
    -- Cho phép dòng đơn kiểm tra "cùng chủ hàng với đầu phiếu"
    CONSTRAINT UQ_OutboundOrder_Id_Owner  UNIQUE (OutboundOrderId, OwnerId),
    CONSTRAINT FK_OutboundOrder_Owner     FOREIGN KEY (OwnerId)     REFERENCES dbo.Owner (OwnerId),
    CONSTRAINT FK_OutboundOrder_Warehouse FOREIGN KEY (WarehouseId) REFERENCES dbo.Warehouse (WarehouseId),
    CONSTRAINT CK_OutboundOrder_Cod       CHECK (CodAmount >= 0),
    CONSTRAINT CK_OutboundOrder_Status    CHECK (Status IN ('Draft', 'Allocated', 'Picked', 'Shipped', 'Cancelled')),
    -- Đơn đã hủy phải có lý do và thời điểm hủy
    CONSTRAINT CK_OutboundOrder_Cancel    CHECK (Status <> 'Cancelled'
                                                 OR (CancelReason IS NOT NULL AND CancelledAt IS NOT NULL))
);
GO

-- Tra "các đơn chờ phân bổ / chờ lấy hàng của chủ hàng X"
CREATE INDEX IX_OutboundOrder_Owner_Status ON dbo.OutboundOrder (OwnerId, Status);
GO

/* -------------------------------------------------------------
   Dòng đơn xuất: mỗi sản phẩm một dòng.
   OwnerId lưu lại để khóa ngoại kép đảm bảo sản phẩm thuộc đúng chủ hàng của đơn.
   ------------------------------------------------------------- */
CREATE TABLE dbo.OutboundOrderLine (
    OutboundOrderLineId  INT IDENTITY(1,1) NOT NULL,
    OutboundOrderId      INT               NOT NULL,
    LineNumber           INT               NOT NULL,
    OwnerId              INT               NOT NULL,
    ProductId            INT               NOT NULL,
    OrderedQty           INT               NOT NULL,

    CONSTRAINT PK_OutboundOrderLine          PRIMARY KEY (OutboundOrderLineId),
    CONSTRAINT FK_OutboundOrderLine_Order    FOREIGN KEY (OutboundOrderId, OwnerId)
                                             REFERENCES dbo.OutboundOrder (OutboundOrderId, OwnerId),
    CONSTRAINT FK_OutboundOrderLine_Product  FOREIGN KEY (OwnerId, ProductId)
                                             REFERENCES dbo.Product (OwnerId, ProductId),
    CONSTRAINT UQ_OutboundOrderLine_LineNo   UNIQUE (OutboundOrderId, LineNumber),
    CONSTRAINT UQ_OutboundOrderLine_Product  UNIQUE (OutboundOrderId, ProductId),
    CONSTRAINT CK_OutboundOrderLine_Qty      CHECK (OrderedQty > 0)
);
GO

/* -------------------------------------------------------------
   Phân bổ: giữ hàng cho dòng đơn theo FEFO (lô nào, ô kệ nào, bao nhiêu).
   Một dòng đơn có thể được phân bổ từ nhiều lô, nhiều vị trí.
     Active  : đang giữ — làm giảm số khả dụng
     Picked  : đã lấy khỏi kệ (sp_ConfirmPick)
     Released: đã nhả do hủy đơn (giữ dòng để còn lịch sử)
   Bất biến: InventoryBalance.AllocatedQty = SUM(Qty) các dòng Active.
   ------------------------------------------------------------- */
CREATE TABLE dbo.Allocation (
    AllocationId         INT IDENTITY(1,1) NOT NULL,
    OutboundOrderLineId  INT               NOT NULL,
    LotId                INT               NOT NULL,   -- procedure kiểm tra lô thuộc đúng sản phẩm của dòng đơn
    LocationId           INT               NOT NULL,   -- ô kệ STORAGE (procedure kiểm tra loại)
    Qty                  INT               NOT NULL,
    Status               VARCHAR(20)       NOT NULL CONSTRAINT DF_Allocation_Status DEFAULT ('Active'),
    AllocatedAt          DATETIME2(0)      NOT NULL CONSTRAINT DF_Allocation_AllocatedAt DEFAULT (SYSDATETIME()),
    PickedAt             DATETIME2(0)      NULL,
    PickedBy             NVARCHAR(100)     NULL,
    ReleasedAt           DATETIME2(0)      NULL,

    CONSTRAINT PK_Allocation             PRIMARY KEY (AllocationId),
    CONSTRAINT FK_Allocation_OrderLine   FOREIGN KEY (OutboundOrderLineId) REFERENCES dbo.OutboundOrderLine (OutboundOrderLineId),
    CONSTRAINT FK_Allocation_Lot         FOREIGN KEY (LotId)               REFERENCES dbo.Lot (LotId),
    CONSTRAINT FK_Allocation_Location    FOREIGN KEY (LocationId)          REFERENCES dbo.Location (LocationId),
    CONSTRAINT CK_Allocation_Qty         CHECK (Qty > 0),
    CONSTRAINT CK_Allocation_Status      CHECK (Status IN ('Active', 'Picked', 'Released'))
);
GO

-- Các dòng phân bổ của một dòng đơn (xác nhận lấy hàng, hủy đơn)
CREATE INDEX IX_Allocation_OrderLine ON dbo.Allocation (OutboundOrderLineId);
GO

-- Tính "đang giữ bao nhiêu" theo lô + vị trí: chỉ đánh index các dòng đang giữ
CREATE INDEX IX_Allocation_Active_Lot_Location
    ON dbo.Allocation (LotId, LocationId)
    INCLUDE (Qty)
    WHERE Status = 'Active';
GO

-- Số thứ tự cho số đơn xuất OB-yyyyMMdd-nnnnnn (xem giải thích ở seq_InboundNo)
CREATE SEQUENCE dbo.seq_OutboundNo AS INT START WITH 1 INCREMENT BY 1 NO CACHE;
GO
