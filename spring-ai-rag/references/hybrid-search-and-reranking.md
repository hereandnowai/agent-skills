# Hybrid search and re-ranking

Do this only after the retrieval evaluation shows a gap. Typical signal: questions containing exact tokens (error codes like `429`, header names like `Retry-After`, model ids, SKU names) miss in vector-only search.

## Hybrid: pgvector + PostgreSQL full-text search, fused with RRF

### 1. Migration: add a generated tsvector column and a GIN index

```sql
ALTER TABLE vector_store
    ADD COLUMN IF NOT EXISTS content_tsv tsvector
    GENERATED ALWAYS AS (to_tsvector('english', coalesce(content, ''))) STORED;

CREATE INDEX IF NOT EXISTS vector_store_content_tsv_idx ON vector_store USING gin (content_tsv);
```
`PgVectorStore` inserts only `id, content, metadata, embedding` (verified from its SQL), so a generated column does not interfere with writes. If `schema-validation=true` complains about the extra column, keep validation off for this table (verify).

### 2. Custom DocumentRetriever

`DocumentRetriever` is `List<Document> retrieve(Query)` (verified). Reciprocal Rank Fusion: `score(d) = sum over lists of 1 / (k + rank)`, with `k = 60`.

```java
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.springframework.ai.document.Document;
import org.springframework.ai.rag.Query;
import org.springframework.ai.rag.retrieval.search.DocumentRetriever;
import org.springframework.ai.vectorstore.SearchRequest;
import org.springframework.ai.vectorstore.VectorStore;
import org.springframework.jdbc.core.simple.JdbcClient;
import tools.jackson.core.type.TypeReference;
import tools.jackson.databind.json.JsonMapper;

public final class HybridDocumentRetriever implements DocumentRetriever {
    private static final int RRF_K = 60;
    private static final TypeReference<Map<String, Object>> MAP = new TypeReference<>() {};

    private final VectorStore vectorStore;
    private final JdbcClient jdbc;
    private final JsonMapper json = JsonMapper.builder().build();
    private final int candidates;
    private final int topK;

    public HybridDocumentRetriever(VectorStore vectorStore, JdbcClient jdbc, int candidates, int topK) {
        this.vectorStore = vectorStore;
        this.jdbc = jdbc;
        this.candidates = candidates;
        this.topK = topK;
    }

    @Override
    public List<Document> retrieve(Query query) {
        List<Document> semantic = vectorStore.similaritySearch(
                SearchRequest.builder().query(query.text()).topK(candidates).build());
        List<Document> keyword = keywordSearch(query.text());

        Map<String, Double> scores = new HashMap<>();
        Map<String, Document> byId = new LinkedHashMap<>();
        accumulate(semantic, scores, byId);
        accumulate(keyword, scores, byId);

        return byId.values().stream()
                .sorted(Comparator.comparingDouble((Document d) -> scores.get(d.getId())).reversed())
                .limit(topK)
                .toList();
    }

    private static void accumulate(List<Document> ranked, Map<String, Double> scores, Map<String, Document> byId) {
        for (int i = 0; i < ranked.size(); i++) {
            Document d = ranked.get(i);
            scores.merge(d.getId(), 1.0 / (RRF_K + i + 1), Double::sum);
            byId.putIfAbsent(d.getId(), d);
        }
    }

    private List<Document> keywordSearch(String text) {
        return jdbc.sql("""
                SELECT id::text, content, metadata::text
                FROM vector_store
                WHERE content_tsv @@ websearch_to_tsquery('english', :q)
                ORDER BY ts_rank_cd(content_tsv, websearch_to_tsquery('english', :q)) DESC
                LIMIT :n
                """)
                .param("q", text)
                .param("n", candidates)
                .query((rs, n) -> Document.builder()
                        .id(rs.getString(1))
                        .text(rs.getString(2))
                        .metadata(parse(rs.getString(3)))
                        .build())
                .list();
    }

    private Map<String, Object> parse(String metadataJson) {
        return metadataJson == null ? Map.of() : json.readValue(metadataJson, MAP);
    }
}
```
- `websearch_to_tsquery` safely parses user text (no SQL injection via the parameter, and no tsquery syntax errors).
- Apply the same access-control filter to the keyword query (add `AND metadata->>'tenant' = :tenant`) as to the vector search. A hybrid retriever that forgets the filter leaks documents.
- Jackson 3 (`tools.jackson.*`) is the Boot 4 default; on Boot 3 use `com.fasterxml.jackson.*`.
- Wire it: `RetrievalAugmentationAdvisor.builder().documentRetriever(new HybridDocumentRetriever(vectorStore, jdbcClient, 20, 5))`.

