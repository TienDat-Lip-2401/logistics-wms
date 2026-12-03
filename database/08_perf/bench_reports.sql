/* =============================================================
   Đo hiệu năng báo cáo + phân bổ + chi phí ghi sổ kho trên dữ liệu bench_data.sql.
   Chạy bằng scripts/run-bench.sh (docker compose run --rm db-bench).
   Tham số sqlcmd:  :setvar Label "baseline"   -- tên phương án index đang đo
                    :setvar Runs  5            -- số lần đo mỗi kịch bản

   Mỗi kịch bản: chạy 1 lần làm nóng (dữ liệu vào bộ nhớ, plan được biên dịch),
   rồi chạy $(Runs) lần, sau mỗi lần đọc số của CHÍNH lần chạy đó từ
   sys.dm_exec_procedure_stats (last_logical_reads, last_worker_time, last_elapsed_time).
   Kết quả lưu ở perf.BenchResult để so giữa các phương án; xem bench_summary.sql.
   Kết quả báo cáo trả về client: chạy sqlcmd với -o /dev/null để bỏ đi.
   ============================================================= */
USE LogisticsWMS;
GO
SET NOCOUNT ON;
GO

IF SCHEMA_ID('perf') IS NULL EXEC ('CREATE SCHEMA perf');
GO
IF OBJECT_ID('perf.BenchResult') IS NULL
    CREATE TABLE perf.BenchResult (
        Label       VARCHAR(50)  NOT NULL,
        Scenario    VARCHAR(10)  NOT NULL,
        Run         INT          NOT NULL,
        Reads       BIGINT       NOT NULL,   -- logical reads (trang 8 KB)
        CpuMs       DECIMAL(12,1) NOT NULL,
        ElapsedMs   DECIMAL(12,1) NOT NULL,
        MeasuredAt  DATETIME2(0) NOT NULL DEFAULT (SYSDATETIME())
    );
GO

DECLARE @Label VARCHAR(50) = '$(Label)', @Runs INT = $(Runs);
DELETE perf.BenchResult WHERE Label = @Label;   -- đo lại cùng tên thì ghi đè

DECLARE @Today DATE = CAST(SYSDATETIME() AS DATE);
DECLARE @MonthFrom DATE = DATEADD(MONTH, -1, DATEFROMPARTS(YEAR(@Today), MONTH(@Today), 1));
DECLARE @MonthTo   DATE = EOMONTH(@MonthFrom);
DECLARE @YearFrom  DATE = DATEFROMPARTS(YEAR(@Today), 1, 1);

