/* =============================================================
   Dữ liệu mẫu: 3 chủ hàng, 2 kho, 50 vị trí, 100 SKU, 91 ngày hoạt động (90 ngày trước → hôm nay).
   Tên công ty, người nhận, địa chỉ đều là hư cấu.

   Nguyên tắc: mọi nghiệp vụ đi qua ĐÚNG các procedure thật
   (tạo → duyệt → nhận → cất; tạo → phân bổ FEFO → lấy hàng / hủy).
   Không INSERT thẳng vào chứng từ hay tồn kho → dữ liệu mẫu cũng tuân thủ mọi quy tắc.

   Vấn đề: procedure ghi giờ bằng SYSDATETIME() và so hạn dùng với "hôm nay" thật.
   Cách giả lập 90 ngày:
     1. Chạy từng ngày theo thứ tự thời gian (vòng lặp ở mục 3).
     2. Hạn dùng "trượt theo ngày": khi chạy ngày D (cách hôm nay N ngày), mọi ngày SX / hạn dùng
        trong bảng Lot được lưu lệch +N ngày, nên phép so "hạn dùng < hôm nay" trong procedure
        cho đúng kết quả như khi chạy vào ngày D. Hết mỗi ngày, lùi tất cả 1 ngày;
        tới hôm nay thì độ lệch = 0, hạn dùng đúng giá trị thật.
     3. Hết mỗi ngày, dời giờ của các dòng vừa ghi (giờ > lúc bắt đầu chạy) về đúng ngày D.
     4. Cuối cùng: lấy giờ + số chứng từ của sổ kho theo chứng từ gốc, đổi phần ngày trong số chứng từ.
        Sổ kho chỉ cho thêm → tắt trigger trong MỘT transaction cho riêng bước nạp lịch sử này.
     5. Tự kiểm tra bất biến; sai thì THROW → dựng database thất bại.

   Tất định: không dùng NEWID()/RAND(); "ngẫu nhiên" = 3 byte đầu của MD5(các khóa) % n
     CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', khóa...)) AS BINARY(3)) AS INT)  → 0..16 777 215
   (CHECKSUM nhiều tham số trộn bit kém: giá trị liền nhau, có SKU gần như không bao giờ được chọn)
   → mỗi lần dựng lại ra đúng cùng một bộ dữ liệu (ảnh báo cáo trong README luôn khớp).
   Vòng lặp chỉ dùng để điều khiển giả lập; logic nghiệp vụ vẫn set-based trong procedure.
   ============================================================= */
USE LogisticsWMS;
GO
SET NOCOUNT ON;
GO

/* =============================================================
   1. Danh mục (INSERT thẳng: chưa có procedure quản lý danh mục)
   ============================================================= */
DECLARE @Created DATETIME2(0) = DATEADD(HOUR, 8, CAST(DATEADD(DAY, -91, CAST(SYSDATETIME() AS DATE)) AS DATETIME2(0)));

INSERT dbo.Owner (OwnerCode, OwnerName, TaxCode, Phone, Address, CreatedAt) VALUES
    ('ADF', N'Công ty CP Thực phẩm An Điền',    '0109000001', '02439000001', N'Long Biên, Hà Nội',         @Created),
    ('HMC', N'Công ty TNHH Mỹ phẩm Hoa Mộc',    '0109000002', '02439000002', N'Cầu Giấy, Hà Nội',          @Created),
    ('SVF', N'Công ty CP Thời trang Sông Việt', '0309000003', '02839000003', N'Quận 7, TP. Hồ Chí Minh',   @Created);

INSERT dbo.Warehouse (WarehouseCode, WarehouseName, Address, CreatedAt) VALUES
    ('HN01',  N'Kho Hà Nội',           N'Mê Linh, Hà Nội',         @Created),
    ('HCM01', N'Kho TP. Hồ Chí Minh',  N'Thủ Đức, TP. Hồ Chí Minh', @Created);

INSERT dbo.Zone (WarehouseId, ZoneCode, ZoneName, CreatedAt)
SELECT w.WarehouseId, z.Code, z.Name, @Created
FROM dbo.Warehouse w
CROSS JOIN (VALUES ('R', N'Khu nhận hàng'), ('A', N'Khu A - hàng khô'), ('B', N'Khu B - hàng khô')) z (Code, Name);

-- Mỗi kho: RCV-01 + khu A, B × 3 dãy × 4 tầng = 25 vị trí → 50 vị trí
INSERT dbo.Location (WarehouseId, ZoneId, LocationCode, LocationType, CreatedAt)
SELECT z.WarehouseId, z.ZoneId, 'RCV-01', 'RECEIVING', @Created
FROM dbo.Zone z WHERE z.ZoneCode = 'R'
UNION ALL
SELECT z.WarehouseId, z.ZoneId, CONCAT(z.ZoneCode, '-0', a.n, '-0', lv.n), 'STORAGE', @Created
FROM dbo.Zone z
CROSS JOIN (VALUES (1), (2), (3)) a (n)
CROSS JOIN (VALUES (1), (2), (3), (4)) lv (n)
WHERE z.ZoneCode IN ('A', 'B');

