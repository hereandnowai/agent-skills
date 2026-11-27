# Embeddings

## The EmbeddingModel API (verified, 2.0.1, `org.springframework.ai.embedding`)

```java
float[] embed(String text);                                   // default method
float[] embed(Document document);                             // abstract
List<float[]> embed(List<String> texts);                      // default
List<float[]> embed(List<Document> docs, EmbeddingOptions options, BatchingStrategy batching); // default
EmbeddingResponse embedForResponse(List<String> texts);       // default
EmbeddingResponse call(EmbeddingRequest request);             // abstract
int dimensions();                                             // default; may call the provider once to find out
```
Supporting types (verified): `EmbeddingRequest(List<String>, EmbeddingOptions)`, `EmbeddingResponse(List<Embedding>)`, `Embedding(float[], Integer index)`, `TokenCountBatchingStrategy()` and `TokenCountBatchingStrategy(EncodingType, int maxInputTokenCount, double reservePercentage)`.

You rarely call `EmbeddingModel` directly: `VectorStore.add(...)` embeds documents, and `similaritySearch(...)` embeds the query. Call it directly for the startup dimension check and for tests.

## Google GenAI embeddings (AI Studio API key)

Starter: `spring-ai-starter-model-google-genai-embedding`. Property keys (verified in the 2.0.1 autoconfigure metadata):

```properties
spring.ai.google.genai.embedding.api-key=${GOOGLE_API_KEY:}
spring.ai.google.genai.embedding.text.model=gemini-embedding-001
spring.ai.google.genai.embedding.text.dimensions=768
spring.ai.google.genai.embedding.text.task-type=RETRIEVAL_DOCUMENT
# Also present: spring.ai.google.genai.embedding.text.title, .project-id, .location, .credentials-uri,
# and an older ".text.options.*" variant of model/dimensions/task-type/title. Prefer the shorter keys.
```
- Model name: `gemini-embedding-001` is the current Gemini embedding model at the time of writing (verify availability for your key with one live call; older `text-embedding-004` may be retired).
- Output size: `gemini-embedding-001` supports output dimensionality truncation; 768, 1536 and 3072 are the recommended sizes (verify in Google's docs). Spring AI passes `dimensions` to the API (verify with the smoke test below).
- Task type: Google distinguishes `RETRIEVAL_DOCUMENT` (indexing) and `RETRIEVAL_QUERY` (searching). One property value applies to every call through the auto-configured bean. Options:
  1. Simple: keep one task type (`RETRIEVAL_DOCUMENT` or `SEMANTIC_SIMILARITY`) for both. Works; slightly lower quality.
  2. Better: per-call options. Check whether `GoogleGenAiTextEmbeddingOptions` (verify class name) can be passed via `EmbeddingRequest` options and whether `PgVectorStore` lets you supply query options (it embeds the query itself, so this usually needs a custom `DocumentRetriever` that embeds with `RETRIEVAL_QUERY` and searches via SQL, or two `EmbeddingModel` beans: one for ingestion, one wrapped by the store for queries). Measure before adding complexity.

## The 2000-dimension rule (pgvector)

pgvector HNSW and IVFFlat indexes on the `vector` type support at most 2000 dimensions (pgvector documentation). A 3072-dimension embedding can be stored but not indexed with HNSW on `vector`; queries become sequential scans. Choose one:

| Choice | When |
|---|---|
| 768 dimensions | Default. Smallest storage, fastest search, good quality for product docs. |
| 1536 dimensions | Measured gain on your golden set justifies 2x storage. |
| 3072 with `halfvec` | Need full quality: store or index as `halfvec(3072)` (pgvector 0.7+, limit 4000). `PgVectorStore`'s own SQL casts to `vector` (verify), so this needs a custom table/retriever. Advanced. |

Whatever you choose, the same number goes into three places:
1. `spring.ai.google.genai.embedding.text.dimensions`
2. `spring.ai.vectorstore.pgvector.dimensions`
3. the migration's `vector(N)` column

## Startup dimension check (fail fast)

```java
import org.springframework.ai.embedding.EmbeddingModel;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.core.annotation.Order;
import org.springframework.stereotype.Component;

@Component
@Order(0)
class EmbeddingDimensionCheck implements ApplicationRunner {
    private final EmbeddingModel embeddingModel;
    private final int expected;

    EmbeddingDimensionCheck(EmbeddingModel embeddingModel,
                            @Value("${spring.ai.vectorstore.pgvector.dimensions}") int expected) {
        this.embeddingModel = embeddingModel;
        this.expected = expected;
    }

    @Override
    public void run(ApplicationArguments args) {
        int actual = embeddingModel.embed("dimension check").length;
        if (actual != expected) {
            throw new IllegalStateException("Embedding model returns " + actual
                    + " dimensions but the vector store expects " + expected
                    + ". Align spring.ai.google.genai.embedding.text.dimensions, "
                    + "spring.ai.vectorstore.pgvector.dimensions and the vector(N) column.");
        }
    }
}
```
This makes one provider call at startup. Disable it in unit tests (`@Profile("!test")` or a property flag).

## Batching and rate limits

- `VectorStore.add(List<Document>)` embeds through the store's batching strategy. `PgVectorStore` also batches inserts with `maxDocumentBatchSize` (default constant `MAX_DOCUMENT_BATCH_SIZE = 10000`, verified).
- Free-tier embedding quotas are low. Ingest in slices of 50 - 100 chunks, and on HTTP 429 back off (Spring AI retry settings `spring.ai.retry.*` apply to providers that use the retry template - verify for the embedding model).
- Log counts only: `"embedded 100/842 chunks for docs/errors.md"`. Never log chunk text or vectors.

## Changing the embedding model

Vectors from different models (or different dimensions) are not comparable. Changing model or dimension requires a full re-embed:
1. Record `embedding_model` in chunk metadata and in the bookkeeping table.
2. On startup, if the configured model differs from the stored one, refuse to serve retrieval (or rebuild into a new table and switch over).
3. For zero downtime, ingest into `vector_store_v2` (`spring.ai.vectorstore.pgvector.table-name`, verified key) and switch the property after the new table is complete.

## Live smoke test (gated on the key)

```java
import static org.assertj.core.api.Assertions.assertThat;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfEnvironmentVariable;
import org.springframework.ai.embedding.EmbeddingModel;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;

@SpringBootTest
@EnabledIfEnvironmentVariable(named = "GOOGLE_API_KEY", matches = ".+")
class EmbeddingSmokeIT {
    @Autowired EmbeddingModel embeddingModel;

    @Test
    void returnsConfiguredDimensions() {
        assertThat(embeddingModel.embed("How do I fix a 429 error?")).hasSize(768);
    }
}
```
