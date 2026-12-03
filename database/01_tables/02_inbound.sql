/* =============================================================
   Nhập hàng: Đơn nhập (đầu + chi tiết), Phiếu nhận hàng, Cất lên kệ
   Luồng: Draft → Confirmed → Received → PutAway  (Cancelled từ Draft/Confirmed)
   Xem docs/business-flows.md mục 2.
   ============================================================= */
USE LogisticsWMS;
GO

/* -------------------------------------------------------------
   Đơn nhập (đầu phiếu): chủ hàng báo sắp gửi hàng vào kho
   ------------------------------------------------------------- */
CREATE TABLE dbo.InboundOrder (
    InboundOrderId  INT IDENTITY(1,1) NOT NULL,
    InboundNo       VARCHAR(30)       NOT NULL,   -- ví dụ: IB-20261203-0001
    OwnerId         INT               NOT NULL,
    WarehouseId     INT               NOT NULL,
    ExpectedDate    DATE              NULL,       -- ngày dự kiến hàng tới
    Status          VARCHAR(20)       NOT NULL CONSTRAINT DF_InboundOrder_Status DEFAULT ('Draft'),
    Note            NVARCHAR(500)     NULL,
    CreatedAt       DATETIME2(0)      NOT NULL CONSTRAINT DF_InboundOrder_CreatedAt DEFAULT (SYSDATETIME()),
    ConfirmedAt     DATETIME2(0)      NULL,
    ReceivedAt      DATETIME2(0)      NULL,
    PutAwayAt       DATETIME2(0)      NULL,
    CancelledAt     DATETIME2(0)      NULL,
    CancelReason    NVARCHAR(500)     NULL,

    CONSTRAINT PK_InboundOrder           PRIMARY KEY (InboundOrderId),
    CONSTRAINT UQ_InboundOrder_No        UNIQUE (InboundNo),
    -- Cho phép dòng đơn kiểm tra "cùng chủ hàng với đầu phiếu"
    CONSTRAINT UQ_InboundOrder_Id_Owner  UNIQUE (InboundOrderId, OwnerId),
    CONSTRAINT FK_InboundOrder_Owner     FOREIGN KEY (OwnerId)     REFERENCES dbo.Owner (OwnerId),
    CONSTRAINT FK_InboundOrder_Warehouse FOREIGN KEY (WarehouseId) REFERENCES dbo.Warehouse (WarehouseId),
    CONSTRAINT CK_InboundOrder_Status    CHECK (Status IN ('Draft', 'Confirmed', 'Received', 'PutAway', 'Cancelled')),
    -- Đơn đã hủy phải có lý do và thời điểm hủy
    CONSTRAINT CK_InboundOrder_Cancel    CHECK (Status <> 'Cancelled'
                                                OR (CancelReason IS NOT NULL AND CancelledAt IS NOT NULL))
);
GO

-- Tra "các đơn đang chờ nhận của chủ hàng X"
CREATE INDEX IX_InboundOrder_Owner_Status ON dbo.InboundOrder (OwnerId, Status);
GO

/* -------------------------------------------------------------
   Dòng đơn nhập: mỗi sản phẩm một dòng.
   OwnerId lưu lại để khóa ngoại kép đảm bảo sản phẩm thuộc đúng chủ hàng của đơn.
   ------------------------------------------------------------- */
CREATE TABLE dbo.InboundOrderLine (
    InboundOrderLineId  INT IDENTITY(1,1) NOT NULL,
    InboundOrderId      INT               NOT NULL,
    LineNumber          INT               NOT NULL,
    OwnerId             INT               NOT NULL,
    ProductId           INT               NOT NULL,
    ExpectedQty         INT               NOT NULL,   -- số chủ hàng báo gửi
    ReceivedQty         INT               NULL,       -- tổng thực nhận; NULL = chưa nhận, 0 = hàng không về
    VarianceQty         AS (ReceivedQty - ExpectedQty) PERSISTED,  -- chênh lệch: âm = thiếu, dương = thừa

    CONSTRAINT PK_InboundOrderLine          PRIMARY KEY (InboundOrderLineId),
    CONSTRAINT FK_InboundOrderLine_Order    FOREIGN KEY (InboundOrderId, OwnerId)
                                            REFERENCES dbo.InboundOrder (InboundOrderId, OwnerId),
    CONSTRAINT FK_InboundOrderLine_Product  FOREIGN KEY (OwnerId, ProductId)
                                            REFERENCES dbo.Product (OwnerId, ProductId),
    CONSTRAINT UQ_InboundOrderLine_LineNo   UNIQUE (InboundOrderId, LineNumber),
    CONSTRAINT UQ_InboundOrderLine_Product  UNIQUE (InboundOrderId, ProductId),
    CONSTRAINT CK_InboundOrderLine_Expected CHECK (ExpectedQty > 0),
    CONSTRAINT CK_InboundOrderLine_Received CHECK (ReceivedQty IS NULL OR ReceivedQty >= 0)
);
GO

/* -------------------------------------------------------------
   Phiếu nhận hàng: thủ kho đếm hàng thực tế khi xe tới.
   Mỗi đơn chỉ nhận MỘT lần (UNIQUE InboundOrderId); hàng giao bù đi theo đơn mới.
   ------------------------------------------------------------- */