-- 100 SKU = nhóm hàng × quy cách: thực phẩm 10 × 4, mỹ phẩm 7 × 5, thời trang 5 × 5
INSERT dbo.Product (OwnerId, Sku, ProductName, Uom, ShelfLifeDays, WeightKg, CreatedAt)
SELECT o.OwnerId, CONCAT(b.Code, '-', v.Code), CONCAT(b.Name, N' ', v.Name), b.Uom, b.ShelfLife,
       b.Weight * v.Factor, @Created
FROM (VALUES
    ('ADF', 'SUA-TT',   N'Sữa tươi tiệt trùng', N'hộp',  180,  0.200),
    ('ADF', 'SUA-CU',   N'Sữa chua uống',       N'chai', 60,   0.150),
    ('ADF', 'BANH-QB',  N'Bánh quy bơ',         N'hộp',  270,  0.300),
    ('ADF', 'MI-GOI',   N'Mì gói',              N'gói',  180,  0.080),
    ('ADF', 'NUOC-MAM', N'Nước mắm',            N'chai', 540,  0.600),
    ('ADF', 'DAU-AN',   N'Dầu ăn',              N'chai', 365,  0.900),
    ('ADF', 'CAFE-HT',  N'Cà phê hòa tan',      N'hộp',  365,  0.250),
    ('ADF', 'TRA-XANH', N'Trà xanh đóng chai',  N'chai', 240,  0.500),
    ('ADF', 'NUOC-KH',  N'Nước khoáng',         N'chai', 365,  0.500),
    ('ADF', 'KEO-DEO',  N'Kẹo dẻo trái cây',    N'gói',  120,  0.100),
    ('HMC', 'SRM',      N'Sữa rửa mặt',         N'tuýp', 1095, 0.100),
    ('HMC', 'KEM-DA',   N'Kem dưỡng ẩm',        N'hũ',   730,  0.100),
    ('HMC', 'KEM-CN',   N'Kem chống nắng',      N'tuýp', 730,  0.100),
    ('HMC', 'TAY-TRANG',N'Nước tẩy trang',      N'chai', 1095, 0.100),
    ('HMC', 'TONER',    N'Nước hoa hồng',       N'chai', 1095, 0.100),
    ('HMC', 'DAU-GOI',  N'Dầu gội thảo dược',   N'chai', 730,  0.100),
    ('HMC', 'SUA-TAM',  N'Sữa tắm',             N'chai', 730,  0.100),
    ('SVF', 'AO-THUN',  N'Áo thun cotton',      N'cái',  NULL, 0.200),
    ('SVF', 'AO-SOMI',  N'Áo sơ mi',            N'cái',  NULL, 0.250),
    ('SVF', 'QUAN-JEAN',N'Quần jean',           N'cái',  NULL, 0.600),
    ('SVF', 'VAY',      N'Váy liền',            N'cái',  NULL, 0.350),
    ('SVF', 'AO-KHOAC', N'Áo khoác gió',        N'cái',  NULL, 0.500)
) b (OwnerCode, Code, Name, Uom, ShelfLife, Weight)
JOIN (VALUES
    ('ADF', 'S',   N'cỡ nhỏ',       1.0), ('ADF', 'M',   N'cỡ vừa', 2.0),
    ('ADF', 'L',   N'cỡ lớn',       4.0), ('ADF', 'F',   N'gói gia đình', 8.0),
    ('HMC', '050', N'50ml',         0.5), ('HMC', '100', N'100ml',  1.0), ('HMC', '150', N'150ml', 1.5),
    ('HMC', '200', N'200ml',        2.0), ('HMC', '300', N'300ml',  3.0),
    ('SVF', 'XS',  N'size XS',      1.0), ('SVF', 'S',   N'size S', 1.0), ('SVF', 'M',   N'size M', 1.0),
    ('SVF', 'L',   N'size L',       1.0), ('SVF', 'XL',  N'size XL', 1.0)
) v (OwnerCode, Code, Name, Factor) ON v.OwnerCode = b.OwnerCode
JOIN dbo.Owner o ON o.OwnerCode = b.OwnerCode;
GO

/* =============================================================
   2. Bảng điều khiển giả lập (bảng tạm, chỉ sống trong lần chạy seed)
   ============================================================= */
-- SKU: điểm đặt hàng lại / số lượng đặt; KEO-DEO-* là hàng bán chậm (không có đơn xuất)
-- để tạo các lô đã hết hạn / sắp hết hạn cho báo cáo hạn dùng
CREATE TABLE #Sku (
    ProductId     INT PRIMARY KEY,
    OwnerCode     VARCHAR(20) NOT NULL,
    Sku           VARCHAR(50) NOT NULL,
    IsSlow        BIT         NOT NULL,
    ReorderPoint  INT         NOT NULL,
    ReorderQty    INT         NOT NULL
);
INSERT #Sku
SELECT p.ProductId, o.OwnerCode, p.Sku,
       CASE WHEN p.Sku LIKE 'KEO-DEO-%' THEN 1 ELSE 0 END,
       60,
       100 + CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', p.Sku, 'h')) AS BINARY(3)) AS INT) % 5 * 40          -- 100..260
FROM dbo.Product p JOIN dbo.Owner o ON o.OwnerId = p.OwnerId;

-- Chủ hàng gửi ở kho nào, bình quân bao nhiêu đơn xuất mỗi ngày
CREATE TABLE #Pair (PairId INT PRIMARY KEY, OwnerCode VARCHAR(20), WarehouseCode VARCHAR(20), OrdersPerDay INT);
INSERT #Pair VALUES (1, 'ADF', 'HN01', 3), (2, 'ADF', 'HCM01', 3), (3, 'HMC', 'HN01', 2), (4, 'SVF', 'HCM01', 2);

