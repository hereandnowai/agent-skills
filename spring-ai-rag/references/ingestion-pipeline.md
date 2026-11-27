# Idempotent ingestion pipeline

## Contract

- Input: a configured location (`classpath:docs/` or a filesystem path) containing supported files.
- For each source: if its SHA-256 equals the stored hash and the embedding model is unchanged, **skip**. Otherwise **delete its chunks by filter, then add new chunks**, then upsert the bookkeeping row.
- Sources that disappeared from the location: delete their chunks and their bookkeeping row.
- Running twice in a row changes nothing. A crash midway leaves at most one source inconsistent, and the next run repairs it (the hash row is written last).
- Logs contain source names and counts only.

## Configuration properties

```java
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.boot.context.properties.bind.DefaultValue;
import org.springframework.validation.annotation.Validated;

@Validated
@ConfigurationProperties("app.rag.ingestion")
public record IngestionProperties(
        @DefaultValue("true") boolean enabled,
        @NotBlank @DefaultValue("classpath:docs/") String location,
        @NotBlank @DefaultValue("**/*.md") String pattern,
        @Min(50) @DefaultValue("400") int chunkSize,
        @Min(1) @DefaultValue("100") int embedBatchSize,
        @NotBlank @DefaultValue("gemini-embedding-001@768") String embeddingModelTag) {}
```
Register with `@ConfigurationPropertiesScan` or `@EnableConfigurationProperties(IngestionProperties.class)`.

## Bookkeeping repository (JdbcClient)

```java
import java.util.Map;
import java.util.Optional;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Repository;

@Repository
class IngestedDocumentRepository {
    private final JdbcClient jdbc;

    IngestedDocumentRepository(JdbcClient jdbc) { this.jdbc = jdbc; }

    record Row(String source, String sha256, int chunkCount, String embeddingModel) {}

    Optional<Row> find(String source) {
        return jdbc.sql("SELECT source, sha256, chunk_count, embedding_model FROM ingested_document WHERE source = :s")
                .param("s", source)
                .query((rs, n) -> new Row(rs.getString(1), rs.getString(2).trim(), rs.getInt(3), rs.getString(4)))
                .optional();
    }

    java.util.List<String> allSources() {
        return jdbc.sql("SELECT source FROM ingested_document").query(String.class).list();
    }

    void upsert(String source, String sha256, int chunkCount, String embeddingModel) {
        jdbc.sql("""
                INSERT INTO ingested_document (source, sha256, chunk_count, embedding_model, ingested_at)
                VALUES (:source, :sha, :count, :model, now())
                ON CONFLICT (source) DO UPDATE
                  SET sha256 = EXCLUDED.sha256, chunk_count = EXCLUDED.chunk_count,
                      embedding_model = EXCLUDED.embedding_model, ingested_at = now()
                """)
                .params(Map.of("source", source, "sha", sha256, "count", chunkCount, "model", embeddingModel))
                .update();
    }

    void delete(String source) {
        jdbc.sql("DELETE FROM ingested_document WHERE source = :s").param("s", source).update();
    }
}
```

## Ingestion service

