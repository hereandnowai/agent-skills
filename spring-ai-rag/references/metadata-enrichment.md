# Metadata enrichment

Metadata does three jobs: **filtering** (who may see a chunk, which product it is about), **citations** (what to show the user), and **bookkeeping** (which source and version produced the chunk). Design the schema before ingesting anything; changing it later means re-ingesting.

## Recommended metadata schema

| Key | Type | Required | Used for |
|---|---|---|---|
| `source` | string, stable relative path or canonical URL | yes | delete-by-source, citations, dedup |
| `title` | string | yes | citations |
| `section` | string (`H1 > H2`) | Markdown/HTML | citations, chunk text prefix |
| `chunk_index` | int, 0-based per source | yes | ordering, neighbour expansion |
| `content_sha256` | string, hash of the whole source | yes | idempotent ingestion |
| `doc_type` | string: `guide`, `api`, `faq`, `policy`, `changelog` | recommended | filtering, boosting |
| `product` / `tenant` | string | if multi-product or multi-tenant | **mandatory filter** |
| `visibility` | string: `public`, `customer`, `internal` | if mixed audiences | **mandatory filter** |
| `url` | string | if published | clickable citations |
| `page` | int | PDFs | citations |
| `updated_at` | ISO-8601 string | recommended | freshness tie-break |
| `embedding_model` | string, for example `gemini-embedding-001@768` | recommended | detect stale vectors |

Rules:
- Use only strings, numbers and booleans. Filter expressions compare scalars; nested objects are hard to filter portably.
- Keep keys `snake_case` and identical across all readers. Map reader-specific keys (page numbers, headings) to this schema in one place.
- Never put secrets, personal data, or full document text into metadata.

## Built-in enrichers (verified, 2.0.1, package `org.springframework.ai.model.transformer`)

Both call the chat model once per chunk. That costs time and money at ingestion; use them only when evaluation shows a retrieval gain.

### KeywordMetadataEnricher

Constructors: `KeywordMetadataEnricher(ChatModel, int keywordCount)`, `KeywordMetadataEnricher(ChatModel, PromptTemplate)`. Builder: `KeywordMetadataEnricher.builder(ChatModel).keywordCount(int).keywordsTemplate(PromptTemplate).build()`. Metadata key: constant `KeywordMetadataEnricher.EXCERPT_KEYWORDS_METADATA_KEY` (read its value with `javap -constants`).

```java
import org.springframework.ai.chat.model.ChatModel;
import org.springframework.ai.document.Document;
import org.springframework.ai.model.transformer.KeywordMetadataEnricher;
import java.util.List;

List<Document> withKeywords(ChatModel chatModel, List<Document> chunks) {
    return KeywordMetadataEnricher.builder(chatModel).keywordCount(5).build().apply(chunks);
}
```

### SummaryMetadataEnricher

Constructors: `SummaryMetadataEnricher(ChatModel, List<SummaryType>)` and `SummaryMetadataEnricher(ChatModel, List<SummaryType>, String template, MetadataMode)`. `SummaryType` values: `PREVIOUS`, `CURRENT`, `NEXT` (all verified).

```java
import org.springframework.ai.model.transformer.SummaryMetadataEnricher;
import org.springframework.ai.model.transformer.SummaryMetadataEnricher.SummaryType;

List<Document> withSummaries(ChatModel chatModel, List<Document> chunks) {
    return new SummaryMetadataEnricher(chatModel, List.of(SummaryType.CURRENT)).apply(chunks);
}
```

## Does metadata get embedded?

`Document.getFormattedContent(MetadataMode)` decides what text is produced for embedding vs inference. `MetadataMode` values are `ALL`, `EMBED`, `INFERENCE`, `NONE` (verified). Embedding models usually embed with `MetadataMode.EMBED`, which includes metadata keys unless they are excluded (verify the exclusion API on `Document`/`ContentFormatter` for your version). Practical advice that works regardless of that API: **put the words you want to match into the chunk text** (section path, title, error code), and keep bookkeeping keys (hashes, ids) in metadata only.

## Custom enricher: chunk index, hash, ids

```java
import org.springframework.ai.document.Document;
import org.springframework.ai.document.DocumentTransformer;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/** Adds chunk_index, content_sha256 and embedding_model, and assigns deterministic UUID ids. */
final class ChunkBookkeepingEnricher implements DocumentTransformer {
    private final String contentSha256;
    private final String embeddingModel;

    ChunkBookkeepingEnricher(String contentSha256, String embeddingModel) {
        this.contentSha256 = contentSha256;
        this.embeddingModel = embeddingModel;
    }

    @Override
    public List<Document> apply(List<Document> chunks) {
        List<Document> out = new ArrayList<>(chunks.size());
        for (int i = 0; i < chunks.size(); i++) {
            Document chunk = chunks.get(i);
            Map<String, Object> metadata = new HashMap<>(chunk.getMetadata());
            metadata.put("chunk_index", i);
            metadata.put("content_sha256", contentSha256);
            metadata.put("embedding_model", embeddingModel);
            String source = String.valueOf(metadata.get("source"));
            String id = UUID.nameUUIDFromBytes((source + "#" + i + "#" + contentSha256)
                    .getBytes(StandardCharsets.UTF_8)).toString();
            out.add(Document.builder().id(id).text(chunk.getText()).metadata(metadata).build());
        }
        return out;
    }
}
```
Apply it per source (the index restarts at 0 for each source).

## Gates

- A test asserts every stored chunk has the required keys and that the `visibility`/`tenant` key (if used) is never null.
- Retrieval tests for a restricted chunk assert it is not returned without the matching filter.
