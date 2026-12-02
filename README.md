# Logistics WMS — Quản lý kho và vận chuyển trên SQL Server

Hệ thống cho đơn vị logistics (3PL): lưu kho hộ nhiều chủ hàng, quản lý hàng theo vị trí – lô – hạn dùng,
nhập/xuất kho, vận chuyển, thu hộ COD và tính phí dịch vụ.
Logic nghiệp vụ cốt lõi viết bằng T-SQL (stored procedure, transaction, trigger, báo cáo).

## Chức năng
TODO

## Thiết kế
TODO — xem [docs/erd.md](docs/erd.md), [docs/business-flows.md](docs/business-flows.md)

## Cấu trúc thư mục
```
database/
  00_create_database.sql   Tạo database
  01_tables/               Danh mục, nhập, xuất, tồn kho, vận chuyển, tài chính
  02_types/                Table-valued type
  03_procedures/           inbound / outbound / inventory / transport / billing
  04_triggers/             Audit log, chặn sửa kỳ đã khóa
  05_reports/              Báo cáo
  06_seed/                 Dữ liệu mẫu
  07_tests/                Kịch bản kiểm thử
  run_all.sql              Chạy toàn bộ theo thứ tự
docs/                      ERD, luồng nghiệp vụ
```

## Cách chạy
```
cd database
sqlcmd -S localhost -E -i run_all.sql
```
