/* =============================================================
   Danh mục: Chủ hàng, Sản phẩm (SKU), Kho, Khu vực, Vị trí kệ, Lô hàng
   (Xe, Tài xế nằm ở 05_transport.sql — Giai đoạn 4)
   ============================================================= */
USE LogisticsWMS;
GO

/* -------------------------------------------------------------
   Chủ hàng: khách hàng gửi hàng vào kho (3PL lưu kho hộ nhiều chủ hàng)
   ------------------------------------------------------------- */
CREATE TABLE dbo.Owner (
    OwnerId     INT IDENTITY(1,1) NOT NULL,
    OwnerCode   VARCHAR(20)       NOT NULL,
    OwnerName   NVARCHAR(200)     NOT NULL,
    TaxCode     VARCHAR(20)       NULL,
    Phone       VARCHAR(20)       NULL,
    Address     NVARCHAR(300)     NULL,
    IsActive    BIT               NOT NULL CONSTRAINT DF_Owner_IsActive  DEFAULT (1),
    CreatedAt   DATETIME2(0)      NOT NULL CONSTRAINT DF_Owner_CreatedAt DEFAULT (SYSDATETIME()),

    CONSTRAINT PK_Owner           PRIMARY KEY (OwnerId),
    CONSTRAINT UQ_Owner_OwnerCode UNIQUE (OwnerCode)
);
GO

/* -------------------------------------------------------------
   Sản phẩm: mỗi SKU thuộc đúng 1 chủ hàng.
   Hai chủ hàng khác nhau được phép trùng mã SKU.
   ------------------------------------------------------------- */
CREATE TABLE dbo.Product (
    ProductId      INT IDENTITY(1,1) NOT NULL,
    OwnerId        INT               NOT NULL,
    Sku            VARCHAR(50)       NOT NULL,
    ProductName    NVARCHAR(200)     NOT NULL,
    Uom            NVARCHAR(20)      NOT NULL,   -- đơn vị tính nhỏ nhất: cái, hộp, thùng...
    ShelfLifeDays  INT               NULL,       -- NULL: hàng không có hạn dùng
    WeightKg       DECIMAL(10,3)     NULL,
    IsActive       BIT               NOT NULL CONSTRAINT DF_Product_IsActive  DEFAULT (1),
    CreatedAt      DATETIME2(0)      NOT NULL CONSTRAINT DF_Product_CreatedAt DEFAULT (SYSDATETIME()),

    CONSTRAINT PK_Product              PRIMARY KEY (ProductId),
    CONSTRAINT FK_Product_Owner        FOREIGN KEY (OwnerId) REFERENCES dbo.Owner (OwnerId),
    CONSTRAINT UQ_Product_Owner_Sku    UNIQUE (OwnerId, Sku),
    -- Cho phép chứng từ kiểm tra "sản phẩm phải thuộc đúng chủ hàng của đơn"
    CONSTRAINT UQ_Product_Owner_Product UNIQUE (OwnerId, ProductId),
    CONSTRAINT CK_Product_ShelfLife    CHECK (ShelfLifeDays IS NULL OR ShelfLifeDays > 0),
    CONSTRAINT CK_Product_Weight       CHECK (WeightKg IS NULL OR WeightKg > 0)
);
GO

/* -------------------------------------------------------------
   Kho
   ------------------------------------------------------------- */
CREATE TABLE dbo.Warehouse (
    WarehouseId    INT IDENTITY(1,1) NOT NULL,
    WarehouseCode  VARCHAR(20)       NOT NULL,
    WarehouseName  NVARCHAR(200)     NOT NULL,
    Address        NVARCHAR(300)     NULL,
    IsActive       BIT               NOT NULL CONSTRAINT DF_Warehouse_IsActive  DEFAULT (1),
    CreatedAt      DATETIME2(0)      NOT NULL CONSTRAINT DF_Warehouse_CreatedAt DEFAULT (SYSDATETIME()),

    CONSTRAINT PK_Warehouse      PRIMARY KEY (WarehouseId),
    CONSTRAINT UQ_Warehouse_Code UNIQUE (WarehouseCode)
);
GO

/* -------------------------------------------------------------
   Khu vực trong kho (khu thường, khu lạnh, khu nhận hàng...)
   ------------------------------------------------------------- */
