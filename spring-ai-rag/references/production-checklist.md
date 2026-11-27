# Production checklist

Work through each section; tick only what you verified.

## Schema and index

- [ ] Schema created by a Flyway migration; `spring.ai.vectorstore.pgvector.initialize-schema=false`; `remove-existing-vector-store-table=false`.
- [ ] `schema-validation=true` (fails fast on a wrong table) unless a known extra column prevents it.
- [ ] HNSW index exists with the operator class that matches `distance-type` (cosine -> `vector_cosine_ops`).
- [ ] Dimension <= 2000 for `vector` indexes (or `halfvec` by design).
- [ ] HNSW build parameters chosen consciously: defaults `m = 16`, `ef_construction = 64` (pgvector defaults). For larger corpora consider `WITH (m = 16, ef_construction = 128)`; rebuild time grows with both.
- [ ] Query-time recall: `SET hnsw.ef_search = 40` is pgvector's default; raise (e.g. 100) when using filters with low selectivity, because filtering happens after the index scan and can return fewer than topK rows. pgvector 0.8+ also has `hnsw.iterative_scan` for filtered queries (verify your extension version with `\dx`).
- [ ] `ANALYZE vector_store;` after large ingestions; autovacuum enabled.
- [ ] Index on frequently filtered metadata keys (`(metadata->>'source')`, `(metadata->>'tenant')`).
- [ ] Large corpora (1M+ chunks): estimate index memory (`maintenance_work_mem` for builds), consider partitioning by tenant.

## Ingestion

- [ ] Idempotent (hash per source, delete-then-add, bookkeeping row last); a double run changes nothing.
- [ ] Runs outside the request path; startup ingestion behaviour on provider outage is decided (fail or serve existing index).
- [ ] Embedding batch size and retry/backoff match the provider quota.
- [ ] Re-embedding plan for model or dimension changes (versioned table name, switch-over).
- [ ] Corpus reviewed for secrets and personal data before ingestion; `visibility` set on every chunk.

## Retrieval

- [ ] `topK`, `similarityThreshold`, and transformer choices come from properties and are backed by an evaluation report.
- [ ] Every retrieval for a multi-tenant or mixed-visibility corpus applies a server-derived filter. A test proves a restricted chunk is not returned without it.
- [ ] Timeouts: embedding call and DB query have explicit timeouts (`spring.datasource.hikari.connection-timeout`, statement timeout via `SET statement_timeout` or JDBC `queryTimeout`, provider HTTP timeout).
- [ ] Degradation: if the vector store or embedding call fails, the chat still answers (without context) or returns a friendly error - decided and tested. Do not leak raw SQL or provider errors to users.
- [ ] Connection pool sized for concurrent chats + ingestion (`spring.datasource.hikari.maximum-pool-size`).

## Observability

- [ ] Spring AI observations enabled via Micrometer (vector store and embedding observation auto-configurations exist: `spring-ai-autoconfigure-vector-store-observation`, `spring-ai-autoconfigure-model-embedding-observation`, verified artifact names). Do not enable content logging of prompts/completions in production (`spring.ai.chat.client.observations.log-prompt=false`, `log-completion=false`, verified keys, both default false).
- [ ] Custom metrics: retrieval latency, number of documents returned, top score, empty-context rate, sources per answer.
- [ ] Logs never contain document text, embeddings, prompts with retrieved text, or keys.

## Caching

- [ ] Optional: cache query embeddings for identical normalised questions (Caffeine, short TTL). Never cache across tenants without the tenant in the key.
- [ ] Optional: cache full answers only for anonymous, non-personal FAQ-type questions, and invalidate on re-ingestion.

## Security

- [ ] Ingestion endpoints (if any) require admin authorization; no unauthenticated re-index.
- [ ] Filter values are server-derived or allow-listed, never raw user text.
- [ ] Prompt-injection evaluation case passes (grounding-and-guardrails.md).
- [ ] Database credentials come from the environment; `.env` is git-ignored.

## Quality gates in CI

- [ ] Unit + integration tests (fake embeddings, Testcontainers) on every PR.
- [ ] Live evaluation (real embeddings and model) on a schedule or before release; thresholds from evaluation.md; report archived as a build artifact.
