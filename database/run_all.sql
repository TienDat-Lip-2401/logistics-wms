/* =============================================================
   Chạy toàn bộ script theo thứ tự.
   SSMS: bật Query > SQLCMD Mode, hoặc: sqlcmd -S localhost -E -i run_all.sql
   ============================================================= */
-- sqlcmd mặc định QUOTED_IDENTIFIER OFF; cột tính toán PERSISTED, filtered index
-- và procedure dùng chúng bắt buộc ON (SSMS mặc định đã ON)
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

:r 00_create_database.sql

:r 01_tables/01_master_data.sql
:r 01_tables/02_inbound.sql
:r 01_tables/03_outbound.sql
:r 01_tables/04_inventory.sql
:r 01_tables/05_transport.sql
:r 01_tables/06_billing.sql

:r 02_types/tvp_OrderLines.sql
:r 02_types/tvp_ReceiptLines.sql
:r 02_types/tvp_PutAwayLines.sql

:r 03_procedures/inbound/sp_CreateInboundOrder.sql
:r 03_procedures/inbound/sp_ConfirmInboundOrder.sql
:r 03_procedures/inbound/sp_CancelInboundOrder.sql
:r 03_procedures/inbound/sp_PutAway.sql
:r 03_procedures/inbound/sp_ReceiveGoods.sql

:r 03_procedures/outbound/sp_AllocateStock.sql
:r 03_procedures/outbound/sp_CancelOutboundOrder.sql
:r 03_procedures/outbound/sp_ConfirmPick.sql
:r 03_procedures/outbound/sp_CreateOutboundOrder.sql

:r 03_procedures/inventory/sp_StockCount.sql
:r 03_procedures/inventory/sp_TransferStock.sql

:r 03_procedures/transport/sp_ConfirmDelivery.sql
:r 03_procedures/transport/sp_CreateTrip.sql
:r 03_procedures/transport/sp_UpdateShipmentStatus.sql

:r 03_procedures/billing/sp_CalculateStorageFee.sql
:r 03_procedures/billing/sp_ClosePeriod.sql
:r 03_procedures/billing/sp_ReconcileCOD.sql

:r 04_triggers/trg_InventoryLedger_ReadOnly.sql
:r 04_triggers/trg_AuditLog.sql
:r 04_triggers/trg_BlockClosedPeriod.sql

:r 05_reports/rpt_CODOutstanding.sql
:r 05_reports/rpt_ExpiringStock.sql
:r 05_reports/rpt_InventoryMovement.sql
:r 05_reports/rpt_OnTimeDelivery.sql
:r 05_reports/rpt_RevenueByOwner.sql
:r 05_reports/rpt_StockByLocation.sql
:r 05_reports/rpt_WarehouseUtilization.sql

:r 06_seed/seed_data.sql
