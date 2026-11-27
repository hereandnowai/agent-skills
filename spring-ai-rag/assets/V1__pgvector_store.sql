-- Flyway migration: pgvector store for Spring AI PgVectorStore + ingestion bookkeeping.
-- Copy to src/main/resources/db/migration/ and RENUMBER (V1 -> the next free version).
-- Never edit this file after it has been applied; add a new migration instead.
--
-- DIMENSION: replace 768 below with your embedding size. It MUST equal:
--   spring.ai.google.genai.embedding.text.dimensions   (or your provider's equivalent)
--   spring.ai.vectorstore.pgvector.dimensions
-- HNSW/IVFFlat indexes on the `vector` type support at most 2000 dimensions.
--
-- Mirrors the DDL PgVectorStore runs with initialize-schema=true (extensions and table shape verified
-- from the 2.1.0 class; exact column types: verify against the PgVectorStore source for your version).
-- Set spring.ai.vectorstore.pgvector.initialize-schema=false when using this migration.

CREATE EXTENSION IF NOT EXISTS vector;
CREATE EXTENSION IF NOT EXISTS hstore;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

CREATE TABLE IF NOT EXISTS vector_store (
    id        uuid DEFAULT uuid_generate_v4() PRIMARY KEY,
    content   text,
    metadata  json,
    embedding vector(768)   -- <== DIMENSION
);

-- Operator class must match spring.ai.vectorstore.pgvector.distance-type:
--   cosine-distance -> vector_cosine_ops | euclidean-distance -> vector_l2_ops | negative-inner-product -> vector_ip_ops
CREATE INDEX IF NOT EXISTS spring_ai_vector_index
    ON vector_store USING hnsw (embedding vector_cosine_ops);

-- Fast delete-by-source and per-source counts.
CREATE INDEX IF NOT EXISTS vector_store_source_idx
    ON vector_store ((metadata->>'source'));

-- App-owned bookkeeping for idempotent ingestion.
CREATE TABLE IF NOT EXISTS ingested_document (
    source          text PRIMARY KEY,
    sha256          char(64)    NOT NULL,
    chunk_count     integer     NOT NULL,
    embedding_model text        NOT NULL,
    ingested_at     timestamptz NOT NULL DEFAULT now()
);
