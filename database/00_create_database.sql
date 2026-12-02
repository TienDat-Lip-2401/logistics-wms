/* =============================================================
   Tạo lại database LogisticsWMS từ đầu (môi trường phát triển).
   Chỉ xóa đúng database LogisticsWMS, không đụng database khác.
   ============================================================= */
USE master;
GO

IF DB_ID(N'LogisticsWMS') IS NOT NULL
BEGIN
    -- Ngắt các kết nối đang mở (SSMS...) để xóa được database
    ALTER DATABASE LogisticsWMS SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE LogisticsWMS;
END
GO

CREATE DATABASE LogisticsWMS;
GO

USE LogisticsWMS;
GO
