#!/usr/bin/env bash
# Read-only health check of a pgvector store populated by Spring AI.
#
# Prints: pgvector version, chunks per source, stored embedding dimensions, vector indexes,
# bookkeeping rows (if the ingested_document table exists), and a dimension check.
#
# Usage (from the directory that contains compose.yaml):
#   scripts/ingest-check.sh [expected_dimensions]
#
# Environment overrides:
#   SERVICE (default: db)      docker compose service name
#   DB_USER (default: app)     database user
#   DB_NAME (default: app)     database name
#   TABLE   (default: vector_store)
#
# Only SELECT statements are executed. Nothing is modified.

set -euo pipefail

SERVICE="${SERVICE:-db}"
DB_USER="${DB_USER:-app}"
DB_NAME="${DB_NAME:-app}"
TABLE="${TABLE:-vector_store}"
EXPECTED_DIMS="${1:-}"

if [[ ! "$TABLE" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]]; then
  echo "TABLE must be a plain identifier" >&2
  exit 2
fi

psql_q() {
  docker compose exec -T "$SERVICE" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -X -q -c "$1"
}
psql_scalar() {
  docker compose exec -T "$SERVICE" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -X -q -t -A -c "$1"
}

echo "== pgvector extension"
psql_q "SELECT extname, extversion FROM pg_extension WHERE extname IN ('vector','hstore','uuid-ossp') ORDER BY 1;"

echo "== chunks per source ($TABLE)"
psql_q "SELECT coalesce(metadata->>'source','<missing source>') AS source, count(*) AS chunks
        FROM $TABLE GROUP BY 1 ORDER BY 2 DESC, 1;"

echo "== stored embedding dimensions"
psql_q "SELECT vector_dims(embedding) AS dims, count(*) AS rows FROM $TABLE GROUP BY 1 ORDER BY 1;"

echo "== indexes on $TABLE"
psql_q "SELECT indexname, indexdef FROM pg_indexes WHERE tablename = '$TABLE' ORDER BY 1;"

if [[ "$(psql_scalar "SELECT to_regclass('public.ingested_document') IS NOT NULL;")" == "t" ]]; then
  echo "== ingestion bookkeeping (ingested_document)"
  psql_q "SELECT source, chunk_count, embedding_model, ingested_at FROM ingested_document ORDER BY source;"
  echo "== bookkeeping vs stored chunk counts (mismatches only)"
  psql_q "SELECT d.source, d.chunk_count AS recorded, count(v.id) AS stored
          FROM ingested_document d LEFT JOIN $TABLE v ON v.metadata->>'source' = d.source
          GROUP BY d.source, d.chunk_count HAVING d.chunk_count <> count(v.id) ORDER BY 1;"
fi

missing_source="$(psql_scalar "SELECT count(*) FROM $TABLE WHERE metadata->>'source' IS NULL;")"
if [[ "$missing_source" != "0" ]]; then
  echo "WARN: $missing_source chunk(s) have no 'source' metadata (citations and delete-by-source will not work)."
fi

if [[ -n "$EXPECTED_DIMS" ]]; then
  bad="$(psql_scalar "SELECT count(*) FROM $TABLE WHERE vector_dims(embedding) <> $((EXPECTED_DIMS));")"
  if [[ "$bad" == "0" ]]; then
    echo "OK: every embedding has $EXPECTED_DIMS dimensions."
  else
    echo "FAIL: $bad embedding(s) do not have $EXPECTED_DIMS dimensions." >&2
    exit 1
  fi
fi
