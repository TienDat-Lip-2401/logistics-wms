#!/usr/bin/env bash
# Dựng lại database LogisticsWMS từ database/run_all.sql.
set -euo pipefail

SQLCMD=(/opt/mssql-tools18/bin/sqlcmd -S sqlserver -U sa -P "$MSSQL_SA_PASSWORD" -C -b)

# Healthcheck báo "khỏe" trước khi các database khôi phục xong sau khi khởi động lại.
# Phải chờ mọi database ONLINE, nếu không lệnh DROP DATABASE lỗi giữa chừng và để lại file .mdf mồ côi.
for i in $(seq 1 30); do
    pending=$("${SQLCMD[@]}" -h -1 -W -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.databases WHERE state_desc <> 'ONLINE'")
    if [ "$pending" = "0" ]; then
        break
    fi
    echo "Chờ $pending database khôi phục xong... ($i/30)"
    sleep 2
done
if [ "$pending" != "0" ]; then
    echo "Database chưa ONLINE sau 60 giây, dừng." >&2
    exit 1
fi

# :r trong run_all.sql dùng đường dẫn tương đối nên phải chạy từ thư mục database
cd /database
"${SQLCMD[@]}" -m 1 -i run_all.sql

echo "LogisticsWMS: database ready"