DECLARE @Scenario TABLE (Code VARCHAR(10) PRIMARY KEY, ProcName SYSNAME, Sql NVARCHAR(MAX));
INSERT @Scenario VALUES
 ('M1', 'rpt_InventoryMovement', CONCAT(N'EXEC dbo.rpt_InventoryMovement @FromDate=''', @MonthFrom, N''', @ToDate=''', @MonthTo, N''';')),
 ('M2', 'rpt_InventoryMovement', CONCAT(N'EXEC dbo.rpt_InventoryMovement @FromDate=''', @MonthFrom, N''', @ToDate=''', @MonthTo, N''', @OwnerCode=''BENCH03'';')),
 ('M3', 'rpt_InventoryMovement', CONCAT(N'EXEC dbo.rpt_InventoryMovement @FromDate=''', @MonthFrom, N''', @ToDate=''', @MonthTo, N''', @WarehouseCode=''BN02'';')),
 ('M4', 'rpt_InventoryMovement', CONCAT(N'EXEC dbo.rpt_InventoryMovement @FromDate=''', @YearFrom,  N''', @ToDate=''', @Today,   N''';')),
 ('S1', 'rpt_StockByLocation',   N'EXEC dbo.rpt_StockByLocation @WarehouseCode=''BN01'';'),
 ('S2', 'rpt_StockByLocation',   N'EXEC dbo.rpt_StockByLocation @OwnerCode=''BENCH03'', @Sku=''B-0007'';'),
 ('E1', 'rpt_ExpiringStock',     N'EXEC dbo.rpt_ExpiringStock @Days=30;'),
 ('E2', 'rpt_ExpiringStock',     N'EXEC dbo.rpt_ExpiringStock @Days=30, @OwnerCode=''BENCH03'';'),
 -- Phân bổ FEFO đơn 3 dòng; tạo đơn + phân bổ trong transaction rồi hủy để lần sau đo lại y hệt
 ('A1', 'sp_AllocateStock', N'
    BEGIN TRAN;
    DECLARE @L dbo.tvp_OrderLines, @No VARCHAR(30);
    INSERT @L VALUES (1, ''B-0007'', 20), (2, ''B-0042'', 20), (3, ''B-0123'', 20);
    EXEC dbo.sp_CreateOutboundOrder @OwnerCode=''BENCH03'', @WarehouseCode=''BN01'',
         @ReceiverName=N''Đo hiệu năng'', @ReceiverPhone=''0900000000'', @DeliveryAddress=N''Hà Nội'',
         @Lines=@L, @OutboundNo=@No OUTPUT;
    EXEC dbo.sp_AllocateStock @OutboundNo=@No;
    ROLLBACK;');

DECLARE @Code VARCHAR(10), @Proc SYSNAME, @Sql NVARCHAR(MAX), @i INT;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Code, ProcName, Sql FROM @Scenario ORDER BY Code;
OPEN c;
FETCH c INTO @Code, @Proc, @Sql;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC sp_executesql @Sql;                       -- làm nóng
    SET @i = 1;
    WHILE @i <= @Runs
    BEGIN
        EXEC sp_executesql @Sql;
        INSERT perf.BenchResult (Label, Scenario, Run, Reads, CpuMs, ElapsedMs)
        SELECT @Label, @Code, @i, s.last_logical_reads,
               s.last_worker_time / 1000.0, s.last_elapsed_time / 1000.0
        FROM sys.dm_exec_procedure_stats s
        WHERE s.database_id = DB_ID() AND s.object_id = OBJECT_ID('dbo.' + @Proc);
        SET @i += 1;
    END
    FETCH c INTO @Code, @Proc, @Sql;
END
CLOSE c; DEALLOCATE c;

/* ---------- W1: chi phí ghi — thêm 100.000 dòng sổ kho (mọi index phải cập nhật theo) ---------- */
DECLARE @t0 DATETIME2(7), @cpu0 INT, @r0 BIGINT;
SET @i = 1;
WHILE @i <= @Runs
BEGIN
    BEGIN TRAN;
    SELECT @t0 = SYSDATETIME(), @cpu0 = cpu_time, @r0 = logical_reads
    FROM sys.dm_exec_requests WHERE session_id = @@SPID;

    INSERT dbo.InventoryLedger (TxnAt, TxnType, OwnerId, ProductId, LotId, LocationId, QtyChange, RefType, RefId, RefNo)
    SELECT TOP (100000) SYSDATETIME(), TxnType, OwnerId, ProductId, LotId, LocationId, QtyChange, RefType, RefId, RefNo
    FROM dbo.InventoryLedger
    WHERE TxnType = 'PICK';

    INSERT perf.BenchResult (Label, Scenario, Run, Reads, CpuMs, ElapsedMs)
    SELECT @Label, 'W1', @i, r.logical_reads - @r0, r.cpu_time - @cpu0,
           DATEDIFF(MICROSECOND, @t0, SYSDATETIME()) / 1000.0
    FROM sys.dm_exec_requests r WHERE r.session_id = @@SPID;

    -- Giữ lại kết quả đo, bỏ 100.000 dòng vừa thêm
    DECLARE @Keep TABLE (Label VARCHAR(50), Scenario VARCHAR(10), Run INT, Reads BIGINT, CpuMs DECIMAL(12,1), ElapsedMs DECIMAL(12,1));
    DELETE @Keep;
    INSERT @Keep SELECT Label, Scenario, Run, Reads, CpuMs, ElapsedMs FROM perf.BenchResult WHERE Label = @Label AND Scenario = 'W1' AND Run = @i;
    ROLLBACK;
    INSERT perf.BenchResult (Label, Scenario, Run, Reads, CpuMs, ElapsedMs) SELECT * FROM @Keep;
    SET @i += 1;
END
GO
