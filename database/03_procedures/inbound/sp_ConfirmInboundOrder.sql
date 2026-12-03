/* =============================================================
   Duyệt đơn nhập: Draft → Confirmed.

   Ví dụ:
     EXEC dbo.sp_ConfirmInboundOrder @InboundNo = 'IB-20261203-000001';

   Chống hai người cùng thao tác: chuyển trạng thái bằng MỘT câu UPDATE có
   điều kiện Status = 'Draft'. SQL Server khóa dòng trong lúc chạy câu này,
   người thứ hai phải chờ, đến lượt thì điều kiện không còn đúng → 0 dòng → báo lỗi.

   Mã lỗi:
     51011  Không tìm thấy đơn nhập
     51012  Đơn không ở trạng thái Draft
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.sp_ConfirmInboundOrder
    @InboundNo  VARCHAR(30)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @CurrentStatus VARCHAR(20), @Msg NVARCHAR(2048);

    BEGIN TRY
        UPDATE dbo.InboundOrder
        SET Status = 'Confirmed',
            ConfirmedAt = SYSDATETIME()
        WHERE InboundNo = @InboundNo
          AND Status = 'Draft';

        IF @@ROWCOUNT = 0
        BEGIN
            -- Không cập nhật được: đọc lại để báo đúng lý do
            SELECT @CurrentStatus = Status FROM dbo.InboundOrder WHERE InboundNo = @InboundNo;

            IF @CurrentStatus IS NULL
            BEGIN
                SET @Msg = CONCAT(N'Không tìm thấy đơn nhập ', @InboundNo, N'.');
                THROW 51011, @Msg, 1;
            END

            SET @Msg = CONCAT(N'Đơn ', @InboundNo, N' đang ở trạng thái ', @CurrentStatus,
                              N', chỉ duyệt được đơn ở trạng thái Draft.');
            THROW 51012, @Msg, 1;
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END
GO
