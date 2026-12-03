#!/usr/bin/env bash
# Chạy bộ kiểm thử: dựng lại database sạch → nạp bộ kiểm thử → chạy từng nhóm → tổng kết.
# Có kiểm thử thất bại thì thoát với mã lỗi khác 0.
# Cách chạy: docker compose run --rm db-test
set -euo pipefail

SQLCMD=(/opt/mssql-tools18/bin/sqlcmd -S sqlserver -U sa -P "$MSSQL_SA_PASSWORD" -C -b -I -f 65001 -d LogisticsWMS)
T=/database/07_tests

# 1. Database sạch: procedure tự COMMIT và sổ kho không cho xóa → không dọn dữ liệu thử bằng ROLLBACK được
bash /scripts/init-db.sh

# 2. Bộ kiểm thử và các nhóm chạy tuần tự
"${SQLCMD[@]}" -i "$T/00_test_framework.sql"
"${SQLCMD[@]}" -i "$T/test_inbound_flow.sql"
"${SQLCMD[@]}" -i "$T/test_fefo_allocation.sql"
"${SQLCMD[@]}" -i "$T/test_outbound_flow.sql"
"${SQLCMD[@]}" -i "$T/test_reports.sql"

# 3. Tranh chấp: hai phiên sqlcmd chạy song song
"${SQLCMD[@]}" -v Part=setup -i "$T/test_concurrent_allocation.sql"
"${SQLCMD[@]}" -v Part=session1 -i "$T/test_concurrent_allocation.sql" &
S1=$!
"${SQLCMD[@]}" -v Part=session2 -i "$T/test_concurrent_allocation.sql" &
S2=$!
wait "$S1"
wait "$S2"
"${SQLCMD[@]}" -v Part=verify -i "$T/test_concurrent_allocation.sql"

# 4. Bất biến tồn kho trên toàn bộ dữ liệu vừa sinh ra
"${SQLCMD[@]}" -i "$T/test_inventory_balance.sql"

# 5. Tổng kết (báo lỗi nếu có kiểm thử thất bại)
"${SQLCMD[@]}" -W -s ' | ' -Q "EXEC test.Summary"