## Re-ranking as a DocumentPostProcessor

`DocumentPostProcessor.process(Query, List<Document>)` (verified). Retrieve more candidates (topK 15 - 20), then re-rank down to 4 - 5.

### LLM re-ranker (no extra infrastructure, one model call)

```java
import java.util.ArrayList;
import java.util.List;
import org.springframework.ai.chat.client.ChatClient;
import org.springframework.ai.document.Document;
import org.springframework.ai.rag.Query;
import org.springframework.ai.rag.postretrieval.document.DocumentPostProcessor;

public final class LlmReranker implements DocumentPostProcessor {
    record Ranking(List<Integer> order) {}

    private final ChatClient chatClient; // a clean client without RAG advisors
    private final int keep;

    public LlmReranker(ChatClient chatClient, int keep) { this.chatClient = chatClient; this.keep = keep; }

    @Override
    public List<Document> process(Query query, List<Document> documents) {
        if (documents.size() <= keep) return documents;
        StringBuilder passages = new StringBuilder();
        for (int i = 0; i < documents.size(); i++) {
            passages.append('[').append(i).append("] ").append(documents.get(i).getText()).append("\n\n");
        }
        Ranking ranking = chatClient.prompt()
                .system("You rank passages by how well they answer the question. Reply only with JSON.")
                .user(u -> u.text("""
                        Question: {q}
                        Passages:
                        {p}
                        Return {"order": [indexes of the most relevant passages, best first]}.
                        """).param("q", query.text()).param("p", passages.toString()))
                .call()
                .entity(Ranking.class);
        List<Document> out = new ArrayList<>();
        if (ranking != null && ranking.order() != null) {
            for (Integer i : ranking.order()) {
                if (i != null && i >= 0 && i < documents.size() && out.size() < keep && !out.contains(documents.get(i))) {
                    out.add(documents.get(i));
                }
            }
        }
        return out.isEmpty() ? documents.subList(0, keep) : out;  // fall back to vector order
    }
}
```
`.call().entity(Class)` and `.user(Consumer<PromptUserSpec>)` are verified on `ChatClient`; `PromptUserSpec.text(..).param(..)` is (verify). Always validate indexes; never trust the model's JSON blindly.

### Cross-encoder re-ranker

Better quality and lower latency than an LLM call when you can host one (for example a BGE reranker behind an HTTP endpoint, or ONNX through `spring-ai-transformers` - Spring AI has no first-class reranker API in 2.0.x as far as verified here). Wrap the HTTP call in a `DocumentPostProcessor` with a strict timeout and fall back to the input order on failure.

## Diversity (MMR-style)

When the top results are near-duplicates from one page, apply a simple diversity filter: keep at most 2 chunks per `source`, or drop a candidate whose text overlaps more than 80% with an already-kept chunk. Do this in a `DocumentPostProcessor` before the cap.

## Neighbour expansion

For small chunks, fetch the previous and next chunk (`chunk_index +/- 1`, same `source`) of each kept chunk via SQL on `metadata->>'source'` and `(metadata->>'chunk_index')::int`, and merge them in order. Improves answers that span a chunk boundary.

## When it is worth it (decide with numbers)

| Change | Keep it if |
|---|---|
| Hybrid RRF | hit-rate@5 improves by 3+ points, mostly on exact-token questions |
| LLM re-rank | answer relevancy improves and the added latency fits the budget |
| Cross-encoder | same, with lower latency than LLM re-rank |
| Diversity filter | fewer duplicate citations, hit-rate unchanged |