-- Ô kệ STORAGE đánh số 1..24 trong mỗi kho để chọn chỗ cất
CREATE TABLE #Loc (WarehouseCode VARCHAR(20), Idx INT, LocationCode VARCHAR(30), PRIMARY KEY (WarehouseCode, Idx));
INSERT #Loc
SELECT w.WarehouseCode, ROW_NUMBER() OVER (PARTITION BY w.WarehouseCode ORDER BY l.LocationCode), l.LocationCode
FROM dbo.Location l JOIN dbo.Warehouse w ON w.WarehouseId = l.WarehouseId
WHERE l.LocationType = 'STORAGE';

CREATE TABLE #Receiver (Idx INT PRIMARY KEY, Name NVARCHAR(200), Address NVARCHAR(500));
-- 0..4: quận ở Hà Nội (đơn kho HN01), 5..9: quận ở TP. Hồ Chí Minh (đơn kho HCM01)
INSERT #Receiver VALUES
    (0, N'Nguyễn Văn An',   N'Ba Đình'),   (1, N'Trần Thị Bình',  N'Đống Đa'),
    (2, N'Lê Hoàng Cường',  N'Hai Bà Trưng'), (3, N'Phạm Thu Dung', N'Thanh Xuân'),
    (4, N'Hoàng Minh Đức',  N'Hoàng Mai'), (5, N'Vũ Thị Giang',   N'Bình Thạnh'),
    (6, N'Đặng Quốc Huy',   N'Gò Vấp'),    (7, N'Bùi Thanh Hương', N'Tân Bình'),
    (8, N'Đỗ Văn Khánh',    N'Quận 3'),    (9, N'Ngô Thị Lan',    N'Phú Nhuận');

CREATE TABLE #Staff (Idx INT PRIMARY KEY, Name NVARCHAR(100));
INSERT #Staff VALUES (0, N'Thủ kho Hùng'), (1, N'Thủ kho Lan'), (2, N'Thủ kho Minh'), (3, N'Thủ kho Hà');

-- Lô hàng bán chậm (chủ hàng ADF, kho HN01): tạo đơn ngày Day, nhận ngày Day + 1,
-- hạn dùng = ngày nhận + ExpiryAfter (NULL: tự tính theo ngày SX + ShelfLifeDays)
CREATE TABLE #Special (Day INT, Sku VARCHAR(50), ExpiryAfter INT NULL, Qty INT);
INSERT #Special VALUES
    (-90, 'KEO-DEO-S', 80,   120),   -- hết hạn khoảng 9 ngày trước
    (-90, 'KEO-DEO-F', NULL, 150),   -- còn khoảng 1 tháng
    (-61, 'KEO-DEO-M', 65,   100),   -- còn khoảng 5 ngày
    (-46, 'KEO-DEO-L', 65,   100);   -- còn khoảng 20 ngày
CREATE TABLE #SpecialOrder (InboundNo VARCHAR(30) PRIMARY KEY, ExpiryAfter INT NULL);

-- Giờ bắt đầu chạy: mọi giờ do procedure ghi trong lần chạy này đều lớn hơn
CREATE TABLE #Run (RunStart DATETIME2(0));
INSERT #Run VALUES (DATEADD(SECOND, -1, SYSDATETIME()));
GO

/* =============================================================
   3. Giả lập từng ngày: D = -90 .. 0
     Sáng   : nhận + cất hàng của đơn nhập đã duyệt hôm trước;
              hủy đơn xuất thiếu hàng hôm trước; lấy hàng các đơn đã phân bổ
     Trưa   : đơn xuất mới → phân bổ FEFO ngay (thiếu hàng thì để Draft)
     Chiều  : đặt hàng bổ sung cho SKU sắp hết → tạo + duyệt đơn nhập
     Cuối ngày: dời giờ các dòng vừa ghi về ngày D, lùi hạn dùng 1 ngày
   Hôm nay (D = 0) để lại đủ trạng thái: đơn nhập Draft / Confirmed / Received (hàng nằm ở RCV),
   đơn xuất Draft / Allocated.
   ============================================================= */
