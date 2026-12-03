/* =============================================================
   Tổng hợp kết quả đo (perf.BenchResult): trung vị của các lần chạy,
   so mỗi phương án với phương án 'baseline'.
     M1..M4  rpt_InventoryMovement   S1, S2  rpt_StockByLocation
     E1, E2  rpt_ExpiringStock       A1      sp_AllocateStock
     W1      thêm 100.000 dòng sổ kho (chi phí ghi)
   ============================================================= */
USE LogisticsWMS;
GO
SET NOCOUNT ON;

;WITH Med AS (
    SELECT DISTINCT Label, Scenario,
           PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY Reads)     OVER (PARTITION BY Label, Scenario) AS Reads,
           PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY CpuMs)     OVER (PARTITION BY Label, Scenario) AS CpuMs,
           PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY ElapsedMs) OVER (PARTITION BY Label, Scenario) AS ElapsedMs,
           MIN(MeasuredAt) OVER (PARTITION BY Label) AS LabelAt
    FROM perf.BenchResult
)
SELECT m.Label, m.Scenario,
       CAST(m.Reads AS BIGINT)             AS Reads,
       CAST(m.CpuMs AS DECIMAL(10,1))      AS CpuMs,
       CAST(m.ElapsedMs AS DECIMAL(10,1))  AS ElapsedMs,
       CASE WHEN b.Reads > 0 THEN CAST(m.Reads * 100.0 / b.Reads AS DECIMAL(7,1)) END         AS [Reads%],
       CASE WHEN b.ElapsedMs > 0 THEN CAST(m.ElapsedMs * 100.0 / b.ElapsedMs AS DECIMAL(7,1)) END AS [Elapsed%]
FROM Med m
LEFT JOIN Med b ON b.Label = 'baseline' AND b.Scenario = m.Scenario
ORDER BY m.Scenario, m.LabelAt;

-- Kích thước index của 2 bảng tồn kho
SELECT OBJECT_NAME(i.object_id) AS TableName, i.name AS IndexName, i.type_desc,
       SUM(ps.used_page_count) * 8 / 1024 AS UsedMB, SUM(ps.row_count) AS [Rows]
FROM sys.indexes i
JOIN sys.dm_db_partition_stats ps ON ps.object_id = i.object_id AND ps.index_id = i.index_id
WHERE i.object_id IN (OBJECT_ID('dbo.InventoryLedger'), OBJECT_ID('dbo.InventoryBalance'))
GROUP BY i.object_id, i.name, i.type_desc
ORDER BY TableName, i.name;
GO
