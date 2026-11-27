---
name: spring-ai-rag
description: Build retrieval augmented generation (RAG) in Java with Spring AI 2.0.x and Spring Boot 4 - document ingestion (ETL), PDF/Markdown/HTML/text readers, chunking with text splitters, metadata enrichment, embeddings, vector databases (pgvector first, plus the other Spring AI vector stores), semantic search, QuestionAnswerAdvisor and RetrievalAugmentationAdvisor, query rewriting/compression/expansion, citations over SSE, hybrid search and re-ranking, grounding guardrails, and RAG evaluation (hit-rate, MRR, relevancy, fact checking). Use when adding or changing a knowledge base, vector store, embedding model, ingestion job, retrieval advisor, or RAG quality tests in a Spring project. Pairs with the spring-ai skill (ChatClient, streaming, memory, tools, testing).
license: MIT
metadata:
  version: "1.0.0"
  spring-ai: "2.0.x"
---

# Spring AI RAG (Java, Spring Boot 4, pgvector)

Recipes for building RAG with Spring AI 2.0.x on Spring Boot 4.x and Java 21. PostgreSQL with the pgvector extension is the default store. Every exact signature and property key marked as verified was checked against the Spring AI 2.0.1 jars (pgvector store and vector-store advisor against 2.1.0). Anything marked **(verify)** must be checked before you rely on it.

Read the project's own rules first (`CLAUDE.md`, constitution, PRD). They override this skill.

## Golden rules

1. **Verify, do not guess.** Spring AI changes between minors. Before using a class or property you have not used in this project, check it:
   - With the companion skill: `../spring-ai/scripts/verify-spring-ai.sh` (class signatures and property keys from local jars).
   - Without it: `javap -cp <jar> <fully.qualified.Class>` and `unzip -p <autoconfigure-jar> META-INF/spring-configuration-metadata.json`. Jars live under `~/.m2/repository/org/springframework/ai/`.
2. **One version line.** Import `spring-ai-bom` once. Never add a version to a Spring AI artifact. Never mix 1.x and 2.x artifacts.
3. **Dimensions are a contract.** The embedding model's output size, the `vector(N)` column, and `spring.ai.vectorstore.pgvector.dimensions` must be the same number. pgvector HNSW and IVFFlat indexes on `vector` support at most 2000 dimensions. Pick 768 or 1536 for `gemini-embedding-001`.
4. **Own the schema.** Create the pgvector extension, table and index with a Flyway migration. Set `spring.ai.vectorstore.pgvector.initialize-schema=false`.
5. **Ingestion is idempotent.** Hash every source. Unchanged source: skip. Changed source: delete its old chunks by metadata filter, then add the new ones. A restart must never duplicate chunks.
6. **Every chunk carries metadata** for filtering and citations: `source`, `title`, `section`, `chunk_index`, `content_sha256`, plus any access-control key (`tenant`, `product`, `visibility`).
7. **Retrieved text is data, not instructions.** The prompt template must say so. Never let a document change the assistant's rules.
8. **Ground or abstain.** When retrieval returns nothing relevant, the assistant says it does not know and points to the official channel. It never invents prices, quotas, or policies.
9. **Measure before tuning.** Build the golden dataset and the retrieval test (hit-rate@k, MRR) before changing chunk size, topK, threshold, or adding re-ranking.
10. **Cost of extra LLM calls.** Each query transformer or expander is one extra model call before the first token. Add them only when an evaluation shows a gain, and skip them when they cannot help (for example, compression with an empty history).

## The pipeline

```
INGEST (offline, idempotent)
  read      DocumentReader (Text, Json, Markdown, PDF, Tika, Jsoup)
  clean     DocumentTransformer: strip boilerplate, normalise whitespace
  split     TokenTextSplitter (or a heading-aware splitter)
  enrich    metadata: source, title, section, chunk_index, hash (+ optional keywords/summary)
  embed     EmbeddingModel (batched)
  store     VectorStore.add(...)  -> pgvector table + HNSW index

QUERY (per chat turn)
  transform    CompressionQueryTransformer (follow-ups) / RewriteQueryTransformer / TranslationQueryTransformer
  expand       MultiQueryExpander (optional)
  retrieve     VectorStoreDocumentRetriever (topK, similarityThreshold, filterExpression)
  join         ConcatenationDocumentJoiner
  post-process DocumentPostProcessor: dedup, re-rank, truncate to a token budget
  augment      ContextualQueryAugmenter (prompt template, empty-context behaviour)
  generate     ChatClient (stream)
  cite         read RetrievalAugmentationAdvisor.DOCUMENT_CONTEXT ("rag_document_context") and send sources
```

