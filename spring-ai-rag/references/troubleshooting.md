# Troubleshooting

Find the symptom, check the cause in order, apply the fix, then re-run the failing gate.

| Symptom | Likely cause | Fix |
|---|---|---|
| `expected 768 dimensions, not 3072` (or similar) on insert | Embedding model returns a different size than the `vector(N)` column | Set `spring.ai.google.genai.embedding.text.dimensions` to N; confirm with the startup dimension check; if the column is wrong, write a new migration (never edit an applied one). |
| `different vector dimensions` on search | Rows embedded with an older model/dimension | Re-embed everything (embeddings.md, "Changing the embedding model"). |
| `type "vector" does not exist` | Extension not created, or created in another schema/database | Migration must run `CREATE EXTENSION IF NOT EXISTS vector` in the same database; on managed Postgres, enable the extension in the provider console first. |
| `permission denied to create extension` | Migration user is not superuser/owner | Create the extension once as an admin; keep `IF NOT EXISTS` in the migration. |
| `column cannot have more than 2000 dimensions for hnsw index` | 3072-dim embeddings with an HNSW index on `vector` | Use 768/1536 dims, or `halfvec`. |
| Retrieval returns nothing | `similarityThreshold` too high for this embedding model; or filter excludes everything; or ingestion never ran | Run the search with `similarityThresholdAll()` and print scores; check the filter against `SELECT metadata FROM vector_store LIMIT 5`; run `scripts/ingest-check.sh`. |
| Retrieval returns fewer than topK with a filter | HNSW scans `ef_search` candidates then filters | Raise `hnsw.ef_search`, use iterative scan (pgvector 0.8+), or add a partial index per tenant. |
| Retrieval always returns the same irrelevant chunks | Threshold 0.0 with a tiny corpus; or very short chunks that are generic | Set a threshold from the evaluation; drop chunks under ~20 tokens; prefix section titles into chunk text. |
| Duplicate chunks after restart | Random ids plus no delete-by-source | Deterministic UUID ids (`UUID.nameUUIDFromBytes`) and delete-then-add per source; bookkeeping table. |
| `invalid input syntax for type uuid` | Custom ids are not UUIDs while `id-type=uuid` | Generate UUIDs, or set `id-type=text` and a `text` id column (migration + property together). |
| Delete by filter deletes nothing | Metadata key name differs (`source` vs `file_name`), or value is a path variant | Normalise `source` at ingestion; check `SELECT DISTINCT metadata->>'source' FROM vector_store`. |
| First query after startup is slow | Cold connection pool, HNSW pages not in cache, provider TLS handshake | Warm up with one embedding + one search at startup (after readiness), size the pool, keep the DB on the same network. |
| Wrong ranking with euclidean/inner product | `distance-type` and index opclass do not match | Match them (pgvector-schema-flyway.md table); rebuild the index. |
| Follow-up questions retrieve poorly | Searching the raw follow-up text | `CompressionQueryTransformer`; verify `Query.history()` is non-empty on turn 2. |
| `CompressionQueryTransformer` recursion or very slow | Its `ChatClient.Builder` already contains the RAG advisor | Use `ChatClient.builder(chatModel)` (clean builder). |
| The answer ignores the context | Template places context after the question, chunks too long, or high temperature | Put context before the question, cap total context tokens, lower temperature, use the grounding template. |
| The model says "based on the context provided..." | Default augmenter wording | Custom template with "Do not mention passages or context". |
| No `sources` in the stream | Using `.stream().content()` (drops context), or reading the wrong key | Use `.stream().chatClientResponse()` and `RetrievalAugmentationAdvisor.DOCUMENT_CONTEXT`. |
| `ClassNotFoundException` for a reader | Reader artifact missing | Add the reader artifact (dependencies.md); check its class name with `javap`. |
| Two `EmbeddingModel` beans, startup fails | Several model starters on the classpath | Set `spring.ai.model.embedding=<provider>` or mark one bean `@Primary`. |
| Startup fails in tests with "API key not set" | Real provider auto-configuration active in test context | Provide a dummy key property and a `@Primary` fake `EmbeddingModel`; disable startup checks/ingestion by property. |
| Testcontainers cannot start | Docker not running, or image not pulled offline | Start Docker; pre-pull `pgvector/pgvector:pg17`. |
| `PostgreSQLContainer` import does not compile | Testcontainers 2.x moved the class | Use the package of the `testcontainers-postgresql` 2.x jar (`javap` / IDE), not `org.testcontainers.containers`. |
| HTTP 429 from the embedding API during ingestion | Batch too large / free-tier quota | Smaller batches, backoff, run ingestion off-peak. |

## Diagnostic SQL (read-only)

```sql
-- chunks per source
SELECT metadata->>'source' AS source, count(*) FROM vector_store GROUP BY 1 ORDER BY 2 DESC;
-- embedding dimension actually stored
SELECT vector_dims(embedding) AS dims, count(*) FROM vector_store GROUP BY 1;
-- index definition
SELECT indexdef FROM pg_indexes WHERE tablename = 'vector_store';
-- pgvector version
SELECT extversion FROM pg_extension WHERE extname = 'vector';
-- nearest neighbours for a stored chunk (sanity check of the index)
SELECT metadata->>'source', 1 - (embedding <=> (SELECT embedding FROM vector_store LIMIT 1)) AS similarity
FROM vector_store ORDER BY embedding <=> (SELECT embedding FROM vector_store LIMIT 1) LIMIT 5;
```
`scripts/ingest-check.sh` runs the first two for you.