CREATE TABLE dbo.Receipt (
    ReceiptId       INT IDENTITY(1,1) NOT NULL,
    ReceiptNo       VARCHAR(30)       NOT NULL,   -- ví dụ: RC-20261203-0001
    InboundOrderId  INT               NOT NULL,
    LocationId      INT               NOT NULL,   -- vị trí RECEIVING nơi dỡ hàng (procedure kiểm tra loại)
    ReceivedAt      DATETIME2(0)      NOT NULL CONSTRAINT DF_Receipt_ReceivedAt DEFAULT (SYSDATETIME()),
    ReceivedBy      NVARCHAR(100)     NULL,

    CONSTRAINT PK_Receipt              PRIMARY KEY (ReceiptId),
    CONSTRAINT UQ_Receipt_No           UNIQUE (ReceiptNo),
    CONSTRAINT UQ_Receipt_InboundOrder UNIQUE (InboundOrderId),
    CONSTRAINT FK_Receipt_InboundOrder FOREIGN KEY (InboundOrderId) REFERENCES dbo.InboundOrder (InboundOrderId),
    CONSTRAINT FK_Receipt_Location     FOREIGN KEY (LocationId)     REFERENCES dbo.Location (LocationId)
);
GO

/* -------------------------------------------------------------
   Dòng nhận hàng: tách theo lô.
   Một dòng đơn có thể nhận thành nhiều lô (cùng sản phẩm, khác hạn dùng).
   ------------------------------------------------------------- */
CREATE TABLE dbo.ReceiptLine (
    ReceiptLineId       INT IDENTITY(1,1) NOT NULL,
    ReceiptId           INT               NOT NULL,
    InboundOrderLineId  INT               NOT NULL,
    LotId               INT               NOT NULL,   -- procedure kiểm tra lô thuộc đúng sản phẩm của dòng đơn
    Qty                 INT               NOT NULL,

    CONSTRAINT PK_ReceiptLine           PRIMARY KEY (ReceiptLineId),
    CONSTRAINT FK_ReceiptLine_Receipt   FOREIGN KEY (ReceiptId)          REFERENCES dbo.Receipt (ReceiptId),
    CONSTRAINT FK_ReceiptLine_OrderLine FOREIGN KEY (InboundOrderLineId) REFERENCES dbo.InboundOrderLine (InboundOrderLineId),
    CONSTRAINT FK_ReceiptLine_Lot       FOREIGN KEY (LotId)              REFERENCES dbo.Lot (LotId),
    CONSTRAINT UQ_ReceiptLine_Line_Lot  UNIQUE (ReceiptId, InboundOrderLineId, LotId),
    CONSTRAINT CK_ReceiptLine_Qty       CHECK (Qty > 0)
);
GO

/* -------------------------------------------------------------
   Cất lên kệ: chuyển hàng từ khu nhận hàng lên ô kệ STORAGE.
   Một dòng nhận có thể chia ra nhiều ô kệ và cất làm nhiều đợt
   (cùng lô, cùng ô ở hai đợt khác nhau là hai dòng).
   Tổng Qty đã cất của một dòng nhận không vượt ReceiptLine.Qty (procedure kiểm tra).
   ------------------------------------------------------------- */
CREATE TABLE dbo.PutAwayLine (
    PutAwayLineId  INT IDENTITY(1,1) NOT NULL,
    ReceiptLineId  INT               NOT NULL,
    ToLocationId   INT               NOT NULL,   -- ô kệ STORAGE (procedure kiểm tra loại)
    Qty            INT               NOT NULL,
    PutAwayAt      DATETIME2(0)      NOT NULL CONSTRAINT DF_PutAwayLine_PutAwayAt DEFAULT (SYSDATETIME()),
    PutAwayBy      NVARCHAR(100)     NULL,

    CONSTRAINT PK_PutAwayLine             PRIMARY KEY (PutAwayLineId),
    CONSTRAINT FK_PutAwayLine_ReceiptLine FOREIGN KEY (ReceiptLineId) REFERENCES dbo.ReceiptLine (ReceiptLineId),
    CONSTRAINT FK_PutAwayLine_Location    FOREIGN KEY (ToLocationId)  REFERENCES dbo.Location (LocationId),
    CONSTRAINT CK_PutAwayLine_Qty         CHECK (Qty > 0)
);
GO

-- Tính "đã cất bao nhiêu" cho từng dòng nhận
CREATE INDEX IX_PutAwayLine_ReceiptLine ON dbo.PutAwayLine (ReceiptLineId) INCLUDE (Qty);
GO

/* -------------------------------------------------------------
   Số thứ tự cho số đơn nhập IB-yyyyMMdd-nnnnnn.
   SEQUENCE: không trùng khi nhiều người tạo đơn cùng lúc, không cần khóa;
   có thể nhảy số khi transaction bị hủy (chấp nhận được với chứng từ kho,
   khác hóa đơn tài chính bắt buộc số liên tục).
   ------------------------------------------------------------- */
CREATE SEQUENCE dbo.seq_InboundNo AS INT START WITH 1 INCREMENT BY 1 NO CACHE;
GO

-- Số thứ tự cho số phiếu nhận RC-yyyyMMdd-nnnnnn
CREATE SEQUENCE dbo.seq_ReceiptNo AS INT START WITH 1 INCREMENT BY 1 NO CACHE;
GO