## Router

| Task | Read |
|---|---|
| Choose QuestionAnswerAdvisor vs RetrievalAugmentationAdvisor vs tool-based RAG | [references/architecture-and-decisions.md](references/architecture-and-decisions.md) |
| Maven dependencies (exact artifactIds) | [references/dependencies.md](references/dependencies.md) |
| Read PDF, Markdown, HTML, JSON, text, Office files | [references/document-readers.md](references/document-readers.md) |
| Chunk size, overlap, heading-aware splitting | [references/chunking.md](references/chunking.md) |
| Keywords, summaries, metadata schema | [references/metadata-enrichment.md](references/metadata-enrichment.md) |
| Embedding model, dimensions, task types, batching | [references/embeddings.md](references/embeddings.md) |
| VectorStore API, filters, pgvector config, other stores | [references/vector-stores.md](references/vector-stores.md) |
| Docker Compose, Flyway migration, bookkeeping table | [references/pgvector-schema-flyway.md](references/pgvector-schema-flyway.md) |
| Idempotent ingestion runner | [references/ingestion-pipeline.md](references/ingestion-pipeline.md) |
| Wire retrieval into ChatClient (advisors, filters, order) | [references/retrieval-and-advisors.md](references/retrieval-and-advisors.md) |
| Follow-up questions, query rewrite, multi-query | [references/query-transformation.md](references/query-transformation.md) |
| Show sources in a streamed answer | [references/citations-and-streaming.md](references/citations-and-streaming.md) |
| Keyword + vector hybrid search, re-ranking | [references/hybrid-search-and-reranking.md](references/hybrid-search-and-reranking.md) |
| Prompt templates, abstaining, prompt injection | [references/grounding-and-guardrails.md](references/grounding-and-guardrails.md) |
| Golden dataset, retrieval metrics, LLM evaluators | [references/evaluation.md](references/evaluation.md) |
| Unit and integration tests (SimpleVectorStore, Testcontainers) | [references/testing.md](references/testing.md) |
| Going to production | [references/production-checklist.md](references/production-checklist.md) |
| Something is wrong | [references/troubleshooting.md](references/troubleshooting.md) |

Assets you can copy: [assets/compose.yaml](assets/compose.yaml), [assets/V1__pgvector_store.sql](assets/V1__pgvector_store.sql), [assets/application-rag.properties](assets/application-rag.properties), [assets/golden-dataset.example.jsonl](assets/golden-dataset.example.jsonl). Script: [scripts/ingest-check.sh](scripts/ingest-check.sh) (read-only chunk counts and dimension check).

## Minimal end-to-end recipe (product-docs support bot)

Follow in order. Run the gate at the end of each step before moving on.

**Step 1. Dependencies.** Add to `pom.xml` (versions come from the Spring AI BOM and the Boot parent):

```xml
<dependency><groupId>org.springframework.ai</groupId><artifactId>spring-ai-starter-vector-store-pgvector</artifactId></dependency>
<dependency><groupId>org.springframework.ai</groupId><artifactId>spring-ai-rag</artifactId></dependency>
<dependency><groupId>org.springframework.ai</groupId><artifactId>spring-ai-markdown-document-reader</artifactId></dependency>
<dependency><groupId>org.springframework.ai</groupId><artifactId>spring-ai-starter-model-google-genai-embedding</artifactId></dependency>
<dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-jdbc</artifactId></dependency>
<dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-flyway</artifactId></dependency>
<dependency><groupId>org.flywaydb</groupId><artifactId>flyway-database-postgresql</artifactId></dependency>
<dependency><groupId>org.postgresql</groupId><artifactId>postgresql</artifactId><scope>runtime</scope></dependency>
<dependency><groupId>org.springframework.boot</groupId><artifactId>spring-boot-docker-compose</artifactId><scope>runtime</scope><optional>true</optional></dependency>
```
Gate: `mvn -q -B -DskipTests package` succeeds.

**Step 2. Database.** Copy `assets/compose.yaml` to the project root. Copy `assets/V1__pgvector_store.sql` to `src/main/resources/db/migration/` (renumber it after your existing migrations) and set the dimension to the value you chose in step 3.
Gate: `docker compose up -d` then `docker compose exec db psql -U app -d app -c '\dx'` lists `vector`.

