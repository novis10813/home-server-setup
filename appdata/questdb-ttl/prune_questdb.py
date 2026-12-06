"""Independent QuestDB time-based TTL partition pruner (stdlib only)."""

from __future__ import annotations

import json
import os
import re
import sys
import urllib.parse
import urllib.request
from datetime import UTC, datetime, timedelta

ALLOWED_TABLES = frozenset({"orderbook", "trades"})
PARTITION_NAME_RE = re.compile(r"^\d{4}-\d{2}-\d{2}(T\d{2})?$")


def parse_config() -> tuple[str, int, int, list[str], bool]:
    host = os.environ.get("QUESTDB_HOST", "questdb")
    port = int(os.environ.get("QUESTDB_REST_PORT", "9000"))
    retention_days = int(os.environ.get("QUESTDB_RETENTION_DAYS", "7"))
    if retention_days < 3:
        raise ValueError(
            f"QUESTDB_RETENTION_DAYS must be >= 3, got {retention_days}"
        )
    raw_tables = os.environ.get("QUESTDB_TTL_TABLES", "orderbook,trades")
    tables = [t.strip() for t in raw_tables.split(",") if t.strip()]
    for table in tables:
        if table not in ALLOWED_TABLES:
            raise ValueError(f"Table '{table}' is not in allowlist {sorted(ALLOWED_TABLES)}")
    dry_run = os.environ.get("DRY_RUN", "false").lower() in {"1", "true", "yes"}
    return host, port, retention_days, tables, dry_run


def questdb_exec(base_url: str, sql: str, timeout: float = 30.0) -> dict:
    query = urllib.parse.urlencode({"query": sql})
    url = f"{base_url}/exec?{query}"
    with urllib.request.urlopen(url, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def parse_questdb_ts(raw: str) -> datetime:
    dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=UTC)
    return dt


def eligible_partitions(
    rows: list[list], cutoff: datetime
) -> list[str]:
    """Return closed partition names whose maxTimestamp is strictly before cutoff."""
    result: list[str] = []
    for row in rows:
        if len(row) < 2:
            continue
        name, max_ts_raw = row[0], row[1]
        if not isinstance(name, str) or not PARTITION_NAME_RE.match(name):
            continue
        if not isinstance(max_ts_raw, str):
            continue
        if parse_questdb_ts(max_ts_raw) < cutoff:
            result.append(name)
    return result


def build_drop_sql(table: str, partition_name: str) -> str:
    if table not in ALLOWED_TABLES:
        raise ValueError(f"Unsupported table: {table}")
    if not PARTITION_NAME_RE.match(partition_name):
        raise ValueError(f"Invalid partition name: {partition_name}")
    return f"ALTER TABLE {table} DROP PARTITION LIST '{partition_name}'"


def main() -> int:
    host, port, retention_days, tables, dry_run = parse_config()
    base_url = f"http://{host}:{port}"
    cutoff = datetime.now(UTC) - timedelta(days=retention_days)
    print(
        f"QuestDB TTL prune starting (tables={tables}, retention_days={retention_days}, "
        f"cutoff={cutoff.isoformat()}, dry_run={dry_run})"
    )

    for table in tables:
        sql = (
            f"SELECT name, maxTimestamp FROM table_partitions('{table}') "
            "WHERE isActive = false ORDER BY minTimestamp ASC"
        )
        data = questdb_exec(base_url, sql)
        rows = data.get("dataset", [])
        to_drop = eligible_partitions(rows, cutoff)
        if not to_drop:
            print(f"[{table}] No expired partitions before {cutoff.isoformat()}")
            continue
        for partition_name in to_drop:
            drop_sql = build_drop_sql(table, partition_name)
            if dry_run:
                print(f"[{table}] DRY_RUN: {drop_sql}")
            else:
                questdb_exec(base_url, drop_sql, timeout=60.0)
                print(f"[{table}] Dropped partition {partition_name}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