DECLARE @Today DATE = CAST(SYSDATETIME() AS DATE),
        @RunStart DATETIME2(0) = (SELECT RunStart FROM #Run),
        @d INT = -90, @Day DATE, @DayDt DATETIME2(0),
        @Id INT, @No VARCHAR(30), @Wh VARCHAR(20), @Owner VARCHAR(20), @h INT,
        @PairId INT, @Orders INT, @k INT, @n INT, @Staff NVARCHAR(100),
        @RName NVARCHAR(200), @Addr NVARCHAR(500), @Phone VARCHAR(20), @Cod DECIMAL(18,2),
        @Req DATE, @Exp DATE, @Err INT, @Sku VARCHAR(50), @Qty INT, @ExpAfter INT;
DECLARE @L dbo.tvp_OrderLines, @R dbo.tvp_ReceiptLines, @P dbo.tvp_PutAwayLines;
DECLARE @Work TABLE (Id INT PRIMARY KEY, No VARCHAR(30) NOT NULL);

WHILE @d <= 0
BEGIN
    SELECT @Day = DATEADD(DAY, @d, @Today), @DayDt = CAST(DATEADD(DAY, @d, @Today) AS DATETIME2(0));
    SET @Staff = (SELECT Name FROM #Staff WHERE Idx = ABS(@d) % 4);

    /* ---------- Sáng: nhận hàng + cất lên kệ ---------- */
    DELETE @Work;
    INSERT @Work SELECT InboundOrderId, InboundNo FROM dbo.InboundOrder
    WHERE Status = 'Confirmed' AND CreatedAt < @RunStart;

    SET @Id = 0;
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @Id = Id, @No = No FROM @Work WHERE Id > @Id ORDER BY Id;
        IF @@ROWCOUNT = 0 BREAK;

        DELETE @R;
        INSERT @R (Sku, LotNo, ManufactureDate, ExpiryDate, Qty)
        SELECT p.Sku,
               CONCAT('L', CONVERT(CHAR(6), @Day, 12), '-', l.InboundOrderLineId),
               CASE WHEN p.ShelfLifeDays IS NOT NULL AND so.InboundNo IS NULL
                    THEN DATEADD(DAY, -1 - CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', l.InboundOrderLineId, 'h')) AS BINARY(3)) AS INT) % 15, @Today) END,
               CASE WHEN so.ExpiryAfter IS NOT NULL THEN DATEADD(DAY, so.ExpiryAfter, @Today)
                    WHEN so.InboundNo IS NOT NULL THEN DATEADD(DAY, p.ShelfLifeDays, @Today) END,
               l.ExpectedQty
                 - CASE WHEN CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', l.InboundOrderLineId, 1, 'h')) AS BINARY(3)) AS INT) % 12 = 0
                        THEN 1 + CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', l.InboundOrderLineId, 2, 'h')) AS BINARY(3)) AS INT) % 10 ELSE 0 END   -- thỉnh thoảng thiếu
                 + CASE WHEN CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', l.InboundOrderLineId, 3, 'h')) AS BINARY(3)) AS INT) % 17 = 0 THEN 5 ELSE 0 END  -- thỉnh thoảng thừa
        FROM dbo.InboundOrderLine l
        JOIN dbo.Product p ON p.ProductId = l.ProductId
        LEFT JOIN #SpecialOrder so ON so.InboundNo = @No
        WHERE l.InboundOrderId = @Id;

        EXEC dbo.sp_ReceiveGoods @InboundNo = @No, @LocationCode = 'RCV-01', @ReceivedBy = @Staff, @Lines = @R;

        -- Hôm nay: một nửa số đơn chưa cất kịp, hàng còn nằm ở khu nhận hàng
        IF @d = 0 AND CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', @Id, 'h')) AS BINARY(3)) AS INT) % 2 = 0 CONTINUE;

        DELETE @P;
        INSERT @P (Sku, LotNo, ToLocationCode, Qty)
        SELECT p.Sku, lot.LotNo, loc.LocationCode, s.Qty
        FROM dbo.Receipt r
        JOIN dbo.ReceiptLine rl ON rl.ReceiptId = r.ReceiptId
        JOIN dbo.Lot lot ON lot.LotId = rl.LotId
        JOIN dbo.Product p ON p.ProductId = lot.ProductId
        JOIN dbo.Warehouse w ON w.WarehouseId = (SELECT WarehouseId FROM dbo.InboundOrder WHERE InboundOrderId = @Id)
        CROSS APPLY (SELECT CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', rl.ReceiptLineId, 'h')) AS BINARY(3)) AS INT) AS x) hx
        CROSS APPLY (SELECT CASE WHEN rl.Qty >= 150 AND hx.x % 3 = 0 THEN rl.Qty / 2 ELSE 0 END AS Half) sp
        CROSS APPLY (VALUES (hx.x % 24 + 1,       rl.Qty - sp.Half),     -- ô chính
                            ((hx.x + 5) % 24 + 1, sp.Half)) s (Idx, Qty) -- lô lớn: chia sang ô thứ hai
        JOIN #Loc loc ON loc.WarehouseCode = w.WarehouseCode AND loc.Idx = s.Idx
        WHERE r.InboundOrderId = @Id AND s.Qty > 0;

        EXEC dbo.sp_PutAway @InboundNo = @No, @PutAwayBy = N'Lái xe nâng Nam', @Lines = @P;
    END

    /* ---------- Sáng: xử lý đơn xuất của hôm trước ---------- */
    -- Đơn thiếu hàng hôm trước (vẫn Draft): chủ hàng hủy
    DELETE @Work;
    INSERT @Work SELECT OutboundOrderId, OutboundNo FROM dbo.OutboundOrder
    WHERE Status = 'Draft' AND CreatedAt < @RunStart;
    SET @Id = 0;
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @Id = Id, @No = No FROM @Work WHERE Id > @Id ORDER BY Id;
        IF @@ROWCOUNT = 0 BREAK;
        EXEC dbo.sp_CancelOutboundOrder @OutboundNo = @No, @Reason = N'Không đủ hàng, chủ hàng hủy đơn';
    END

    -- Đơn đã phân bổ: lấy hàng (một số bị người mua hủy; hôm nay để lại một phần chờ lấy)
    DELETE @Work;
    INSERT @Work SELECT OutboundOrderId, OutboundNo FROM dbo.OutboundOrder
    WHERE Status = 'Allocated' AND CreatedAt < @RunStart;
    SET @Id = 0;
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @Id = Id, @No = No FROM @Work WHERE Id > @Id ORDER BY Id;
        IF @@ROWCOUNT = 0 BREAK;
        SET @h = CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', @Id, 11, 'h')) AS BINARY(3)) AS INT);

        IF @h % 40 = 0
            EXEC dbo.sp_CancelOutboundOrder @OutboundNo = @No, @Reason = N'Người mua hủy đơn';
        ELSE IF NOT (@d = 0 AND @h % 3 = 0)
        BEGIN
            BEGIN TRY
                EXEC dbo.sp_ConfirmPick @OutboundNo = @No, @PickedBy = @Staff;
            END TRY
            BEGIN CATCH
                IF ERROR_NUMBER() <> 52033 THROW;     -- lô hết hạn kể từ lúc phân bổ → hủy đơn
                EXEC dbo.sp_CancelOutboundOrder @OutboundNo = @No,
                     @Reason = N'Lô hết hạn trước khi lấy hàng, chủ hàng tạo lại đơn';
            END CATCH
        END
    END

    /* ---------- Trưa: đơn xuất mới, phân bổ ngay ---------- */
    IF @d >= -89
    BEGIN
        SET @PairId = 0;
        WHILE 1 = 1
        BEGIN
            SELECT TOP (1) @PairId = PairId, @Owner = OwnerCode, @Wh = WarehouseCode,
                           @Orders = OrdersPerDay + CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', @d, PairId, 'h')) AS BINARY(3)) AS INT) % 3 - 1
            FROM #Pair WHERE PairId > @PairId ORDER BY PairId;
            IF @@ROWCOUNT = 0 BREAK;

            SET @k = 1;
            WHILE @k <= @Orders
            BEGIN
                SELECT @h = CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', @d, @PairId, @k, 'h')) AS BINARY(3)) AS INT), @n = 1 + CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', @d, @PairId, @k, 'h')) AS BINARY(3)) AS INT) % 3;

                DELETE @L;
                INSERT @L (LineNumber, Sku, Qty)
                SELECT ROW_NUMBER() OVER (ORDER BY x.r), x.Sku, 10 + CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', @d, @PairId, @k, x.ProductId, 'h')) AS BINARY(3)) AS INT) % 51
                FROM (SELECT TOP (@n) s.Sku, s.ProductId, HASHBYTES('MD5', CONCAT_WS('|', @d, @PairId, @k, s.ProductId, 'r')) AS r
                      FROM #Sku s WHERE s.OwnerCode = @Owner AND s.IsSlow = 0
                      ORDER BY r) x;

                SELECT @RName = Name,
                       @Addr  = CONCAT(N'Số ', 1 + @h % 200, N', ', Address,
                                       CASE WHEN @Wh = 'HN01' THEN N', Hà Nội' ELSE N', TP. Hồ Chí Minh' END)
                FROM #Receiver WHERE Idx = @h % 5 + CASE WHEN @Wh = 'HN01' THEN 0 ELSE 5 END;
                SELECT @Phone = CONCAT('09', RIGHT(CONCAT('0000000', @h % 100000000), 8)),
                       @Cod   = CASE WHEN @h % 5 = 0 THEN 0 ELSE 50000 + (@h / 7) % 40 * 10000 END,
                       @Req   = CASE WHEN @d = 0 THEN DATEADD(DAY, 2, @Today) END,
                       @No    = NULL;

                EXEC dbo.sp_CreateOutboundOrder @OwnerCode = @Owner, @WarehouseCode = @Wh,
                     @ReceiverName = @RName, @ReceiverPhone = @Phone, @DeliveryAddress = @Addr,
                     @RequiredDate = @Req, @CodAmount = @Cod, @Lines = @L, @OutboundNo = @No OUTPUT;

                -- Hôm nay: một phần đơn chưa phân bổ (Draft)
                IF NOT (@d = 0 AND @h % 4 = 0)
                BEGIN
                    BEGIN TRY
                        EXEC dbo.sp_AllocateStock @OutboundNo = @No;
                    END TRY
                    BEGIN CATCH
                        IF ERROR_NUMBER() <> 52013 THROW;  -- thiếu hàng: đơn ở lại Draft
                    END CATCH
                END
                SET @k += 1;
            END
        END
    END

    /* ---------- Chiều: đặt hàng bổ sung ---------- */
    -- Lô bán chậm theo kịch bản
    DELETE @Work;
    INSERT @Work SELECT ROW_NUMBER() OVER (ORDER BY Sku), Sku FROM #Special WHERE Day = @d;
    SET @Id = 0;
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @Id = w.Id, @Sku = w.No, @Qty = s.Qty, @ExpAfter = s.ExpiryAfter
        FROM @Work w JOIN #Special s ON s.Sku = w.No WHERE w.Id > @Id ORDER BY w.Id;
        IF @@ROWCOUNT = 0 BREAK;
        DELETE @L; INSERT @L VALUES (1, @Sku, @Qty);
        EXEC dbo.sp_CreateInboundOrder @OwnerCode = 'ADF', @WarehouseCode = 'HN01',
             @Note = N'Hàng khuyến mãi', @Lines = @L, @InboundNo = @No OUTPUT;
        EXEC dbo.sp_ConfirmInboundOrder @InboundNo = @No;
        INSERT #SpecialOrder VALUES (@No, @ExpAfter);
    END

    -- Mỗi cặp chủ hàng – kho: SKU có (khả dụng còn hạn + đang về) dưới điểm đặt hàng → đặt thêm
    -- Ngày đầu tiên: nhập tồn ban đầu cho mọi SKU.
    -- Hôm nay: luôn đặt 3 SKU ít hàng nhất (để có đơn nhập Draft / Confirmed chờ hàng về)
    SET @PairId = 0;
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1) @PairId = PairId, @Owner = OwnerCode, @Wh = WarehouseCode
        FROM #Pair WHERE PairId > @PairId ORDER BY PairId;
        IF @@ROWCOUNT = 0 BREAK;

        DELETE @L;
        INSERT @L (LineNumber, Sku, Qty)
        SELECT ROW_NUMBER() OVER (ORDER BY x.Have, x.Sku), x.Sku,
               CASE WHEN @d = -90 THEN x.ReorderQty + 100 ELSE x.ReorderQty END
        FROM (
            SELECT TOP (CASE WHEN @d = -90 THEN 100 WHEN @d = 0 THEN 3 ELSE 6 END)
                   s.Sku, s.ReorderQty,
                   ISNULL(st.Qty, 0) + ISNULL(pd.Qty, 0) AS Have
            FROM #Sku s
            OUTER APPLY (SELECT SUM(b.OnHandQty - b.AllocatedQty) AS Qty
                         FROM dbo.InventoryBalance b
                         JOIN dbo.Location loc ON loc.LocationId = b.LocationId
                         JOIN dbo.Warehouse w ON w.WarehouseId = loc.WarehouseId
                         JOIN dbo.Lot lot ON lot.LotId = b.LotId
                         WHERE b.ProductId = s.ProductId AND w.WarehouseCode = @Wh
                           AND (lot.ExpiryDate IS NULL OR lot.ExpiryDate >= @Today)) st
            OUTER APPLY (SELECT SUM(l.ExpectedQty) AS Qty
                         FROM dbo.InboundOrderLine l
                         JOIN dbo.InboundOrder io ON io.InboundOrderId = l.InboundOrderId
                         JOIN dbo.Warehouse w ON w.WarehouseId = io.WarehouseId
                         WHERE l.ProductId = s.ProductId AND w.WarehouseCode = @Wh
                           AND io.Status IN ('Draft', 'Confirmed')) pd
            WHERE s.OwnerCode = @Owner AND s.IsSlow = 0
              AND (ISNULL(st.Qty, 0) + ISNULL(pd.Qty, 0) < s.ReorderPoint OR @d = 0)
            ORDER BY ISNULL(st.Qty, 0) + ISNULL(pd.Qty, 0), s.Sku
        ) x;

        IF EXISTS (SELECT 1 FROM @L)
        BEGIN
            SELECT @Exp = CASE WHEN @d = 0 THEN DATEADD(DAY, 1, @Today) END,
                   @h = CAST(CAST(HASHBYTES('MD5', CONCAT_WS('|', @d, @PairId, 99, 'h')) AS BINARY(3)) AS INT), @No = NULL;
            EXEC dbo.sp_CreateInboundOrder @OwnerCode = @Owner, @WarehouseCode = @Wh,
                 @ExpectedDate = @Exp, @Lines = @L, @InboundNo = @No OUTPUT;

            IF @d = 0
            BEGIN
                IF @h % 2 = 0 EXEC dbo.sp_ConfirmInboundOrder @InboundNo = @No;   -- còn lại: Draft
            END
            ELSE IF @h % 25 = 0 AND @d > -90
                EXEC dbo.sp_CancelInboundOrder @InboundNo = @No, @Reason = N'Nhà cung cấp hoãn giao hàng';
            ELSE
                EXEC dbo.sp_ConfirmInboundOrder @InboundNo = @No;
        END
    END

    /* ---------- Cuối ngày: dời giờ về ngày D, lùi hạn dùng 1 ngày ---------- */
    IF @d < 0
    BEGIN
        -- Đơn nhập: tạo / duyệt / hủy buổi chiều, nhận 08:00, cất 10:00 (+ tối đa 30 phút)
        UPDATE dbo.InboundOrder
        SET CreatedAt = DATEADD(SECOND, 57600 + InboundOrderId % 1800, @DayDt),
            ExpectedDate = DATEADD(DAY, 1, @Day)
        WHERE CreatedAt > @RunStart;
        UPDATE dbo.InboundOrder SET ConfirmedAt = DATEADD(SECOND, 59400 + InboundOrderId % 1800, @DayDt) WHERE ConfirmedAt > @RunStart;
        UPDATE dbo.InboundOrder SET CancelledAt = DATEADD(SECOND, 59400 + InboundOrderId % 1800, @DayDt) WHERE CancelledAt > @RunStart;
        UPDATE dbo.InboundOrder SET ReceivedAt  = DATEADD(SECOND, 28800 + InboundOrderId % 1800, @DayDt) WHERE ReceivedAt  > @RunStart;
        UPDATE dbo.InboundOrder SET PutAwayAt   = DATEADD(SECOND, 36000 + InboundOrderId % 1800, @DayDt) WHERE PutAwayAt   > @RunStart;
        UPDATE dbo.Receipt      SET ReceivedAt  = DATEADD(SECOND, 28800 + InboundOrderId % 1800, @DayDt) WHERE ReceivedAt  > @RunStart;
        UPDATE pl SET PutAwayAt = DATEADD(SECOND, 36000 + r.InboundOrderId % 1800, @DayDt)
        FROM dbo.PutAwayLine pl
        JOIN dbo.ReceiptLine rl ON rl.ReceiptLineId = pl.ReceiptLineId
        JOIN dbo.Receipt r ON r.ReceiptId = rl.ReceiptId
        WHERE pl.PutAwayAt > @RunStart;
        UPDATE dbo.Lot SET CreatedAt = DATEADD(HOUR, 8, @DayDt) WHERE CreatedAt > @RunStart;

        -- Đơn xuất: tạo 09:00–12:00, phân bổ 13:00, hủy 08:15, lấy hàng 08:30 (ngày hôm sau)
        UPDATE dbo.OutboundOrder
        SET CreatedAt = DATEADD(SECOND, 32400 + OutboundOrderId % 10800, @DayDt),
            RequiredDate = DATEADD(DAY, 2, @Day)
        WHERE CreatedAt > @RunStart;
        UPDATE dbo.OutboundOrder SET AllocatedAt = DATEADD(SECOND, 46800 + OutboundOrderId % 1800, @DayDt) WHERE AllocatedAt > @RunStart;
        UPDATE dbo.OutboundOrder SET CancelledAt = DATEADD(SECOND, 29700 + OutboundOrderId % 600,  @DayDt) WHERE CancelledAt > @RunStart;
        UPDATE dbo.OutboundOrder SET PickedAt    = DATEADD(SECOND, 30600 + OutboundOrderId % 1800, @DayDt) WHERE PickedAt    > @RunStart;
        UPDATE a SET AllocatedAt = o.AllocatedAt
        FROM dbo.Allocation a JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = a.OutboundOrderLineId
        JOIN dbo.OutboundOrder o ON o.OutboundOrderId = ol.OutboundOrderId
        WHERE a.AllocatedAt > @RunStart;
        UPDATE a SET PickedAt = o.PickedAt
        FROM dbo.Allocation a JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = a.OutboundOrderLineId
        JOIN dbo.OutboundOrder o ON o.OutboundOrderId = ol.OutboundOrderId
        WHERE a.PickedAt > @RunStart;
        UPDATE a SET ReleasedAt = o.CancelledAt
        FROM dbo.Allocation a JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = a.OutboundOrderLineId
        JOIN dbo.OutboundOrder o ON o.OutboundOrderId = ol.OutboundOrderId
        WHERE a.ReleasedAt > @RunStart;

        UPDATE dbo.InventoryBalance SET UpdatedAt = DATEADD(HOUR, 17, @DayDt) WHERE UpdatedAt > @RunStart;

        -- Hạn dùng trượt: sang ngày D + 1, mọi ngày của lô lùi 1 ngày so với "hôm nay" thật
        UPDATE dbo.Lot
        SET ManufactureDate = DATEADD(DAY, -1, ManufactureDate),
            ExpiryDate      = DATEADD(DAY, -1, ExpiryDate);
    END

    SET @d += 1;