CREATE TABLE dbo.Zone (
    ZoneId       INT IDENTITY(1,1) NOT NULL,
    WarehouseId  INT               NOT NULL,
    ZoneCode     VARCHAR(20)       NOT NULL,
    ZoneName     NVARCHAR(100)     NOT NULL,
    IsActive     BIT               NOT NULL CONSTRAINT DF_Zone_IsActive  DEFAULT (1),
    CreatedAt    DATETIME2(0)      NOT NULL CONSTRAINT DF_Zone_CreatedAt DEFAULT (SYSDATETIME()),

    CONSTRAINT PK_Zone                PRIMARY KEY (ZoneId),
    CONSTRAINT FK_Zone_Warehouse      FOREIGN KEY (WarehouseId) REFERENCES dbo.Warehouse (WarehouseId),
    CONSTRAINT UQ_Zone_Warehouse_Code UNIQUE (WarehouseId, ZoneCode),
    -- Cho phép Location kiểm tra "khu vực phải thuộc đúng kho"
    CONSTRAINT UQ_Zone_Warehouse_Zone UNIQUE (WarehouseId, ZoneId)
);
GO

/* -------------------------------------------------------------
   Vị trí (ô kệ). Tồn kho luôn nằm ở một vị trí.
     RECEIVING: khu nhận hàng — hàng chờ cất, KHÔNG được phân bổ xuất
     STORAGE  : ô kệ lưu trữ  — chỉ hàng ở đây mới được phân bổ FEFO
   ------------------------------------------------------------- */
CREATE TABLE dbo.Location (
    LocationId    INT IDENTITY(1,1) NOT NULL,
    WarehouseId   INT               NOT NULL,
    ZoneId        INT               NOT NULL,
    LocationCode  VARCHAR(30)       NOT NULL,   -- ví dụ: A-01-02 (dãy - kệ - tầng)
    LocationType  VARCHAR(20)       NOT NULL,
    IsActive      BIT               NOT NULL CONSTRAINT DF_Location_IsActive  DEFAULT (1),
    CreatedAt     DATETIME2(0)      NOT NULL CONSTRAINT DF_Location_CreatedAt DEFAULT (SYSDATETIME()),

    CONSTRAINT PK_Location                PRIMARY KEY (LocationId),
    CONSTRAINT FK_Location_Warehouse      FOREIGN KEY (WarehouseId) REFERENCES dbo.Warehouse (WarehouseId),
    -- Khóa ngoại kép: ZoneId phải thuộc chính WarehouseId của vị trí
    CONSTRAINT FK_Location_Zone           FOREIGN KEY (WarehouseId, ZoneId)
                                          REFERENCES dbo.Zone (WarehouseId, ZoneId),
    CONSTRAINT UQ_Location_Warehouse_Code UNIQUE (WarehouseId, LocationCode),
    CONSTRAINT CK_Location_Type           CHECK (LocationType IN ('RECEIVING', 'STORAGE'))
);
GO

/* -------------------------------------------------------------
   Lô hàng: một đợt sản xuất của một sản phẩm.
   Hạn dùng là thuộc tính của lô (cùng lô = cùng hạn dùng).
   Chủ hàng của lô suy ra từ Product nên không lưu lại.
   ------------------------------------------------------------- */
CREATE TABLE dbo.Lot (
    LotId            INT IDENTITY(1,1) NOT NULL,
    ProductId        INT               NOT NULL,
    LotNo            VARCHAR(50)       NOT NULL,
    ManufactureDate  DATE              NULL,
    ExpiryDate       DATE              NULL,      -- NULL: hàng không có hạn dùng (xuất theo FIFO)
    CreatedAt        DATETIME2(0)      NOT NULL CONSTRAINT DF_Lot_CreatedAt DEFAULT (SYSDATETIME()),

    CONSTRAINT PK_Lot               PRIMARY KEY (LotId),
    CONSTRAINT FK_Lot_Product       FOREIGN KEY (ProductId) REFERENCES dbo.Product (ProductId),
    CONSTRAINT UQ_Lot_Product_LotNo UNIQUE (ProductId, LotNo),
    -- Cho phép tồn kho / sổ kho kiểm tra "lô phải thuộc đúng sản phẩm"
    CONSTRAINT UQ_Lot_Product_Lot   UNIQUE (ProductId, LotId),
    CONSTRAINT CK_Lot_Dates         CHECK (ExpiryDate IS NULL OR ManufactureDate IS NULL
                                           OR ExpiryDate > ManufactureDate)
);
GO
