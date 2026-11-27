# Testing RAG code

Three tiers. Each has a clear job; do not let a unit test call a real provider.

| Tier | Store | Embeddings | Chat model | Runs |
|---|---|---|---|---|
| Unit | `SimpleVectorStore` | fake, deterministic | fake / stub | every build |
| Integration | Testcontainers `pgvector/pgvector:pg17` + Flyway | fake, deterministic | fake / stub | every build (needs Docker) |
| Live | Testcontainers or dev DB | real provider | real provider | only with the API key; evaluation job |

## Deterministic fake EmbeddingModel

Bag-of-words hashing into a fixed number of dimensions, L2-normalised. Texts that share words are similar, so retrieval tests are meaningful and repeatable. Abstract methods to implement: `call(EmbeddingRequest)` and `embed(Document)` (verified).

```java
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import org.springframework.ai.document.Document;
import org.springframework.ai.embedding.Embedding;
import org.springframework.ai.embedding.EmbeddingModel;
import org.springframework.ai.embedding.EmbeddingRequest;
import org.springframework.ai.embedding.EmbeddingResponse;

public final class FakeEmbeddingModel implements EmbeddingModel {
    private final int dimensions;

    public FakeEmbeddingModel(int dimensions) { this.dimensions = dimensions; }

    @Override
    public EmbeddingResponse call(EmbeddingRequest request) {
        List<Embedding> out = new ArrayList<>();
        List<String> texts = request.getInstructions();
        for (int i = 0; i < texts.size(); i++) {
            out.add(new Embedding(vector(texts.get(i)), i));
        }
        return new EmbeddingResponse(out);
    }

    @Override
    public float[] embed(Document document) {
        return vector(document.getText());
    }

    @Override
    public int dimensions() {
        return dimensions;
    }

    private float[] vector(String text) {
        float[] v = new float[dimensions];
        for (String token : text.toLowerCase(Locale.ROOT).split("[^a-z0-9]+")) {
            if (token.length() < 2) continue;
            v[Math.floorMod(token.hashCode(), dimensions)] += 1f;
        }
        double norm = 0;
        for (float x : v) norm += x * x;
        norm = Math.sqrt(norm);
        if (norm > 0) for (int i = 0; i < v.length; i++) v[i] /= (float) norm;
        return v;
    }
}
```
Use the same dimension as the migration (for example 768) so the pgvector integration test exercises the real schema.

## Unit test: ingestion + retrieval with SimpleVectorStore

```java
import static org.assertj.core.api.Assertions.assertThat;

import java.util.List;
import org.junit.jupiter.api.Test;
import org.springframework.ai.document.Document;
import org.springframework.ai.vectorstore.SearchRequest;
import org.springframework.ai.vectorstore.SimpleVectorStore;

class RetrievalUnitTest {

    @Test
    void findsTheRateLimitPage() {
        SimpleVectorStore store = SimpleVectorStore.builder(new FakeEmbeddingModel(256)).build(); // builder verified
        store.add(List.of(
                Document.builder().text("Rate limits: a 429 error means too many requests. Retry after the Retry-After header.")
                        .metadata("source", "docs/rate-limits.md").build(),
                Document.builder().text("Streaming: set stream to true to receive server-sent events.")
                        .metadata("source", "docs/streaming.md").build()));

        List<Document> results = store.similaritySearch(
                SearchRequest.builder().query("why do I get 429 too many requests").topK(1).build());

        assertThat(results).singleElement()
                .extracting(d -> d.getMetadata().get("source")).isEqualTo("docs/rate-limits.md");
    }
}
```
`SimpleVectorStore` supports filter expressions too (it has a `SimpleVectorStoreFilterExpressionEvaluator`, verified class), so filter logic can be unit-tested.

## Integration test: Testcontainers + Flyway + real PgVectorStore

```java
import org.springframework.ai.embedding.EmbeddingModel;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.testcontainers.postgresql.PostgreSQLContainer;   // Testcontainers 2.x (verify package)
import org.testcontainers.utility.DockerImageName;

@TestConfiguration(proxyBeanMethods = false)
public class PgvectorContainerConfig {

    @Bean
    @ServiceConnection
    PostgreSQLContainer pgvector() {
        return new PostgreSQLContainer(DockerImageName.parse("pgvector/pgvector:pg17")
                .asCompatibleSubstituteFor("postgres"));
    }

    @Bean
    @Primary
    EmbeddingModel fakeEmbeddingModel() {
        return new FakeEmbeddingModel(768);
    }
}
```

```java
import static org.assertj.core.api.Assertions.assertThat;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.context.annotation.Import;
import org.springframework.jdbc.core.simple.JdbcClient;

@SpringBootTest(properties = {
        "app.rag.ingestion.enabled=false",          // the test drives ingestion
        "app.rag.ingestion.location=classpath:rag-fixtures/"
})
@Import(PgvectorContainerConfig.class)
class IngestionIdempotencyIT {

    @Autowired IngestionService ingestion;
    @Autowired JdbcClient jdbc;

    @Test
    void secondRunAddsNothing() throws Exception {
        ingestion.ingestAll();
        long first = jdbc.sql("SELECT count(*) FROM vector_store").query(Long.class).single();

        IngestionService.Report second = ingestion.ingestAll();
        long after = jdbc.sql("SELECT count(*) FROM vector_store").query(Long.class).single();

        assertThat(first).isPositive();
        assertThat(after).isEqualTo(first);
        assertThat(second.added()).isZero();
    }
}
```
Things this catches that unit tests do not: dimension mismatch with the migration, missing extension, filter-delete SQL on real JSON metadata, upsert behaviour.

Other beans that call the provider at startup (dimension check, live chat smoke beans) must be disabled in this context, or the API key requirement will fail the test. Use a property flag or `@Profile`.

If the project has a startup check that refuses to boot without an API key, give the test context a dummy key property (`spring.ai.google.genai.api-key=test-dummy`) and make sure no real call happens (the fake `EmbeddingModel` is `@Primary`; the chat model is stubbed or unused).

## Testing the advisor wiring without a real model

Use a fake `ChatModel` that echoes the prompt it receives. Then assert that the user message sent to the model contains the retrieved chunk text (proves augmentation happened) and the "data, not instructions" line from your template:

```java
import java.util.List;
import org.springframework.ai.chat.messages.AssistantMessage;
import org.springframework.ai.chat.model.ChatModel;
import org.springframework.ai.chat.model.ChatResponse;
import org.springframework.ai.chat.model.Generation;
import org.springframework.ai.chat.prompt.Prompt;

final class EchoChatModel implements ChatModel {
    volatile Prompt lastPrompt;

    @Override
    public ChatResponse call(Prompt prompt) {
        this.lastPrompt = prompt;
        return new ChatResponse(List.of(new Generation(new AssistantMessage("ok"))));  // (verify constructors)
    }
}
```
For streaming, also implement `stream(Prompt)` returning `Flux.just(call(prompt))` (the default `stream` may throw - verify).

## Live tests

Gate with `@EnabledIfEnvironmentVariable(named = "GOOGLE_API_KEY", matches = ".+")`, name them `*IT`, and keep them out of the default unit run if your build distinguishes (Surefire vs Failsafe). Write their outputs to `target/rag-eval/` for review.

## Gates

- `mvn -q -B test` is green without network access to the provider (Docker available).
- At least: one unit retrieval test, one filter test, one idempotency IT, one changed-file IT, one sources-event test, one empty-retrieval test.
