/* =============================================================
   Hủy đơn nhập: Draft hoặc Confirmed → Cancelled (hàng chưa về, tồn kho không đổi).
   Đơn đã nhận hàng (Received, PutAway) không hủy được.
   Đơn hủy vẫn giữ trong bảng, không bao giờ xóa.

   Ví dụ:
     EXEC dbo.sp_CancelInboundOrder @InboundNo = 'IB-20261203-000002',
                                    @Reason    = N'Chủ hàng hoãn giao';

   Chống hai người cùng thao tác: một câu UPDATE có điều kiện trạng thái
   (xem sp_ConfirmInboundOrder).

   Mã lỗi:
     51011  Không tìm thấy đơn nhập
     51012  Đơn không ở trạng thái Draft / Confirmed
     51013  Không có lý do hủy
   ============================================================= */
USE LogisticsWMS;
GO

CREATE OR ALTER PROCEDURE dbo.sp_CancelInboundOrder
    @InboundNo  VARCHAR(30),
    @Reason     NVARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @CurrentStatus VARCHAR(20), @Msg NVARCHAR(2048);

    BEGIN TRY
        IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL
            THROW 51013, N'Phải nhập lý do hủy đơn.', 1;

        UPDATE dbo.InboundOrder
        SET Status = 'Cancelled',
            CancelledAt = SYSDATETIME(),
            CancelReason = LTRIM(RTRIM(@Reason))
        WHERE InboundNo = @InboundNo
          AND Status IN ('Draft', 'Confirmed');

        IF @@ROWCOUNT = 0
        BEGIN
            SELECT @CurrentStatus = Status FROM dbo.InboundOrder WHERE InboundNo = @InboundNo;

            IF @CurrentStatus IS NULL
            BEGIN
                SET @Msg = CONCAT(N'Không tìm thấy đơn nhập ', @InboundNo, N'.');
                THROW 51011, @Msg, 1;
            END

            SET @Msg = CONCAT(N'Đơn ', @InboundNo, N' đang ở trạng thái ', @CurrentStatus,
                              N', chỉ hủy được đơn ở trạng thái Draft hoặc Confirmed.');
            THROW 51012, @Msg, 1;
        END
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        THROW;
    END CATCH
END
GO