END
GO

/* =============================================================
   4. Sổ kho + số chứng từ theo ngày giả lập
   ============================================================= */
-- Số chứng từ: thay phần ngày (yyyyMMdd) bằng ngày lập thực tế của chứng từ
UPDATE dbo.InboundOrder  SET InboundNo  = STUFF(InboundNo,  4, 8, CONVERT(CHAR(8), CreatedAt,  112));
UPDATE dbo.Receipt       SET ReceiptNo  = STUFF(ReceiptNo,  4, 8, CONVERT(CHAR(8), ReceivedAt, 112));
UPDATE dbo.OutboundOrder SET OutboundNo = STUFF(OutboundNo, 4, 8, CONVERT(CHAR(8), CreatedAt,  112));

-- Sổ kho lấy giờ và số chứng từ từ chứng từ gốc.
-- Sổ kho chỉ cho thêm: tắt trigger chỉ trong transaction này, lỗi thì ROLLBACK (trigger bật lại).
BEGIN TRY
    BEGIN TRAN;
    DISABLE TRIGGER dbo.trg_InventoryLedger_ReadOnly ON dbo.InventoryLedger;

    UPDATE g
    SET TxnAt = COALESCE(r1.ReceivedAt, pl.PutAwayAt, a.PickedAt),
        RefNo = COALESCE(r1.ReceiptNo, r2.ReceiptNo, o.OutboundNo)
    FROM dbo.InventoryLedger g
    LEFT JOIN dbo.ReceiptLine rl1 ON g.RefType = 'RECEIPT_LINE' AND rl1.ReceiptLineId = g.RefId
    LEFT JOIN dbo.Receipt r1      ON r1.ReceiptId = rl1.ReceiptId
    LEFT JOIN dbo.PutAwayLine pl  ON g.RefType = 'PUTAWAY_LINE' AND pl.PutAwayLineId = g.RefId
    LEFT JOIN dbo.ReceiptLine rl2 ON rl2.ReceiptLineId = pl.ReceiptLineId
    LEFT JOIN dbo.Receipt r2      ON r2.ReceiptId = rl2.ReceiptId
    LEFT JOIN dbo.Allocation a    ON g.RefType = 'ALLOCATION' AND a.AllocationId = g.RefId
    LEFT JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = a.OutboundOrderLineId
    LEFT JOIN dbo.OutboundOrder o ON o.OutboundOrderId = ol.OutboundOrderId;

    ENABLE TRIGGER dbo.trg_InventoryLedger_ReadOnly ON dbo.InventoryLedger;
    COMMIT;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK;
    THROW;
