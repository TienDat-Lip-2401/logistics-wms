#!/usr/bin/env bash
# Dựng lại database LogisticsWMS từ database/run_all.sql.
set -euo pipefail

# :r trong run_all.sql dùng đường dẫn tương đối nên phải chạy từ thư mục database
cd /database
/opt/mssql-tools18/bin/sqlcmd -S sqlserver -U sa -P "$MSSQL_SA_PASSWORD" -C -b -m 1 -i run_all.sql

echo "LogisticsWMS: database ready"
