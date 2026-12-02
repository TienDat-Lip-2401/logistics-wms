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
scripts/init-db.sh         Dựng database trong Docker
docker-compose.yml         SQL Server 2022 + tự động dựng database
```

## Cách chạy (Docker)

Yêu cầu: Docker Desktop.

```bash
cp .env.example .env                  # rồi đổi MSSQL_SA_PASSWORD
docker compose up -d                  # khởi động SQL Server + dựng database + dữ liệu mẫu
```

| Lệnh | Tác dụng |
|---|---|
| `docker compose run --rm db-init` | Dựng lại database từ đầu sau khi sửa script (xóa dữ liệu cũ) |
| `docker compose logs db-init` | Xem kết quả lần dựng database gần nhất |
| `docker compose down` | Tắt, giữ dữ liệu |
| `docker compose down -v` | Tắt và xóa sạch dữ liệu |

Kết nối bằng SSMS / Azure Data Studio:
- Server: `localhost,1433`
- Authentication: SQL Server Authentication — user `sa`, mật khẩu trong `.env`
- Bật **Trust server certificate**

## Cách chạy (không dùng Docker)

```bash
cd database                           # bắt buộc: :r trong run_all.sql dùng đường dẫn tương đối
sqlcmd -S "(localdb)\MSSQLLocalDB" -E -i run_all.sql
```