END CATCH
GO

/* =============================================================
   5. Tự kiểm tra: sai một điều là dừng dựng database
   ============================================================= */
DECLARE @Bad NVARCHAR(2000) = N'';

IF EXISTS (SELECT 1 FROM dbo.InventoryBalance b
           FULL JOIN (SELECT OwnerId, ProductId, LotId, LocationId, SUM(QtyChange) AS Qty
                      FROM dbo.InventoryLedger GROUP BY OwnerId, ProductId, LotId, LocationId) l
             ON l.OwnerId = b.OwnerId AND l.ProductId = b.ProductId AND l.LotId = b.LotId AND l.LocationId = b.LocationId
           WHERE ISNULL(b.OnHandQty, 0) <> ISNULL(l.Qty, 0))
    SET @Bad += N' tồn khác tổng sổ kho;';

IF EXISTS (SELECT 1 FROM dbo.InventoryBalance b
           FULL JOIN (SELECT a.LotId, a.LocationId, ol.OwnerId, SUM(a.Qty) AS Qty
                      FROM dbo.Allocation a
                      JOIN dbo.OutboundOrderLine ol ON ol.OutboundOrderLineId = a.OutboundOrderLineId
                      WHERE a.Status = 'Active' GROUP BY a.LotId, a.LocationId, ol.OwnerId) a
             ON a.OwnerId = b.OwnerId AND a.LotId = b.LotId AND a.LocationId = b.LocationId
           WHERE ISNULL(b.AllocatedQty, 0) <> ISNULL(a.Qty, 0))
    SET @Bad += N' "đã giữ" khác tổng phân bổ Active;';