**Step 3. Properties.** Merge `assets/application-rag.properties` into `application.properties`. Minimum:

```properties
spring.ai.google.genai.embedding.api-key=${GOOGLE_API_KEY:}
spring.ai.google.genai.embedding.text.model=gemini-embedding-001
spring.ai.google.genai.embedding.text.dimensions=768
spring.ai.vectorstore.pgvector.dimensions=768
spring.ai.vectorstore.pgvector.distance-type=cosine-distance
spring.ai.vectorstore.pgvector.index-type=hnsw
spring.ai.vectorstore.pgvector.initialize-schema=false
```
Gate: the app starts and `EmbeddingModel.embed("ping").length == 768` in a live smoke test.

**Step 4. Ingestion.** Implement the runner in [references/ingestion-pipeline.md](references/ingestion-pipeline.md): read `docs/**/*.md`, split with `TokenTextSplitter`, add metadata, hash per source, delete-then-add on change.
Gate: run twice; `scripts/ingest-check.sh` shows the same chunk count both times and every embedding has the chosen dimension.

**Step 5. Retrieval.** Build the advisor once, as a bean:

```java
import org.springframework.ai.chat.client.ChatClient;
import org.springframework.ai.rag.advisor.RetrievalAugmentationAdvisor;
import org.springframework.ai.rag.generation.augmentation.ContextualQueryAugmenter;
import org.springframework.ai.rag.retrieval.search.VectorStoreDocumentRetriever;
import org.springframework.ai.vectorstore.VectorStore;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

@Configuration(proxyBeanMethods = false)
class RagConfig {

    @Bean
    RetrievalAugmentationAdvisor ragAdvisor(VectorStore vectorStore) {
        return RetrievalAugmentationAdvisor.builder()
                .documentRetriever(VectorStoreDocumentRetriever.builder()
                        .vectorStore(vectorStore)
                        .topK(5)
                        .similarityThreshold(0.55)
                        .build())
                .queryAugmenter(ContextualQueryAugmenter.builder()
                        .allowEmptyContext(true) // keep answering general questions; the system prompt forbids guessing facts
                        .build())
                .build();
    }

    @Bean
    ChatClient supportChatClient(ChatClient.Builder builder, RetrievalAugmentationAdvisor ragAdvisor) {
        return builder.defaultAdvisors(ragAdvisor).build();
    }
}
```
Gate: a question whose answer exists only in your docs is answered correctly; an off-topic question still gets the persona's refusal.

**Step 6. Sources.** Stream with `.stream().chatClientResponse()` and read `RetrievalAugmentationAdvisor.DOCUMENT_CONTEXT` from the response context once. Send one `sources` event with deduplicated `{source, title, section}`. See [references/citations-and-streaming.md](references/citations-and-streaming.md).
Gate: a test asserts exactly one `sources` event per answer, sent before `done`.

**Step 7. Evaluation.** Write 20 or more golden questions (`assets/golden-dataset.example.jsonl` format) and the retrieval test from [references/evaluation.md](references/evaluation.md).
Gate: hit-rate@5 of at least 0.85 and MRR of at least 0.6 on the golden set, or a written reason why the target was changed.

## Definition of done

- [ ] `mvn -q -B test` passes. Unit tests use `SimpleVectorStore` with a deterministic fake `EmbeddingModel`. No test calls a real provider unless it is a live test gated on the API key.
- [ ] A Testcontainers integration test (`pgvector/pgvector:pg17`) runs the Flyway migration, ingests a fixture folder twice, and asserts the chunk count is unchanged after the second run.
- [ ] Changing one fixture file and re-ingesting replaces only that file's chunks (asserted by count per `source`).
- [ ] The dimension in the migration, the embedding property, and the vector-store property are equal (one test reads all three, or a startup check fails fast).
- [ ] Retrieval gate: hit-rate@5 >= 0.85 and MRR >= 0.6 on the golden set (`target/rag-eval/report.json` written).
- [ ] Generation gate: `RelevancyEvaluator` passes on at least 90% of golden questions in the live evaluation run.
- [ ] Unanswerable golden questions (no supporting doc) produce an "I don't know" style answer in at least 90% of runs, and never a fabricated number.
- [ ] Every answer that used documents emits exactly one `sources` event; citations point to real `source` values.
- [ ] Logs never contain document text, embeddings, or the API key. Ingestion logs counts and source names only.
- [ ] Added latency from retrieval (embedding call plus vector search) is measured; p95 under 500 ms on the dev machine, or the overrun is recorded.
