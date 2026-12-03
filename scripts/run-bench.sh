#!/usr/bin/env bash
# Đo hiệu năng trên dữ liệu lớn (database/08_perf). Database sau khi đo là đồ bỏ:
# dựng lại sạch bằng docker compose run --rm db-init.
#
#   docker compose run --rm db-bench [label]                  dựng lại + sinh ~2 triệu dòng + đo (mặc định "baseline")
#   docker compose run --rm db-bench --no-rebuild <label>     đo thêm một phương án trên dữ liệu đã có
set -euo pipefail

SQLCMD=(/opt/mssql-tools18/bin/sqlcmd -S sqlserver -U sa -P "$MSSQL_SA_PASSWORD" -C -b -I -f 65001 -d LogisticsWMS)

if [ "${1:-}" = "--no-rebuild" ]; then
    LABEL="${2:?Thiếu tên phương án}"
else
    LABEL="${1:-baseline}"
    bash /scripts/init-db.sh
    echo "Sinh dữ liệu đo..."
    "${SQLCMD[@]}" -i /database/08_perf/bench_data.sql
fi

echo "Đo phương án: $LABEL"
# Kết quả các báo cáo trả về client: bỏ đi, chỉ giữ số đo trong perf.BenchResult
"${SQLCMD[@]}" -v Label="$LABEL" Runs=5 -i /database/08_perf/bench_reports.sql -o /dev/null
"${SQLCMD[@]}" -W -s ' | ' -i /database/08_perf/bench_summary.sql