IF EXISTS (SELECT 1 FROM dbo.InventoryLedger g JOIN dbo.Lot lot ON lot.LotId = g.LotId
           WHERE g.TxnType = 'PICK' AND CAST(g.TxnAt AS DATE) > lot.ExpiryDate)
    SET @Bad += N' có lô được lấy khi đã hết hạn;';

IF EXISTS (SELECT 1 FROM dbo.InventoryLedger WHERE TxnAt IS NULL OR TxnAt > SYSDATETIME())
    SET @Bad += N' sổ kho có giờ trống hoặc ở tương lai;';

IF EXISTS (SELECT 1 FROM dbo.InventoryLedger p
           JOIN dbo.PutAwayLine pl ON p.RefType = 'PUTAWAY_LINE' AND pl.PutAwayLineId = p.RefId
           JOIN dbo.InventoryLedger r ON r.RefType = 'RECEIPT_LINE' AND r.RefId = pl.ReceiptLineId
           WHERE p.TxnAt < r.TxnAt)
    SET @Bad += N' cất hàng trước khi nhận;';

IF @Bad <> N''
BEGIN
    SET @Bad = CONCAT(N'Dữ liệu mẫu sai:', @Bad);
    THROW 50900, @Bad, 1;
END

/* ---------- Tóm tắt ---------- */
DECLARE @Today DATE = CAST(SYSDATETIME() AS DATE), @s NVARCHAR(2000);

