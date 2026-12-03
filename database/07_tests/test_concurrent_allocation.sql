/* =============================================================
   Kiểm thử tranh chấp: hai đơn phân bổ CÙNG LÚC cùng một lô chỉ có 10 cái.
     Đơn C1 cần 10, đơn C2 cần 10 → chỉ một đơn được giữ hàng, đơn kia báo thiếu.

   Chạy 4 phần, chọn bằng biến sqlcmd Part:
     setup     tạo dữ liệu (chủ hàng T_CC, BANH lô B1 = 10), lưu số đơn vào test.Context
     session1  BEGIN TRAN → phân bổ C1 → giữ transaction 4 giây → COMMIT
     session2  chờ 1 giây (để phiên 1 giữ khóa trước) → phân bổ C2
     verify    kiểm tra kết quả

   Tự động: scripts/run-tests.sh chạy session1 và session2 song song (hai tiến trình sqlcmd).
   Thủ công trong SSMS: bật Query → SQLCMD Mode, mở file này ở 4 cửa sổ, thêm lên đầu mỗi cửa sổ
     :setvar Part setup        (lần lượt: setup / session1 / session2 / verify)
   rồi chạy setup → session1 → session2 (bấm cách session1 dưới 3 giây) → verify.
   (Không để sẵn :setvar trong file: nó sẽ ghi đè giá trị -v Part=... của run-tests.sh.)
   ============================================================= */
USE LogisticsWMS;
GO
SET NOCOUNT ON;
EXEC test.SetSuite N'Tranh chấp';
GO

/* ---------- setup ---------- */
IF '$(Part)' = 'setup'
BEGIN
    DECLARE @C1 VARCHAR(30), @C2 VARCHAR(30), @d DATE = DATEADD(DAY, 30, CAST(SYSDATETIME() AS DATE));

    EXEC test.CreateMaster 'T_CC', 'T_CC1';
    EXEC test.AddProduct 'T_CC', 'BANH', 180;
    EXEC test.StockIn 'T_CC', 'T_CC1', 'BANH', 'B1', @d, 10, 'A-01-01';
    EXEC test.CreateOutbound 'T_CC', 'T_CC1', 'BANH', 10, @OutboundNo = @C1 OUTPUT;
    EXEC test.CreateOutbound 'T_CC', 'T_CC1', 'BANH', 10, @OutboundNo = @C2 OUTPUT;

    DELETE test.Context WHERE [Key] LIKE 'CC.%';
    INSERT test.Context ([Key], Value) VALUES ('CC.C1', @C1), ('CC.C2', @C2);
    PRINT CONCAT(N'Tranh chấp: đã tạo đơn C1 = ', @C1, N', C2 = ', @C2);
END
GO

/* ---------- session1: giữ hàng rồi "ngâm" transaction ---------- */
IF '$(Part)' = 'session1'
BEGIN
    DECLARE @C1 VARCHAR(30) = (SELECT Value FROM test.Context WHERE [Key] = 'CC.C1'),
            @Result NVARCHAR(400);
    BEGIN TRY
        BEGIN TRAN;
        EXEC dbo.sp_AllocateStock @OutboundNo = @C1;
        WAITFOR DELAY '00:00:04';          -- phiên 2 phải chờ trong lúc này
        COMMIT;
        SET @Result = N'OK';
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        SET @Result = CONCAT(ERROR_NUMBER(), N' ', ERROR_MESSAGE());
    END CATCH
    INSERT test.Context ([Key], Value) VALUES ('CC.S1', @Result);
    PRINT CONCAT(N'Phiên 1: ', @Result);
END
GO

/* ---------- session2: phân bổ đơn C2 trong lúc phiên 1 đang giữ khóa ---------- */
IF '$(Part)' = 'session2'
BEGIN
    DECLARE @C2 VARCHAR(30) = (SELECT Value FROM test.Context WHERE [Key] = 'CC.C2'),
            @Start DATETIME2(3), @Err INT = 0, @Msg NVARCHAR(2048);
    WAITFOR DELAY '00:00:01';
    SET @Start = SYSDATETIME();
    BEGIN TRY
        EXEC dbo.sp_AllocateStock @OutboundNo = @C2;
    END TRY
    BEGIN CATCH
        SELECT @Err = ERROR_NUMBER(), @Msg = ERROR_MESSAGE();
    END CATCH
    INSERT test.Context ([Key], Value)
    VALUES ('CC.S2.Error', CAST(@Err AS NVARCHAR(20))),
           ('CC.S2.WaitMs', CAST(DATEDIFF(MILLISECOND, @Start, SYSDATETIME()) AS NVARCHAR(20)));
    PRINT CONCAT(N'Phiên 2: lỗi ', @Err, N' ', @Msg);
END
GO

/* ---------- verify ---------- */
IF '$(Part)' = 'verify'
BEGIN
    DECLARE @C1 VARCHAR(30) = (SELECT Value FROM test.Context WHERE [Key] = 'CC.C1'),
            @C2 VARCHAR(30) = (SELECT Value FROM test.Context WHERE [Key] = 'CC.C2'),
            @v NVARCHAR(4000), @Wait INT, @Ok BIT;

    SET @v = (SELECT Value FROM test.Context WHERE [Key] = 'CC.S1');
    EXEC test.AssertEquals N'Phiên 1 giữ hàng thành công', N'OK', @v;

    SET @v = (SELECT Value FROM test.Context WHERE [Key] = 'CC.S2.Error');
    EXEC test.AssertEquals N'Phiên 2 báo thiếu hàng (52013), không giữ trùng', N'52013', @v;

    SET @Wait = (SELECT CAST(Value AS INT) FROM test.Context WHERE [Key] = 'CC.S2.WaitMs');
    SET @v = CONCAT(N'phiên 2 chờ ', @Wait, N' ms');
    SET @Ok = CASE WHEN @Wait >= 2000 THEN 1 ELSE 0 END;
    EXEC test.AssertTrue N'Phiên 2 phải chờ phiên 1 xong (khóa UPDLOCK có tác dụng, chờ ≥ 2 giây)', @Ok, @v;

    SET @v = CONCAT((SELECT Status FROM dbo.OutboundOrder WHERE OutboundNo = @C1), '|',
                    (SELECT Status FROM dbo.OutboundOrder WHERE OutboundNo = @C2));
    EXEC test.AssertEquals N'Kết quả: C1 Allocated, C2 vẫn Draft', N'Allocated|Draft', @v;

    SET @v = test.fn_Stock('T_CC', 'T_CC1', 'BANH');
    EXEC test.AssertEquals N'Kết quả: lô B1 giữ đúng 10, không âm khả dụng (tồn/giữ)', N'A-01-01:10/10', @v;
END
GO
