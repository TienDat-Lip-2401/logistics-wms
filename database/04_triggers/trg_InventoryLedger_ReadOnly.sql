/* =============================================================
   Sổ kho chỉ được THÊM dòng: chặn mọi UPDATE / DELETE, kể cả sửa tay bằng SSMS.
   Ghi sai thì ghi thêm dòng điều chỉnh (ADJUST), giống bút toán điều chỉnh trong kế toán.
   Trigger này chỉ bảo vệ dữ liệu, không làm nghiệp vụ (không cộng trừ tồn).
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER TRIGGER dbo.trg_InventoryLedger_ReadOnly
ON dbo.InventoryLedger
INSTEAD OF UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    THROW 50100, N'Sổ kho chỉ được thêm dòng, không được sửa hoặc xóa. Hãy ghi dòng điều chỉnh (ADJUST).', 1;
END
GO