```java
import java.io.IOException;
import java.io.InputStream;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.ai.document.Document;
import org.springframework.ai.reader.TextReader;
import org.springframework.ai.transformer.splitter.TokenTextSplitter;
import org.springframework.ai.vectorstore.VectorStore;
import org.springframework.ai.vectorstore.filter.FilterExpressionBuilder;
import org.springframework.core.io.Resource;
import org.springframework.core.io.support.PathMatchingResourcePatternResolver;
import org.springframework.stereotype.Service;

@Service
public class IngestionService {
    private static final Logger log = LoggerFactory.getLogger(IngestionService.class);

    private final VectorStore vectorStore;
    private final IngestedDocumentRepository repository;
    private final IngestionProperties props;
    private final TokenTextSplitter splitter;

    public IngestionService(VectorStore vectorStore, IngestedDocumentRepository repository, IngestionProperties props) {
        this.vectorStore = vectorStore;
        this.repository = repository;
        this.props = props;
        this.splitter = TokenTextSplitter.builder()
                .withChunkSize(props.chunkSize())
                .withMinChunkSizeChars(200)
                .withMinChunkLengthToEmbed(20)
                .withKeepSeparator(true)
                .build();
    }

    public record Report(int added, int unchanged, int removed, int chunks) {}

    public Report ingestAll() throws IOException {
        String base = props.location().endsWith("/") ? props.location() : props.location() + "/";
        Resource[] resources = new PathMatchingResourcePatternResolver().getResources(base + props.pattern());
        Set<String> seen = new HashSet<>();
        int added = 0, unchanged = 0, chunks = 0;

        for (Resource resource : resources) {
            String source = relativeSource(base, resource);
            seen.add(source);
            byte[] bytes;
            try (InputStream in = resource.getInputStream()) { bytes = in.readAllBytes(); }
            String sha = sha256(bytes);

            var existing = repository.find(source);
            if (existing.isPresent() && existing.get().sha256().equals(sha)
                    && existing.get().embeddingModel().equals(props.embeddingModelTag())) {
                unchanged++;
                continue;
            }
            int count = ingestOne(resource, source, sha);
            chunks += count;
            added++;
            log.info("Ingested {} ({} chunks)", source, count);
        }

        int removed = 0;
        for (String source : repository.allSources()) {
            if (!seen.contains(source)) {
                vectorStore.delete(new FilterExpressionBuilder().eq("source", source).build());
                repository.delete(source);
                removed++;
                log.info("Removed {} (source no longer present)", source);
            }
        }
        log.info("Ingestion finished: added={}, unchanged={}, removed={}, chunks={}", added, unchanged, removed, chunks);
        return new Report(added, unchanged, removed, chunks);
    }

    private int ingestOne(Resource resource, String source, String sha) {
        TextReader reader = new TextReader(resource);            // swap for a Markdown/PDF reader by extension
        reader.getCustomMetadata().put("source", source);
        List<Document> raw = reader.get();
        List<Document> split = splitter.apply(raw);

        List<Document> chunks = new java.util.ArrayList<>(split.size());
        for (int i = 0; i < split.size(); i++) {
            Document c = split.get(i);
            Map<String, Object> md = new HashMap<>(c.getMetadata());
            md.put("source", source);
            md.putIfAbsent("title", titleFrom(source));
            md.put("chunk_index", i);
            md.put("content_sha256", sha);
            md.put("embedding_model", props.embeddingModelTag());
            String id = java.util.UUID.nameUUIDFromBytes((source + "#" + i + "#" + sha)
                    .getBytes(java.nio.charset.StandardCharsets.UTF_8)).toString();
            chunks.add(Document.builder().id(id).text(c.getText()).metadata(md).build());
        }

        // Replace: old chunks of this source first, then new ones in batches, bookkeeping row last.
        vectorStore.delete(new FilterExpressionBuilder().eq("source", source).build());
        for (int from = 0; from < chunks.size(); from += props.embedBatchSize()) {
            vectorStore.add(chunks.subList(from, Math.min(chunks.size(), from + props.embedBatchSize())));
        }
        repository.upsert(source, sha, chunks.size(), props.embeddingModelTag());
        return chunks.size();
    }

    private static String relativeSource(String base, Resource resource) throws IOException {
        String uri = resource.getURI().toString();
        String marker = base.replace("classpath:", "").replace("classpath*:", "");
        int at = uri.lastIndexOf(marker);
        return at >= 0 ? uri.substring(at) : resource.getFilename();
    }

    private static String titleFrom(String source) {
        String name = source.substring(source.lastIndexOf('/') + 1);
        return name.replaceFirst("\\.[^.]+$", "").replace('-', ' ');
    }

    private static String sha256(byte[] bytes) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }
}
```
Notes:
- Not `@Transactional` across the embedding calls on purpose: a long transaction holding row locks while waiting on a remote API is worse than the "next run repairs it" design. The order delete -> add -> upsert is what makes it safe.
- `PgVectorStore` upserts by id (`ON CONFLICT (id) DO UPDATE`, verified), so a retried batch does not duplicate rows even without the delete.
- Replace `TextReader` with a per-extension reader (document-readers.md) and add the cleaning transformer and heading splitter (chunking.md) as needed.

## When to run it

| Trigger | How | Use when |
|---|---|---|
| On startup | `ApplicationRunner` calling `ingestAll()`, guarded by `app.rag.ingestion.enabled` | Small corpus bundled with the app (seconds). Default for demos and MVPs. |
| Scheduled | `@Scheduled(cron = "${app.rag.ingestion.cron}")` with `@EnableScheduling` | Docs change independently of deploys. |
| Separate profile / job | `--spring.profiles.active=ingest` runs the runner then exits (`SpringApplication.exit`) | Large corpus, CI/CD step, Kubernetes Job. |
| Admin endpoint | `POST /admin/ingest` | Only if your app has real admin authorization. Never expose it unauthenticated. |

```java
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.core.annotation.Order;
import org.springframework.stereotype.Component;

@Component
@Order(10) // after EmbeddingDimensionCheck (order 0)
@ConditionalOnProperty(prefix = "app.rag.ingestion", name = "enabled", havingValue = "true", matchIfMissing = true)
class IngestionRunner implements ApplicationRunner {
    private final IngestionService ingestion;

    IngestionRunner(IngestionService ingestion) { this.ingestion = ingestion; }

    @Override
    public void run(ApplicationArguments args) throws Exception {
        ingestion.ingestAll();
    }
}
```
Startup ingestion makes startup depend on the embedding provider. If the provider is down, decide explicitly: fail startup (strict) or log a warning and serve with the existing index (lenient, recommended when the index already exists). Disable it in unit tests (`app.rag.ingestion.enabled=false`).

## Failure handling

- One bad file must not stop the run: catch per source, log `source` + exception class, count it as failed, continue. Fail the run (non-zero exit in job mode) if any source failed.
- Provider 429: reduce `embedBatchSize`, retry with backoff, never tight-loop.
- Never log document text, chunk text, or vectors.

## Gates

1. Integration test: ingest fixture folder -> count N chunks; ingest again -> still N, report says `unchanged = files`.
2. Modify one fixture -> only that source's count changes; other sources' `ingested_at` unchanged.
3. Delete one fixture -> its chunks are gone (`count(*) WHERE metadata->>'source' = ...` is 0).
4. `scripts/ingest-check.sh` reports one row per source and the expected dimension.