SELECT @s = STRING_AGG(CONCAT(Status, '=', n), ', ') WITHIN GROUP (ORDER BY Status)
FROM (SELECT Status, COUNT(*) AS n FROM dbo.InboundOrder GROUP BY Status) x;
PRINT CONCAT(N'Dữ liệu mẫu — đơn nhập: ', @s);

SELECT @s = STRING_AGG(CONCAT(Status, '=', n), ', ') WITHIN GROUP (ORDER BY Status)
FROM (SELECT Status, COUNT(*) AS n FROM dbo.OutboundOrder GROUP BY Status) x;
PRINT CONCAT(N'Dữ liệu mẫu — đơn xuất: ', @s);

SELECT @s = STRING_AGG(CONCAT(TxnType, '=', n), ', ') WITHIN GROUP (ORDER BY TxnType)
FROM (SELECT TxnType, COUNT(*) AS n FROM dbo.InventoryLedger GROUP BY TxnType) x;
PRINT CONCAT(N'Dữ liệu mẫu — sổ kho: ', @s);

SELECT @s = CONCAT(N'lô còn tồn: ', COUNT(DISTINCT b.LotId),
                   N', đã hết hạn: ', COUNT(DISTINCT CASE WHEN lot.ExpiryDate < @Today THEN b.LotId END),
                   N', hết hạn trong 30 ngày: ', COUNT(DISTINCT CASE WHEN lot.ExpiryDate BETWEEN @Today AND DATEADD(DAY, 30, @Today) THEN b.LotId END),
                   N', tồn ở khu nhận hàng: ', SUM(CASE WHEN loc.LocationType = 'RECEIVING' THEN b.OnHandQty ELSE 0 END))
FROM dbo.InventoryBalance b
JOIN dbo.Lot lot ON lot.LotId = b.LotId
JOIN dbo.Location loc ON loc.LocationId = b.LocationId
WHERE b.OnHandQty > 0;
PRINT CONCAT(N'Dữ liệu mẫu — ', @s);
GO
